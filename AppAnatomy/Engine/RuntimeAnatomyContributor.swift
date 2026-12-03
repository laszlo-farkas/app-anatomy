import Foundation

/// Turns what is running into anatomy facts.
///
/// This is the join the whole model was shaped for. Everything else in the graph describes what
/// is on disk; this describes what the kernel is doing with it, and the two meet at the
/// executable: a process was launched from a file, that file is inside a component, and the
/// component is part of the application. Once that chain exists the graph can answer questions
/// no single pane can — which bundle component opened this socket, which helper wrote this file
/// — because the answer is a path through it.
///
/// Runtime facts expire, and they are marked as such. A socket seen in one sample and gone in
/// the next was really there; a graph that silently kept it would be claiming something about
/// now that was only ever true then, which is why these edges carry the moment they were
/// observed and the static ones do not.
struct RuntimeAnatomyContributor: Sendable {
    let processes: ProcessSnapshot
    let network: NetworkSnapshot
    /// Names for observed addresses, where the session resolved any.
    let hostnames: [String: HostnameResolution]
    let openFiles: OpenFileSnapshot
    /// What each process had mapped, when a caller has read it. `.empty` is the ordinary case
    /// for a caller that did not ask, and produces no relationships rather than an empty claim.
    let memoryMappings: MemoryMappingSnapshot
    let applicationURL: URL

    init(processes: ProcessSnapshot, network: NetworkSnapshot = .empty,
         hostnames: [String: HostnameResolution] = [:],
         openFiles: OpenFileSnapshot = .empty,
         memoryMappings: MemoryMappingSnapshot = .empty, applicationURL: URL) {
        self.processes = processes
        self.network = network
        self.hostnames = hostnames
        self.openFiles = openFiles
        self.memoryMappings = memoryMappings
        self.applicationURL = applicationURL
    }

    private var analyzer: AnatomyAnalyzer { .runtime }

    func facts() -> AnatomyFacts {
        guard !processes.processes.isEmpty else {
            return AnatomyFacts(analyzer: analyzer, state: .complete, issues: processes.issues)
        }
        var entities: [AnatomyEntity] = []
        var relationships: [AnatomyRelationship] = []
        let capturedAt = processes.capturedAt

        // The application, described from this analyzer's side too. Every claim about a
        // component running from *outside* the bundle starts here, and a contributor that
        // pointed at an entity it never described would produce nothing whenever it ran
        // before the bundle scan. Resolution folds the two descriptions into one.
        let applicationEntity = AnatomyEntity.make(
            type: .application, title: applicationURL.lastPathComponent,
            identity: AnatomyIdentity(canonicalPath: applicationURL.canonicalPath, componentID: "."),
            source: analyzer, url: applicationURL)
        entities.append(applicationEntity)

        var processIDs: [pid_t: AnatomyEntity.ID] = [:]
        // The open-file facts address processes by full identity rather than by number, which is
        // what lets three helpers sharing a name stay three processes. The network facts still
        // key on the number, because that is what a socket record carries.
        var processEntities: [ProcessIdentity: AnatomyEntity.ID] = [:]
        for process in processes.processes {
            let entity = entity(for: process)
            entities.append(entity)
            processIDs[process.pid] = entity.id
            processEntities[process.identity] = entity.id

            // The executable the process was launched from, by canonical path. That is the
            // whole join: whichever contributor already described this file, the process now
            // hangs off it.
            let executableType = process.component == nil
                ? process.classification.entityType : .executable
            let executableID = AnatomyEntity.identifier(
                type: executableType,
                identity: AnatomyIdentity(canonicalPath: process.executableURL.canonicalPath),
                fallback: process.name)
            entities.append(AnatomyEntity.make(
                type: executableType, title: process.executableURL.lastPathComponent,
                identity: AnatomyIdentity(canonicalPath: process.executableURL.canonicalPath,
                                          componentID: process.component),
                source: analyzer, url: process.executableURL))
            relationships.append(AnatomyRelationship(
                from: executableID, to: entity.id, type: .runningAs,
                evidence: [RelationshipEvidence(
                    .runningProcess, from: analyzer,
                    detail: "Process \(process.pid) was launched from \(process.executableURL.path).",
                    value: "\(process.pid)", strength: .decisive)],
                observation: observation(from: process.startDate, at: capturedAt)))

            // A component outside the bundle has nothing in the static graph holding it to
            // the application, so the ownership argument itself becomes the edge. Its
            // confidence is derived from that evidence, which is how a privileged helper
            // recognised by its signed identifier arrives as `confirmed` and one recognised
            // only by its vendor arrives as `possible`.
            if process.component == nil {
                let declared = process.ownership.evidence.contains {
                    $0.kind == RelationshipEvidenceKind.componentIdentifier
                        || $0.kind == RelationshipEvidenceKind.plistReference
                }
                relationships.append(AnatomyRelationship(
                    from: applicationEntity.id, to: executableID,
                    type: declared ? .installs : .relatedTo,
                    evidence: process.ownership.orderedEvidence))
            }
        }

        // Parentage, but only inside the application. A helper whose parent is launchd says
        // something about launchd, not about this app, and drawing it would invite the reader
        // to conclude the app spawned the system.
        for process in processes.processes {
            guard let child = processIDs[process.pid], let parent = processIDs[process.parentID],
                  process.parentID != process.pid else { continue }
            relationships.append(AnatomyRelationship(
                from: parent, to: child, type: .spawned,
                evidence: [RelationshipEvidence(
                    .processParent, from: analyzer,
                    detail: "Process \(process.pid) reports process \(process.parentID) as its parent.",
                    value: "\(process.parentID)", strength: .decisive)],
                observation: observation(from: process.startDate, at: capturedAt)))
        }

        let (endpoints, connections) = networkFacts(processIDs: processIDs)
        entities += endpoints
        relationships += connections

        let (files, descriptors) = openFileFacts(processEntities: processEntities)
        entities += files
        relationships += descriptors

        let (mapped, mappings) = memoryMappingFacts(processEntities: processEntities)
        entities += mapped
        relationships += mappings

        return AnatomyFacts(analyzer: analyzer, entities: entities, relationships: relationships,
                            filesystemIdentities: bundleNameObservations(),
                            state: .complete,
                            issues: processes.issues + network.issues + Self.fileIssues(openFiles))
    }

    /// What the bundle names the kernel reported were observed to lead to.
    ///
    /// Already made. Both readings resolve the bundle names they saw once per snapshot, as part
    /// of the inspection, because a pane needed to say whether an open or mapped object is still
    /// the one the bundle carries. Passing those same observations to the resolver costs nothing
    /// and asks the filesystem nothing: the syscalls happened when the snapshot was taken.
    ///
    /// Every outcome is passed on, not only the ones that identified something. What a name led
    /// to is the reading's answer to give; whether that makes two observations one file is the
    /// resolver's to decide, and a contributor that filtered here would be deciding it quietly.
    ///
    /// One observation per object, first one wins, because an object seen both open and mapped
    /// was asked about once and got one answer — and a second copy of the same answer would say
    /// no more than the first.
    private func bundleNameObservations() -> [FilesystemIdentityObservation] {
        var seen: Set<FileObjectIdentity> = []
        var result: [FilesystemIdentityObservation] = []
        for record in openFiles.objects {
            guard let observation = record.bundleNameObservation,
                  seen.insert(record.object).inserted else { continue }
            result.append(observation)
        }
        for record in memoryMappings.objects {
            guard let observation = record.bundleNameObservation,
                  seen.insert(record.object).inserted else { continue }
            result.append(observation)
        }
        return result
    }

    // MARK: Processes

    private func entity(for process: RunningProcess) -> AnatomyEntity {
        var entity = AnatomyEntity.make(
            type: .process, title: process.name,
            subtitle: "PID \(process.pid) · \(process.classification.rawValue)",
            identity: AnatomyIdentity(canonicalPath: nil, processIdentity: process.identity,
                                      componentID: process.component),
            source: analyzer, url: process.executableURL)
        entity.add("Process ID", "\(process.pid)", from: analyzer)
        entity.add("Parent Process", "\(process.parentID)", from: analyzer)
        entity.add("Classification", process.classification.rawValue, from: analyzer)
        entity.add("Relationship", "\(process.ownership.summary) · \(process.ownership.confidence.rawValue)",
                   from: analyzer)
        entity.add("Executable", process.executableURL.path, from: analyzer)
        entity.add("State", process.state.rawValue, from: analyzer)
        if let architecture = process.architecture {
            entity.add("Architecture", architecture.summary, from: analyzer)
        }
        if let user = process.userName { entity.add("User", user, from: analyzer) }
        if let start = process.startDate {
            entity.add("Started", start.formatted(date: .omitted, time: .standard), from: analyzer)
        }
        if let threads = process.metrics.threadCount {
            entity.add("Threads", "\(threads)", from: analyzer)
        }
        if let resident = process.metrics.residentBytes {
            entity.add("Resident Memory",
                       MemorySize.string(resident),
                       from: analyzer)
        }
        if let footprint = process.metrics.physicalFootprintBytes {
            entity.add("Physical Footprint",
                       MemorySize.string(footprint),
                       from: analyzer)
        }
        return entity
    }

    /// What was read, and since when it is derived to have held.
    ///
    /// The reading happened at `moment` and nowhere else. The start time is a separate claim:
    /// a process has run the image it was launched from since the kernel created it, and that
    /// is derivation rather than observation. Folding the two into one timestamp, which is what
    /// this used to do, made a sample look like a watch that had been running since boot.
    private func observation(from start: Date?, at moment: Date) -> RelationshipObservation {
        RelationshipObservation(at: moment, heldSince: start)
    }

    // MARK: Network

    /// Endpoints, the hosts they belong to, and the sockets that reach them.
    ///
    /// The chain the whole pane exists for closes here: an executable is a component of the
    /// application, a process is running that executable, the process holds a socket, the socket
    /// reaches an endpoint, and the endpoint is one address of a host. Every link is an
    /// observation of the link itself — the kernel says which process holds the descriptor — so
    /// the chain is confirmed at every step but one, and that one says so.
    ///
    /// The exception is the hostname. A reverse-resolved name is what the address's owner
    /// publishes, not proof of the name the application asked for, so the endpoint belongs to
    /// the host on strong rather than decisive evidence and the graph reads as `likely` there.
    ///
    /// A listening socket becomes an endpoint too. A local address a process accepts on is a
    /// place something can be reached at, which is the point of §36, and the wildcard address is
    /// written as such rather than as the fiction "0.0.0.0 is somewhere".
    private func networkFacts(processIDs: [pid_t: AnatomyEntity.ID])
        -> ([AnatomyEntity], [AnatomyRelationship]) {
        var entities: [AnatomyEntity] = []
        var relationships: [AnatomyRelationship] = []
        var hosts: [String: AnatomyEntity.ID] = [:]

        for connection in network.connections {
            guard let process = processIDs[connection.processID] else { continue }
            if let remote = connection.remote {
                let endpoint = endpointEntity(remote, connection: connection)
                entities.append(endpoint)
                relationships.append(AnatomyRelationship(
                    from: process, to: endpoint.id, type: .connectsTo,
                    evidence: [RelationshipEvidence(
                        .socketOwnership, from: .network,
                        detail: "Process \(connection.processID) holds a \(connection.transport.rawValue) socket to \(remote.description)\(connection.state.map { ", in state \($0)" } ?? "").",
                        value: remote.description, strength: .decisive)],
                    observation: RelationshipObservation(at: network.capturedAt)))

                // The host the endpoint is one address of. Grouped by name where a name is
                // known, because one hostname answers with several addresses and three rows
                // for one destination is three answers to a question that has one.
                let resolution = hostnames[remote.address]
                let key = resolution?.hostname ?? remote.address
                let host = hosts[key] ?? {
                    var entity = AnatomyEntity.make(
                        type: .networkHost, title: key,
                        subtitle: connection.scope.rawValue,
                        identity: AnatomyIdentity(identifier: key), source: .network)
                    entity.add("Scope", connection.scope.rawValue, from: .network)
                    if let resolution {
                        entity.add("Hostname", resolution.hostname, from: .network)
                        entity.add("Hostname Confidence", resolution.confidence.rawValue, from: .network)
                        entity.add("Hostname Source", resolution.source.rawValue, from: .network)
                    } else {
                        entity.add("Hostname", "Unknown", from: .network)
                    }
                    entities.append(entity)
                    hosts[key] = entity.id
                    return entity.id
                }()
                relationships.append(AnatomyRelationship(
                    from: endpoint.id, to: host, type: .addressOf,
                    evidence: [resolution.map {
                        RelationshipEvidence(
                            .hostnameResolution, from: .network,
                            detail: "\(remote.address) resolves to \($0.hostname). \($0.source.explanation)",
                            value: $0.hostname,
                            strength: $0.source == .reverseDNS ? .strong : .decisive)
                    } ?? RelationshipEvidence(
                        .socketOwnership, from: .network,
                        detail: "No hostname was resolved for \(remote.address), so the address stands for the host itself.",
                        value: remote.address, strength: .decisive)],
                    // A resolution happens during the reading, so the edge carries when it was
                    // made. It used to share a case with entitlement-group membership and
                    // inherited that case's timelessness, which made a sampled fact look like a
                    // property of the bundle.
                    observation: RelationshipObservation(at: network.capturedAt)))
            } else if connection.role == .listening {
                let endpoint = endpointEntity(connection.local, connection: connection)
                entities.append(endpoint)
                relationships.append(AnatomyRelationship(
                    from: process, to: endpoint.id, type: .listensOn,
                    evidence: [RelationshipEvidence(
                        .listeningSocket, from: .network,
                        detail: "Process \(connection.processID) holds a \(connection.transport.rawValue) socket on \(Self.endpointTitle(connection.local)) in the kernel's listen state, so it accepts connections there.",
                        value: Self.endpointTitle(connection.local), strength: .decisive)],
                    observation: RelationshipObservation(at: network.capturedAt)))
            }
        }
        return (entities, relationships)
    }

    private func endpointEntity(_ endpoint: NetworkEndpoint,
                                connection: NetworkConnection) -> AnatomyEntity {
        let title = Self.endpointTitle(endpoint)
        var entity = AnatomyEntity.make(
            type: .networkEndpoint, title: title,
            subtitle: "\(connection.transport.rawValue) · \(endpoint.family.rawValue) · \(endpoint.scope.rawValue)",
            identity: AnatomyIdentity(identifier: title), source: .network)
        entity.add("Transport", connection.transport.rawValue, from: .network)
        entity.add("Address Family", endpoint.family.rawValue, from: .network)
        entity.add("Port", "\(endpoint.port)", from: .network)
        entity.add("Scope", endpoint.scope.rawValue, from: .network)
        entity.add("State", connection.state, from: .network)
        // Named as a likelihood, because a port is a convention and not a protocol.
        entity.add("Likely Service", endpoint.likelyService(connection.transport), from: .network)
        entity.add("Application Protocol", "Unknown", from: .network)
        return entity
    }

    /// The wildcard address written as what it means: every interface of this machine.
    private static func endpointTitle(_ endpoint: NetworkEndpoint) -> String {
        endpoint.scope == .unspecified ? "*:\(endpoint.port)" : endpoint.description
    }

    // MARK: Open files

    /// What the file inspection could not see, read from the readings themselves.
    ///
    /// Deliberately not `OpenFileSnapshot.issues`, which is part of the compatibility projection
    /// the interface still uses. Nothing in this contributor reads that projection: the graph is
    /// built from the readings, so the projection can be deleted with the interface migration
    /// without the graph changing by a single node.
    ///
    /// A process that exited while it was being sampled is left out. It is ordinary churn, it is
    /// already recorded in the reading that says so precisely, and a graph note about it would
    /// be a warning nobody can act on.
    private static func fileIssues(_ snapshot: OpenFileSnapshot) -> [String] {
        let restricted = Set(snapshot.restrictedProcessNames).sorted()
        var issues: [String] = []
        if !restricted.isEmpty {
            issues.append("Open files could not be read for: \(restricted.joined(separator: ", ")). The kernel refuses descriptor lists for processes this user does not own.")
        }
        let failures = snapshot.absentReadings.compactMap { reading -> String? in
            guard let absence = reading.descriptors.absence,
                  absence.reason != .accessRestricted, absence.reason != .unavailable
            else { return nil }
            return "\(reading.processName): \(absence.explanation)"
        }
        return issues + Set(failures).sorted()
    }


    /// The filesystem objects the application's processes were observed holding open.
    ///
    /// One node per *object*, not per path: the object is what device and inode identify, and a
    /// file reachable through two names is one file. One `opens` edge per process, carrying every
    /// descriptor that process held on it — a process with the same file open twice has one
    /// relationship to it and two observations behind that relationship.
    ///
    /// What is deliberately not here any more is a filter. An earlier revision kept only paths
    /// that looked like application data, which quietly answered a different question from the
    /// one this pane asks: a person's document that an application has open is a real
    /// observation about that application, and often the most interesting one on the list.
    /// Everything observed is contributed, and deciding what to show is the interface's job.
    private func openFileFacts(processEntities: [ProcessIdentity: AnatomyEntity.ID])
        -> ([AnatomyEntity], [AnatomyRelationship]) {
        var entities: [AnatomyEntity] = []
        var relationships: [AnatomyRelationship] = []

        for record in openFiles.objects {
            let entity = fileEntity(record)
            entities.append(entity)

            // Grouped by process, so two descriptors of one process are one relationship with
            // two observations rather than one relationship that mentions only the last.
            var byProcess: [ProcessIdentity: [OpenFileDescriptor]] = [:]
            for descriptor in record.descriptors {
                byProcess[descriptor.process, default: []].append(descriptor)
            }
            for identity in byProcess.keys.sorted(by: { $0.pid < $1.pid }) {
                guard let processEntity = processEntities[identity],
                      let descriptors = byProcess[identity], let first = descriptors.first
                else { continue }
                relationships.append(AnatomyRelationship(
                    from: processEntity, to: entity.id, type: .opens,
                    evidence: descriptors.map { Self.openEvidence($0) },
                    // A runtime edge, and only a runtime edge: it says this was observed open
                    // while the inspection ran, not that it is open now or for good.
                    observation: RelationshipObservation(at: first.observedAt)))
            }
        }
        return (entities, relationships)
    }

    // MARK: Memory mappings

    /// What each process has mapped into its address space, as one edge per object.
    ///
    /// Per object and never per region, which is the whole reason this is a contributor method
    /// rather than a loop over `snapshot.mappings`. Visual Studio Code's walk returns six figures
    /// of raw regions; they describe roughly a hundred filesystem objects, and it is the objects a
    /// person is asking about. Every region behind an edge survives as its own reason, so nothing
    /// is lost by not drawing it.
    ///
    /// The file entity is the same entity the descriptor reading produces, because both identify
    /// an object by device and inode. An object a process has open *and* mapped is therefore one
    /// node with two relationships pointing at it — two observations of one thing, with nothing
    /// here saying that either caused the other or that they happened together.
    private func memoryMappingFacts(processEntities: [ProcessIdentity: AnatomyEntity.ID])
        -> ([AnatomyEntity], [AnatomyRelationship]) {
        var entities: [AnatomyEntity] = []
        var relationships: [AnatomyRelationship] = []

        for record in memoryMappings.objects {
            let entity = mappedFileEntity(record)
            entities.append(entity)

            var byProcess: [ProcessIdentity: [MemoryMapping]] = [:]
            for mapping in record.mappings { byProcess[mapping.process, default: []].append(mapping) }

            for identity in byProcess.keys.sorted(by: { $0.pid < $1.pid }) {
                guard let processEntity = processEntities[identity],
                      let regions = byProcess[identity], let first = regions.first
                else { continue }

                var evidence = regions.map { Self.mappingEvidence($0) }

                // The reading these regions came from, found through the identity the observation
                // already carries. A walk that stopped early means this list is a beginning: the
                // regions in it were observed, and whether they are all of them is not known.
                // Added once for the edge rather than once per region, because it is a fact about
                // the reading and every region here came from the same one. Recorded as context,
                // so it cannot move the confidence the observations earned.
                if let reading = memoryMappings.readings.first(where: { $0.process == identity }),
                   let endedEarly = reading.endedEarly {
                    evidence.append(RelationshipEvidence(
                        .measurement, from: .openFiles, detail: endedEarly,
                        strength: .moderate, polarity: .context, origin: .kernel))
                }

                relationships.append(AnatomyRelationship(
                    from: processEntity, to: entity.id, type: .mapsIntoAddressSpace,
                    evidence: evidence,
                    // Every region of one walk carries that walk's single moment, so this is the
                    // moment the mapping was read and not a span across the reading.
                    observation: RelationshipObservation(at: first.observedAt)))
            }
        }
        return (entities, relationships)
    }

    /// One region, as the reason it is.
    ///
    /// Address, size, protection and sharing are the observation's own properties and are quoted
    /// as such. Protection says what the pages permit, never what happened through them — an
    /// executable mapping is not a loaded library, a writable mapping is not a write.
    private static func mappingEvidence(_ mapping: MemoryMapping) -> RelationshipEvidence {
        RelationshipEvidence(
            .measurement, from: .openFiles,
            detail: "A region of \(mapping.process.description) at \(String(format: "0x%llx", mapping.address)) covering \(MemorySize.string(Int64(clamping: mapping.size))) of address space was observed backed by filesystem object \(mapping.object). Protection \(mapping.protectionDescription), \(mapping.sharing.lowercased()). A mapping says the object is in the address space, not that the process read it, wrote it, loaded it or needs it.",
            value: mapping.object.description, strength: .decisive, origin: .kernel)
    }

    /// The object a mapping refers to, identified the way the kernel identifies it.
    ///
    /// The same identity the descriptor reading uses, so the two readings resolve onto one entity
    /// rather than drawing the same file twice. No path is required: an object whose last name has
    /// been removed is still an object, and is still mapped.
    private func mappedFileEntity(_ record: MappedFileRecord) -> AnatomyEntity {
        var entity = AnatomyEntity.make(
            type: .file, title: record.name,
            subtitle: record.observedPaths.first?.relationship.rawValue,
            identity: AnatomyIdentity(filesystemObject: record.object),
            source: .openFiles,
            url: record.displayPath.isEmpty ? nil : URL(fileURLWithPath: record.displayPath))
        entity.add("Filesystem Object", record.object.description, from: .openFiles)
        entity.add("Mapped Regions", "\(record.regionCount)", from: .openFiles)
        if record.isDeletedButMapped {
            entity.add("Directory Entry", "Removed while it stayed mapped", from: .openFiles)
        }
        return entity
    }

    /// One filesystem object, identified by what makes it that object.
    ///
    /// The identity is the device and inode rather than the path, which is the difference
    /// between an object and a name for one. Two descriptors on one file reached through two
    /// names are one node; two different files reported at one path — which is what a
    /// replacement mid-inspection looks like — stay two.
    ///
    /// Nothing here gives the object a path. Where a path-identified component and this object
    /// turn out to be one file, it is because the bundle name was resolved during the reading and
    /// led to this object, and the resolver matched the two identities — see
    /// `AnatomyEntityResolver.observed(_:)`. Where the name led somewhere else, or nowhere, or
    /// was never asked about, this stays the object it is and the component stays the component
    /// it is, which is the honest answer in all three cases.
    private func fileEntity(_ record: OpenFileRecord) -> AnatomyEntity {
        var entity = AnatomyEntity.make(
            type: .file, title: record.name,
            subtitle: record.observedPaths.first?.relationship.rawValue,
            identity: AnatomyIdentity(filesystemObject: record.object),
            source: .openFiles,
            url: URL(fileURLWithPath: record.displayPath),
            bytes: record.sizeBytes)
        entity.add("Filesystem Object", record.object.description, from: .openFiles)
        // Named for what it answers, and named apart from the bundle inspector's "Kind" and
        // "Location". Those say what sort of component this is and which folder of the bundle it
        // sits in; these say what sort of filesystem object the kernel reported and which
        // standard place on the Mac its path is in. Two analyzers answering one attribute
        // differently is how the graph reports a disagreement, and a shipped file that is also
        // an open file is not a disagreement — it is two questions with two answers.
        entity.add("Filesystem Kind", record.kind.rawValue, from: .openFiles)

        // Every observed name, each with where it is. A hard link between a document and an
        // application's store is one object in two places, and both are recorded rather than one
        // being chosen as the truth.
        for (index, observed) in record.observedPaths.enumerated() {
            let suffix = record.observedPaths.count == 1 ? "" : " \(index + 1)"
            entity.add("Path\(suffix)", observed.path, from: .openFiles)
            // The location, as context on the node. It is a separate claim from the descriptor
            // observation and stays separate: where a file is never becomes an argument about
            // whose it is, so it is never folded into the `opens` evidence.
            entity.add("Standard Location\(suffix)", observed.relationship.rawValue, from: .openFiles)
        }

        entity.add("Open Descriptors", "\(record.descriptorCount)", from: .openFiles)
        entity.add("Holding Processes", "\(record.processCount)", from: .openFiles)
        if record.isDeletedButOpen {
            // A live vnode whose last name has gone. Not a missing file and not a broken one.
            entity.add("Directory Entry", "Removed while still open", from: .openFiles)
        }
        return entity
    }

    /// Why the graph says this process had this object open.
    ///
    /// Direct observation: the kernel named the descriptor, the process and the object. The
    /// strength is decisive and the confidence follows from it through the shared derivation.
    /// There is no reverse lookup by process name here any more, and so no uncertainty invented
    /// by this code for this code to then report.
    ///
    /// The access mode rides along as context and changes nothing about the claim. A descriptor
    /// opened for writing is a descriptor opened for writing; whether anything was written
    /// through it is not visible from a descriptor table, and the edge stays `opens` for exactly
    /// that reason.
    private static func openEvidence(_ descriptor: OpenFileDescriptor) -> RelationshipEvidence {
        let access = descriptor.access.value.map {
            " Descriptor access: \($0.rawValue.lowercased())."
        } ?? ""
        return RelationshipEvidence(
            .openDescriptor, from: .openFiles,
            detail: "Process \(descriptor.process.pid) held file descriptor \(descriptor.descriptor) open on \(descriptor.path) during this inspection.\(access) A descriptor is one sample of what was open, not a record of everything the process has touched, and not evidence that anything was read or written through it.",
            value: descriptor.path, strength: .decisive)
    }
}
