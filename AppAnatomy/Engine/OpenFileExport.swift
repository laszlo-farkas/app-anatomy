import Foundation

/// One open-files inspection as a document, for a script, a diff or a bug report.
///
/// This is a contract. A pane's wording can be rewritten next week; a JSON key that something
/// parses cannot, so the shape here is flat and deliberate rather than a mirror of the model —
/// the model is free to change underneath it.
///
/// Three rules it keeps, each of which the rest of this feature exists to establish. A location
/// is never written as an owner. An access mode is never written as activity. And a process that
/// could not be read never appears as a process with no files: it carries its determination, so
/// a refusal and an empty answer stay as far apart in a document as they are in the model.
///
/// `Determination` and `EvidenceRecord` encode themselves, so absence reasons, confidences and
/// evidence take exactly the shape every other App Anatomy export already uses. Nothing here
/// invents a second way to write them down.
enum OpenFileExport {
    // MARK: Document

    struct Document: Codable, Sendable {
        /// The written-down schema, so a document already parsed keeps parsing.
        let schema = "appanatomy.open-files/1"
        let generatedAt: Date
        let application: Application
        let sample: Sample
        let coverage: Coverage
        let summary: Summary
        /// Every process discovered, whether or not it answered.
        let processes: [Process]
        /// Every filesystem object observed, once each.
        let filesystemObjects: [FilesystemObject]
        /// What the same processes had mapped into their virtual memory, where that reading was
        /// taken. Absent rather than empty when it was not: a document without this block says
        /// nothing about mappings, which is not the same as saying there were none.
        ///
        /// Additive on purpose. `appanatomy.open-files/1` keeps its meaning — a consumer that
        /// has never heard of mappings parses this document exactly as before.
        let memoryMappings: MemoryMappings?
        let features: [Feature]

        /// The mapping reading, with its own coverage: the same processes were asked a second
        /// question, and one of them may have answered one and refused the other.
        struct MemoryMappings: Codable, Sendable {
            let coverage: Coverage
            let objectCount: Int
            let regionCount: Int
            /// Regions with no file behind them. Counted, never listed as files.
            let anonymousRegionCount: Int
            /// Regions carrying a path the kernel gave no filesystem identity for.
            let unidentifiedRegionCount: Int
            /// Processes whose walk stopped before the end of their address space, each with the
            /// reason. Empty when every walk ran to the end. A consumer that sums the regions of
            /// these processes is summing a beginning, and this is where it says so.
            let incompleteReadings: [IncompleteReading]
            /// The sentence every count here has to be read with.
            let note = "A mapping says the file is in the process's address space. It does not say the process read it, wrote it, loaded it or needs it."
            let objects: [MappedObject]
        }

        struct IncompleteReading: Codable, Sendable {
            let pid: Int32
            let processName: String
            let reason: String
        }

        struct MappedObject: Codable, Sendable {
            let device: UInt32
            let inode: UInt64
            let displayPath: String
            let observedPaths: [String]
            let regionCount: Int
            let processCount: Int
            /// The address space these regions cover, summed across processes. Address space,
            /// not memory: the same file mapped by five processes occupies five address spaces.
            let mappedAddressSpaceBytes: UInt64
            let mappedExecutable: Bool
            let mappedWritable: Bool
            let deletedButMapped: Bool
            /// How many descriptors the same object was also held open with, where it was.
            /// Two observations stated side by side; neither explains the other.
            let alsoOpenDescriptorCount: Int?
            let regions: [Region]
        }

        struct Region: Codable, Sendable {
            let pid: Int32
            let processName: String
            let address: UInt64
            let sizeBytes: UInt64
            let fileOffset: UInt64
            /// `rwx` as the kernel reported the protection. A capability of the pages, never a
            /// record of what happened to them.
            let protection: String
            let sharing: String
        }

        struct Application: Codable, Sendable {
            let name: String
            let path: String
            let bundleIdentifier: String?
        }

        /// When the reading happened. A window, never an instant: the processes are read one
        /// after another, and `durationSeconds` is how long that took rather than how long
        /// anything was open.
        struct Sample: Codable, Sendable {
            let startedAt: Date
            let completedAt: Date
            let durationSeconds: Double
            /// Said inside the document, so nobody has to know it from elsewhere.
            let note = "Processes are read one after another. This is what each held open when it was read, not the state of the system at a single instant."
        }

        struct Coverage: Codable, Sendable {
            /// `complete`, `partial` or `none`. Stable key, not the display word.
            let extent: String
            let discoveredProcessCount: Int
            let inspectedProcessCount: Int
            let restrictedProcessCount: Int
            let exitedProcessCount: Int
            let undeterminedProcessCount: Int
            /// The same sentence the interface shows, for a document a person reads.
            let summary: String
        }

        /// The counts across every process that was asked.
        ///
        /// "Every process that was asked" is the whole of the claim. Where `processes` shows a
        /// row whose `ownership` is not `Confirmed`, these counts include what that process
        /// held, and a consumer that wants only the established members has the rows to do it
        /// with. The counts are not split here because one object held by two processes is one
        /// object: a confirmed and a qualified subtotal would not add up to the figure above
        /// them, and two numbers that do not add up are worse than one number that says what
        /// its population is.
        struct Summary: Codable, Sendable {
            let filesystemObjectCount: Int
            let descriptorCount: Int
            /// Held by the inspected processes and described by the Network Inspector.
            let socketDescriptorCount: Int
            /// Closed between being listed and being described. Runtime churn, not an error.
            let volatileDescriptorCount: Int
            /// Described by the kernel without a usable path. Not files with unknown names.
            let unnamedDescriptorCount: Int
            let deletedButOpenObjectCount: Int
        }

        /// One process of the application, and what asking it produced.
        ///
        /// Present whether or not it answered. A restricted or departed process keeps its row
        /// and carries the reason; it never becomes an empty file list.
        struct Process: Codable, Sendable {
            let pid: Int32
            /// Part of the identity, not decoration: a number the kernel reissues is a
            /// different process, and two helpers of one name are told apart by this pair.
            let startedAt: Date?
            let name: String
            /// The bundle-relative component it runs from, when it runs from inside the bundle.
            let component: String?
            /// How firmly this process was established to belong to the application:
            /// `Confirmed`, `Likely`, `Possible` or `Unknown`.
            ///
            /// About membership only. A process here at `Possible` held every descriptor this
            /// document credits it with, exactly as certainly as any other — what is open is
            /// whether it is this application's process. Additive, so a consumer that has never
            /// heard of this key reads the document exactly as before.
            let ownership: String
            /// `known` with the descriptor count, or the absence and its reason.
            let inspection: Determination<Int>
            let socketDescriptorCount: Int
            let volatileDescriptorCount: Int
            let unnamedDescriptorCount: Int
        }

        /// One filesystem object, identified by what makes it that object.
        struct FilesystemObject: Codable, Sendable {
            let device: UInt32
            let inode: UInt64
            /// `regularFile`, `directory`, `socket` and so on. Stable key.
            let kind: String
            let kindLabel: String
            let sizeBytes: Int64?
            let linkCount: UInt16
            /// True exactly when `linkCount` is zero. Both come from the same kernel reading;
            /// nothing is re-checked against the filesystem.
            let deletedButOpen: Bool
            /// Every name this object was observed under. More than one is a fact about the
            /// filesystem, not a conflict, and none of them is promoted to canonical.
            let observedPaths: [ObservedPath]
            /// A presentation convenience: the first observed path, for a document that needs
            /// one line per object. Not an identity and not the object's "real" name.
            let displayPath: String
            let holders: [Holder]
        }

        /// One path an object was observed at, and where that path is.
        struct ObservedPath: Codable, Sendable {
            let path: String
            /// A location, never an owner. `userFile`, `applicationSupport`, `temporary`…
            let relationship: String
            let relationshipLabel: String
            /// What the location does and does not mean, in full.
            let explanation: String
            /// How firmly the location is established — which is a claim about where the file
            /// is, never about whose it is.
            let confidence: String?
        }

        /// One descriptor one process held on the object.
        struct Holder: Codable, Sendable {
            let pid: Int32
            let startedAt: Date?
            let processName: String
            let component: String?
            let descriptor: Int32
            /// How the descriptor was opened, or why that could not be established. Never
            /// whether anything was read or written: that is not observable from a descriptor.
            let accessMode: Determination<OpenFileAccessMode>
            let observedAt: Date
        }

        struct Feature: Codable, Sendable {
            let key: String
            let name: String
            /// `supported`, `notImplemented`, `unavailable`, `notMonitored`, `availableElsewhere`.
            let state: String
            let stateLabel: String
            let explanation: String
            /// Present only for `availableElsewhere`.
            let destination: String?
            /// Present only where the feature has an observed number.
            let observedCount: Int?
        }
    }

    // MARK: Building

    /// The document for one snapshot.
    ///
    /// Everything comes from the snapshot's readings. The presentation model is not involved:
    /// a document and a pane are two projections of one domain, and neither is built from the
    /// other — so a change to how the pane groups things cannot move a JSON key.
    static func document(_ snapshot: OpenFileSnapshot, application: URL,
                         bundleIdentifier: String? = nil, mappings: MemoryMappingSnapshot? = nil,
                         now: Date = Date()) -> Document {
        let capability = OpenFileCapability.report(for: snapshot, mappings: mappings)
        return Document(
            generatedAt: now,
            application: Document.Application(
                name: application.deletingPathExtension().lastPathComponent,
                path: application.path, bundleIdentifier: bundleIdentifier),
            sample: Document.Sample(
                startedAt: snapshot.startedAt, completedAt: snapshot.completedAt,
                durationSeconds: max(0, snapshot.completedAt.timeIntervalSince(snapshot.startedAt))),
            coverage: coverage(snapshot.coverage),
            summary: Document.Summary(
                filesystemObjectCount: snapshot.objectCount,
                descriptorCount: snapshot.descriptorCount,
                socketDescriptorCount: snapshot.socketDescriptorCount,
                volatileDescriptorCount: snapshot.volatileDescriptorCount,
                unnamedDescriptorCount: snapshot.unnamedDescriptorCount,
                deletedButOpenObjectCount: snapshot.objects.count(where: \.isDeletedButOpen)),
            processes: snapshot.readings.map(process),
            filesystemObjects: snapshot.objects.map { object($0, in: snapshot) },
            memoryMappings: mappings.map { mappingBlock($0, openFiles: snapshot) },
            features: capability.features.map(feature))
    }

    /// The mapping reading as a document block.
    private static func mappingBlock(_ snapshot: MemoryMappingSnapshot,
                                     openFiles: OpenFileSnapshot) -> Document.MemoryMappings {
        Document.MemoryMappings(
            coverage: coverage(snapshot.coverage),
            objectCount: snapshot.objectCount,
            regionCount: snapshot.regionCount,
            anonymousRegionCount: snapshot.anonymousRegionCount,
            unidentifiedRegionCount: snapshot.unidentifiedRegionCount,
            incompleteReadings: snapshot.incompleteReadings.map {
                Document.IncompleteReading(pid: $0.process.pid, processName: $0.processName,
                                           reason: $0.endedEarly ?? "")
            },
            objects: snapshot.objects.map { record in
                Document.MappedObject(
                    device: record.object.deviceID,
                    inode: record.object.inode,
                    displayPath: record.displayPath,
                    observedPaths: record.observedPaths.map(\.path),
                    regionCount: record.regionCount,
                    processCount: record.processCount,
                    mappedAddressSpaceBytes: record.mappedAddressSpace,
                    mappedExecutable: record.isExecutable,
                    mappedWritable: record.isWritable,
                    deletedButMapped: record.isDeletedButMapped,
                    alsoOpenDescriptorCount: openFiles.objects
                        .first { $0.object == record.object }?.descriptorCount,
                    regions: record.mappings.map { mapping in
                        Document.Region(
                            pid: mapping.process.pid,
                            processName: snapshot.readings
                                .first { $0.process == mapping.process }?.processName ?? "",
                            address: mapping.address,
                            sizeBytes: mapping.size,
                            fileOffset: mapping.fileOffset,
                            protection: mapping.protectionDescription,
                            sharing: mapping.sharing)
                    })
            })
    }

    private static func coverage(_ coverage: OpenFileCoverage) -> Document.Coverage {
        let extent = switch coverage.extent {
        case .complete: "complete"
        case .partial: "partial"
        case .none: "none"
        }
        return Document.Coverage(
            extent: extent,
            discoveredProcessCount: coverage.discoveredProcessCount,
            inspectedProcessCount: coverage.inspectedProcessCount,
            restrictedProcessCount: coverage.restrictedProcessCount,
            exitedProcessCount: coverage.exitedProcessCount,
            undeterminedProcessCount: coverage.undeterminedProcessCount,
            summary: coverage.summary)
    }

    /// A process row. The determination carries the descriptor count when there is one and the
    /// reason when there is not — so `"files": []` for a refused process is not expressible.
    private static func process(_ reading: ProcessFileReading) -> Document.Process {
        Document.Process(
            pid: reading.process.pid,
            startedAt: reading.process.startedAt,
            name: reading.processName,
            component: reading.component,
            ownership: reading.ownership.rawValue,
            inspection: reading.descriptors.map(\.count),
            socketDescriptorCount: reading.socketDescriptorCount,
            volatileDescriptorCount: reading.volatileDescriptorCount,
            unnamedDescriptorCount: reading.unnamedDescriptorCount)
    }

    private static func object(_ record: OpenFileRecord,
                               in snapshot: OpenFileSnapshot) -> Document.FilesystemObject {
        Document.FilesystemObject(
            device: record.object.deviceID,
            inode: record.object.inode,
            kind: kind(record.kind),
            kindLabel: record.kind.displayName,
            sizeBytes: record.sizeBytes,
            linkCount: record.linkCount,
            deletedButOpen: record.isDeletedButOpen,
            observedPaths: record.observedPaths.map(path),
            displayPath: record.displayPath,
            holders: record.descriptors.map { holder($0, in: snapshot) })
    }

    private static func path(_ observed: ObservedFilePath) -> Document.ObservedPath {
        Document.ObservedPath(
            path: observed.path,
            relationship: relationship(observed.relationship),
            relationshipLabel: observed.relationship.rawValue,
            explanation: observed.relationship.explanation,
            confidence: observed.confidence?.level.rawValue)
    }

    private static func holder(_ descriptor: OpenFileDescriptor,
                               in snapshot: OpenFileSnapshot) -> Document.Holder {
        let reading = snapshot.reading(descriptor.process)
        return Document.Holder(
            pid: descriptor.process.pid,
            startedAt: descriptor.process.startedAt,
            processName: reading?.processName ?? "Unknown process",
            component: reading?.component,
            descriptor: descriptor.descriptor,
            accessMode: descriptor.access,
            observedAt: descriptor.observedAt)
    }

    private static func feature(_ feature: OpenFileCapability.Feature) -> Document.Feature {
        Document.Feature(
            key: feature.key, name: feature.name, state: feature.state.key,
            stateLabel: feature.state.label, explanation: feature.explanation,
            destination: feature.destination?.rawValue, observedCount: feature.observedCount)
    }

    // MARK: Stable keys
    //
    // Written out rather than taken from a raw value, because the raw values are display words.
    // Renaming a heading must never change what a script reads.

    private static func kind(_ kind: VnodeKind) -> String {
        switch kind {
        case .regularFile: "regularFile"
        case .directory: "directory"
        case .symbolicLink: "symbolicLink"
        case .characterDevice: "characterDevice"
        case .blockDevice: "blockDevice"
        case .namedPipe: "namedPipe"
        case .socket: "socket"
        case .unknown: "unknown"
        }
    }

    private static func relationship(_ relationship: FileRelationship) -> String {
        switch relationship {
        case .insideApplicationBundle: "insideApplicationBundle"
        case .applicationSupport: "applicationSupport"
        case .preferences: "preferences"
        case .cache: "cache"
        case .container: "container"
        case .groupContainer: "groupContainer"
        case .logs: "logs"
        case .temporary: "temporary"
        case .library: "library"
        case .userFile: "userFile"
        case .systemResource: "systemResource"
        case .localSoftware: "localSoftware"
        case .mountedVolume: "mountedVolume"
        case .other: "other"
        case .unknown: "unknown"
        }
    }

    // MARK: Rendering

    static func json(_ snapshot: OpenFileSnapshot, application: URL,
                     bundleIdentifier: String? = nil, mappings: MemoryMappingSnapshot? = nil,
                     now: Date = Date()) throws -> String {
        let data = try encoder().encode(document(snapshot, application: application,
                                                 bundleIdentifier: bundleIdentifier,
                                                 mappings: mappings, now: now))
        return String(decoding: data, as: UTF8.self)
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// The same reading as prose, for somebody who will read it rather than parse it.
    ///
    /// Grouped by location the way the pane is, because that is the order the information makes
    /// sense in — but the wording is the domain's, so the document and the interface cannot come
    /// to describe one observation differently.
    /// The mapping reading, as its own section of the same report.
    private static func markdownMappings(_ snapshot: MemoryMappingSnapshot,
                                         openFiles: OpenFileSnapshot) -> [String] {
        var lines = ["", "## Memory Mappings", ""]
        guard snapshot.hasRunningProcesses else {
            lines.append("No running process of this application was found to inspect. Nothing here was measured as zero.")
            return lines
        }
        lines.append("\(snapshot.objectCount) filesystem \(snapshot.objectCount == 1 ? "object" : "objects") observed mapped into memory across \(snapshot.regionCount) \(snapshot.regionCount == 1 ? "region" : "regions") in \(snapshot.coverage.inspectedProcessCount) inspected \(snapshot.coverage.inspectedProcessCount == 1 ? "process" : "processes").")
        lines.append("")
        lines.append("A mapping says the file is in the process's address space. It does not say the process read it, wrote it, loaded it or needs it.")
        lines.append("")
        lines.append(snapshot.coverage.summary)
        if snapshot.anonymousRegionCount > 0 {
            lines.append("")
            lines.append("\(snapshot.anonymousRegionCount) further regions have no file behind them and are counted rather than listed.")
        }
        if snapshot.unidentifiedRegionCount > 0 {
            lines.append("")
            lines.append("\(snapshot.unidentifiedRegionCount) \(snapshot.unidentifiedRegionCount == 1 ? "region carries" : "regions carry") a path with no filesystem identity behind it, and \(snapshot.unidentifiedRegionCount == 1 ? "is" : "are") counted rather than listed.")
        }
        for reading in snapshot.incompleteReadings {
            lines.append("")
            lines.append(reading.endedEarly ?? "")
        }
        guard !snapshot.objects.isEmpty else { return lines }
        lines += ["", "| Object | Regions | Processes | Address space mapped | Also open | Path |",
                  "| --- | ---: | ---: | ---: | ---: | --- |"]
        for record in snapshot.objects {
            let open = openFiles.objects.first { $0.object == record.object }?.descriptorCount
            lines.append("| \(record.name) | \(record.regionCount) | \(record.processCount) | \(MemorySize.string(Int64(clamping: record.mappedAddressSpace))) | \(open.map(String.init) ?? "—") | `\(record.displayPath)` |")
        }
        return lines
    }

    static func markdown(_ snapshot: OpenFileSnapshot, application: URL,
                         mappings: MemoryMappingSnapshot? = nil, now: Date = Date()) -> String {
        let name = application.deletingPathExtension().lastPathComponent
        var lines = ["# Open Files — \(name)", ""]
        lines.append("\(snapshot.objectCount) filesystem \(snapshot.objectCount == 1 ? "object" : "objects") observed open across \(snapshot.coverage.inspectedProcessCount) inspected \(snapshot.coverage.inspectedProcessCount == 1 ? "process" : "processes"), read between \(stamp(snapshot.startedAt)) and \(stamp(snapshot.completedAt)).")
        lines.append("")
        lines.append(snapshot.coverage.summary)
        lines.append("")
        lines.append("Processes are read one after another. This is what each held open when it was read, not the state of the system at a single instant.")
        lines.append("")

        var byRelationship: [FileRelationship: [OpenFileRecord]] = [:]
        for record in snapshot.objects {
            byRelationship[record.observedPaths.first?.relationship ?? .unknown, default: []]
                .append(record)
        }
        for relationship in FileRelationship.allCases {
            guard let objects = byRelationship[relationship], !objects.isEmpty else { continue }
            lines.append("## \(relationship.rawValue) (\(objects.count))")
            lines.append("")
            lines.append(relationship.explanation)
            lines.append("")
            lines.append("| Path | Processes | Descriptors | Access | Notes |")
            lines.append("| --- | ---: | ---: | --- | --- |")
            for record in objects {
                let modes = Set(record.descriptors.compactMap(\.access.value))
                let access = modes.count == 1 ? (modes.first?.rawValue ?? "—")
                    : (modes.isEmpty ? "—" : "Mixed")
                var notes: [String] = []
                if record.isDeletedButOpen { notes.append("Deleted, still open") }
                if record.observedPaths.count > 1 {
                    notes.append("\(record.observedPaths.count) observed paths")
                }
                lines.append("| `\(record.displayPath)` | \(record.processCount) | \(record.descriptorCount) | \(access) | \(notes.joined(separator: "; ")) |")
            }
            lines.append("")
        }

        if !snapshot.absentReadings.isEmpty {
            lines.append("## Not Inspected")
            lines.append("")
            for reading in snapshot.absentReadings {
                guard let absence = reading.descriptors.absence else { continue }
                lines.append("- **\(reading.processName)** (PID \(reading.process.pid)) — \(absence.label). \(absence.explanation)")
            }
            lines.append("")
        }

        if let mappings { lines += markdownMappings(mappings, openFiles: snapshot) }

        lines.append("")
        lines.append("## What Is Inspected")
        lines.append("")
        for feature in OpenFileCapability.report(for: snapshot, mappings: mappings).features {
            let count = feature.observedCount.map { " (\($0))" } ?? ""
            lines.append("- **\(feature.name)** — \(feature.state.label)\(count). \(feature.explanation)")
        }
        lines.append("")
        lines.append("_Generated \(stamp(now)) by App Anatomy._")
        return lines.joined(separator: "\n")
    }

    private static func stamp(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .standard)
    }
}
