import Foundation

// MARK: - Coverage

/// How much of an application's running processes produced an answer.
///
/// This is a different axis from confidence, and keeping them apart is the point of the type.
/// A `Determination` answers a question about one subject, and its confidence says how strongly
/// the evidence supports that answer. Coverage says nothing about any answer: it says how much
/// of the population that was *supposed* to be asked actually was. The two are independent, and
/// the interesting case is the one where they disagree — every descriptor read from four
/// processes can be a confirmed observation while a fifth process was refused, so the readings
/// are certain and the picture is not.
///
/// Encoding one into the other is what this exists to prevent. Coverage is not an `Absence`,
/// because the descriptors that *were* read are not missing; and it is not a `Confidence`,
/// because "four processes out of five" is not a reason to doubt what those four reported.
/// Nothing here downgrades an observation, and nothing derives a level from a ratio.
///
/// And complete is not atomic. Reaching every discovered process is a statement about the
/// population, not about time: the readings are sequential, so a complete snapshot is still a
/// window rather than an instant, and nothing here should be read as saying the set of open
/// files held still while it was being gathered.
///
/// Deliberately local to this inspector. Whether other panes need the same idea is a question
/// worth answering with evidence from more than one of them.
struct OpenFileCoverage: Sendable, Equatable {
    /// How much of the population was reached.
    enum Extent: String, Sendable, Equatable, Hashable, CaseIterable {
        /// Every process that was discovered produced a reading.
        case complete = "Complete"
        /// Some processes answered and some did not. What was observed stands; what it adds up
        /// to does not.
        case partial = "Partial"
        /// Nothing was successfully inspected.
        case none = "None"

        var symbol: String {
            switch self {
            case .complete: "checkmark.circle"
            case .partial: "circle.lefthalf.filled"
            case .none: "minus.circle"
            }
        }
    }

    /// Processes the process inspector attributed to this application. The denominator, and it
    /// stays the denominator: a process that exited mid-inspection is still one that was there
    /// to be asked, and dropping it would turn an incomplete reading into a perfect score.
    let discoveredProcessCount: Int
    /// Processes that answered, including those that answered "nothing is open".
    let inspectedProcessCount: Int
    /// Processes macOS would not let this user read.
    let restrictedProcessCount: Int
    /// Processes that exited before they could be read.
    let exitedProcessCount: Int
    /// Processes whose reading established neither an answer nor a permission problem — a failed
    /// read, or descriptors that all closed before they could be described.
    let undeterminedProcessCount: Int

    static let none = OpenFileCoverage(readings: [])

    /// The same counting, for the readings the memory mapping inspector produces.
    ///
    /// A second concrete initialiser rather than a protocol over "things that can be absent":
    /// two callers is not an abstraction, and what both need is this arithmetic, not a shape.
    init(mappingReadings: [ProcessMappingReading]) {
        var inspected = 0, restricted = 0, exited = 0, undetermined = 0
        for reading in mappingReadings {
            switch reading.mappings {
            case .known:
                inspected += 1
            case let .absent(absence):
                switch absence.reason {
                case .accessRestricted: restricted += 1
                case .unavailable: exited += 1
                default: undetermined += 1
                }
            }
        }
        discoveredProcessCount = mappingReadings.count
        inspectedProcessCount = inspected
        restrictedProcessCount = restricted
        exitedProcessCount = exited
        undeterminedProcessCount = undetermined
    }

    init(readings: [ProcessFileReading]) {
        var inspected = 0, restricted = 0, exited = 0, undetermined = 0
        for reading in readings {
            switch reading.descriptors {
            case .known:
                inspected += 1
            case let .absent(absence):
                switch absence.reason {
                case .accessRestricted: restricted += 1
                case .unavailable: exited += 1
                default: undetermined += 1
                }
            }
        }
        discoveredProcessCount = readings.count
        inspectedProcessCount = inspected
        restrictedProcessCount = restricted
        exitedProcessCount = exited
        undeterminedProcessCount = undetermined
    }

    /// Processes that were discovered and produced no reading.
    var uninspectedProcessCount: Int { discoveredProcessCount - inspectedProcessCount }

    var extent: Extent {
        if inspectedProcessCount == 0 { return .none }
        return inspectedProcessCount == discoveredProcessCount ? .complete : .partial
    }

    var isComplete: Bool { extent == .complete }

    /// What the snapshot is entitled to say it is a picture of.
    ///
    /// Complete coverage says every discovered process was reached. It does *not* say the
    /// result is a single moment: the processes are read one after another, each reading
    /// carries its own `observedAt`, and a file opened in the first process after the last one
    /// was read is in none of them. So even at full coverage the honest sentence is about what
    /// was observed during an inspection, never about what the application has open — there is
    /// no instant at which that set was measured, and `startedAt` and `completedAt` bound the
    /// window precisely because there is not.
    var summary: String {
        switch extent {
        case .complete:
            discoveredProcessCount == 1
                ? "The one running process discovered for this application was inspected during this snapshot."
                : "All \(discoveredProcessCount) processes discovered for this application were inspected during this snapshot."
        case .partial:
            "\(inspectedProcessCount) of \(discoveredProcessCount) discovered processes were inspected. What is listed is what those processes had open when each was read, not everything the application has open."
        case .none:
            discoveredProcessCount == 0
                ? "No running process of this application was found to inspect."
                : "None of the \(discoveredProcessCount) discovered processes could be inspected."
        }
    }
}

// MARK: - Filesystem object

/// One filesystem object, and every descriptor observed on it during one snapshot.
///
/// Grouped by device and inode rather than by path, because that is what makes two observations
/// the same file. Two hard links carry two names for one object, and an object renamed between
/// two readings appears under two names as well — neither of which a path comparison could tell
/// from two different files.
///
/// The descriptors are *not* deduplicated. A process holding one file open twice really does
/// hold two descriptors on it, and a snapshot that collapsed them would be discarding an
/// observation to make a count look tidier. The descriptor count and the object count are
/// therefore two different numbers, and both are true.
struct OpenFileRecord: Identifiable, Sendable {
    let object: FileObjectIdentity
    /// Every distinct path the kernel reported for this object, in stable order, each with
    /// where that path is.
    ///
    /// More than one is a fact about the filesystem, not a disagreement to be resolved. Nothing
    /// here picks one and calls the others wrong; `displayPath` picks one to *show*, which is a
    /// presentation decision and says nothing about the rest. The relationship sits on each path
    /// rather than on the object, because one object reached through two names can be in two
    /// different places and both are true.
    let observedPaths: [ObservedFilePath]
    /// Every descriptor observed on this object, from every process, in stable order.
    let descriptors: [OpenFileDescriptor]
    let kind: VnodeKind
    /// The size the vnode reported. See `OpenFileDescriptor.sizeBytes`: observed metadata about
    /// an object, which is not the same as the size of a path anybody can go and look at.
    let sizeBytes: Int64?
    /// Directory entries pointing at the object, as the kernel reported them. Zero is what
    /// `isDeletedButOpen` is read from; both are the same observation, not two.
    let linkCount: UInt16
    /// The object's last directory entry is gone and a descriptor is keeping it alive. The path
    /// in `observedPaths` is then the name the kernel still remembers, not a name that resolves.
    let isDeletedButOpen: Bool
    /// What the bundle name the kernel reported for this object was observed to lead to.
    ///
    /// Present only for an object whose observed path is inside the inspected bundle, because
    /// that is the only classification that ever claimed more than location. `nil` means the
    /// question was not asked, which is neither a confirmation nor a denial.
    let bundleNameObservation: FilesystemIdentityObservation?

    init(object: FileObjectIdentity, descriptors: [OpenFileDescriptor], bundlePrefix: String?,
         bundleNameObservation: FilesystemIdentityObservation? = nil) {
        self.object = object
        self.bundleNameObservation = bundleNameObservation
        let ordered = descriptors.sorted(by: OpenFileSnapshot.ordered)
        self.descriptors = ordered
        var paths: [ObservedFilePath] = []
        for descriptor in ordered where !paths.contains(where: { $0.path == descriptor.path }) {
            paths.append(ObservedFilePath(path: descriptor.path, bundlePrefix: bundlePrefix))
        }
        observedPaths = paths
        // One object has one kind and one size. Where descriptors on it disagree — which takes
        // the object being replaced mid-snapshot — the first in the stable order is taken, so
        // the answer is at least the same on every run rather than whichever arrived first.
        kind = ordered.first?.kind ?? .unknown
        sizeBytes = ordered.first?.sizeBytes
        linkCount = ordered.first?.linkCount ?? 0
        isDeletedButOpen = ordered.first?.isDeletedButOpen ?? false
    }

    var id: FileObjectIdentity { object }

    /// Whether the bundle name the kernel reported still leads to this object.
    ///
    /// `nil` when nothing was asked — the object's observed path is not inside the bundle, or no
    /// path was reported at all. Anything else is the answer to one narrow question: at the
    /// moment the name was resolved, did it lead here?
    var bundleCorrespondence: FilesystemCorrespondence? {
        guard let bundleNameObservation, let moment = descriptors.first?.observedAt else { return nil }
        return bundleNameObservation.correspondence(with: object, runtimeObservedAt: moment)
    }

    /// The processes holding this object open, by identity. Never by name: several helpers of
    /// one application share a name, and they are not one process.
    var processes: [ProcessIdentity] {
        var seen: Set<ProcessIdentity> = []
        return descriptors.compactMap { seen.insert($0.process).inserted ? $0.process : nil }
    }

    var descriptorCount: Int { descriptors.count }
    var processCount: Int { processes.count }

    /// The path to show when one has to be chosen. The others remain in `observedPaths`.
    var displayPath: String { observedPaths.first?.path ?? "" }

    /// Every place this object was observed in, which is one place for almost every file and
    /// more than one for a hard link. No single relationship is promoted to stand for the
    /// object, because for a file with two names there is no such thing.
    var relationships: [FileRelationship] {
        var seen: Set<FileRelationship> = []
        return observedPaths.compactMap { seen.insert($0.relationship).inserted ? $0.relationship : nil }
    }

    /// Whether any path this object was observed at is the person's own content.
    ///
    /// Read by anything that must not treat such a file as the application's. It is
    /// deliberately "any": a file reachable both as somebody's document and through an
    /// application's store is somebody's document, and the safe reading is the cautious one.
    var touchesUserContent: Bool { observedPaths.contains { $0.relationship.isUserContent } }

    var name: String { (displayPath as NSString).lastPathComponent }
}

// MARK: - Snapshot

/// One inspection of the filesystem objects an application's processes hold open.
///
/// `readings` is the source of truth and the only thing this is built from. Everything else —
/// the descriptors, the objects, the counts, the coverage — is derived from it when the snapshot
/// is made, so a snapshot whose totals disagree with its readings cannot be constructed.
///
/// What it is never a claim about is a moment. The processes are read one after another, each
/// reading carrying its own `observedAt`, so this is what was observed across a window bounded
/// by `startedAt` and `completedAt` — not the state of the system at an instant, because no
/// instant was measured. That holds at complete coverage too: reaching every process says the
/// population was covered, not that the set stood still while it was being read. A file opened
/// and closed inside the window between two readings appears in neither.
///
/// So the sentence this supports is "the open files observed across the discovered processes
/// during this inspection", and coverage only decides whether "the discovered processes" means
/// all of them or some of them. It never becomes "the files this application has open".
struct OpenFileSnapshot: Sendable {
    /// The application these processes were attributed to, when the snapshot was taken for one.
    let applicationURL: URL?
    /// What each process answered. Everything else here comes from these.
    let readings: [ProcessFileReading]
    let startedAt: Date
    let completedAt: Date

    /// Every descriptor observed, across every process that answered, in stable order.
    /// Not deduplicated: two descriptors on one file are two observations.
    let descriptors: [OpenFileDescriptor]
    /// The distinct filesystem objects those descriptors refer to, in stable order.
    let objects: [OpenFileRecord]
    let coverage: OpenFileCoverage

    /// Socket descriptors held by the inspected processes. Counted rather than described: they
    /// are a real part of what these processes have open, and this inspector is not the one that
    /// describes them. Which pane owns them is settled elsewhere; this only refuses to report
    /// them as though they were not there.
    let socketDescriptorCount: Int
    /// Filesystem descriptors that closed between being listed and being described. Runtime
    /// churn, not an error.
    let volatileDescriptorCount: Int
    /// Filesystem descriptors the kernel described without a path. Nothing is invented for them.
    let unnamedDescriptorCount: Int

    static let empty = OpenFileSnapshot(applicationURL: nil, readings: [], startedAt: .distantPast,
                                        completedAt: .distantPast)

    /// - Parameter resolver: How a bundle name is turned into a filesystem identity. Defaulted
    ///   to the real filesystem; a test supplies a table so that a replaced or unreadable object
    ///   can be arranged without one existing on disk.
    init(applicationURL: URL?, readings: [ProcessFileReading], startedAt: Date, completedAt: Date,
         resolver: FilesystemIdentityResolver = FilesystemIdentityObservation.filesystem) {
        self.applicationURL = applicationURL
        let orderedReadings = readings.sorted(by: Self.ordered)
        self.readings = orderedReadings
        self.startedAt = startedAt
        self.completedAt = completedAt
        coverage = OpenFileCoverage(readings: orderedReadings)

        let observed = orderedReadings.flatMap(\.knownDescriptors).sorted(by: Self.ordered)
        descriptors = observed
        socketDescriptorCount = orderedReadings.reduce(0) { $0 + $1.socketDescriptorCount }
        volatileDescriptorCount = orderedReadings.reduce(0) { $0 + $1.volatileDescriptorCount }
        unnamedDescriptorCount = orderedReadings.reduce(0) { $0 + $1.unnamedDescriptorCount }

        // Resolved once for the whole snapshot. Placing a path among the standard locations is
        // lexical from here on, so no path examined costs a filesystem call for that.
        let bundlePrefix = applicationURL?.canonicalPrefix

        // Grouped by what makes two observations the same file, which is never the path.
        var grouped: [FileObjectIdentity: [OpenFileDescriptor]] = [:]
        for descriptor in observed { grouped[descriptor.object, default: []].append(descriptor) }

        // The one question that does cost filesystem calls, asked once per snapshot and only of
        // the names that claimed to be inside the bundle. This runs where the kernel reads run —
        // in the inspection, not in a view — so redrawing a row never touches the filesystem.
        let bundleNames = FilesystemIdentityObservation.observingBundleNames(
            of: grouped.mapValues { $0.map(\.path) }, bundlePrefix: bundlePrefix, using: resolver)

        objects = grouped
            .map { OpenFileRecord(object: $0.key, descriptors: $0.value, bundlePrefix: bundlePrefix,
                                  bundleNameObservation: bundleNames[$0.key]) }
            .sorted(by: Self.ordered)
    }

    // MARK: Reading

    /// Whether there was a runtime subject at all.
    ///
    /// False is not "this application has no files open". It is "there was nothing running to
    /// ask", which is a different statement and the one a static application deserves. No
    /// per-process absence is manufactured to say it, because there is no process to say it of.
    var hasRunningProcesses: Bool { coverage.discoveredProcessCount > 0 }

    var descriptorCount: Int { descriptors.count }
    var objectCount: Int { objects.count }

    /// The absences, in stable order, each still attached to the process it is about.
    ///
    /// Several processes failing for several reasons is several facts. Nothing collapses them
    /// into one application-level reason, because there is no such reason: three processes
    /// failing three ways is not one failure, and the only thing the application level can say
    /// for certain is how many of them answered.
    var absentReadings: [ProcessFileReading] {
        readings.filter { $0.descriptors.absence != nil }
    }

    var restrictedProcessNames: [String] {
        absentReadings.filter { $0.descriptors.absence?.reason == .accessRestricted }
            .map(\.processName)
    }

    func reading(_ identity: ProcessIdentity) -> ProcessFileReading? {
        readings.first { $0.process == identity }
    }

    /// The objects one process holds open.
    func objects(of identity: ProcessIdentity) -> [OpenFileRecord] {
        objects.filter { record in record.descriptors.contains { $0.process == identity } }
    }

    // MARK: Ordering
    //
    // Everything is sorted before it is stored, so the same readings always produce the same
    // snapshot. Tests and exports compare output, and output that depended on which syscall
    // returned first would be output nobody could compare.

    static func ordered(_ lhs: ProcessFileReading, _ rhs: ProcessFileReading) -> Bool {
        if lhs.processName != rhs.processName {
            return lhs.processName.localizedStandardCompare(rhs.processName) == .orderedAscending
        }
        return lhs.process.pid < rhs.process.pid
    }

    static func ordered(_ lhs: OpenFileDescriptor, _ rhs: OpenFileDescriptor) -> Bool {
        if lhs.path != rhs.path {
            return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }
        if lhs.process.pid != rhs.process.pid { return lhs.process.pid < rhs.process.pid }
        return lhs.descriptor < rhs.descriptor
    }

    static func ordered(_ lhs: OpenFileRecord, _ rhs: OpenFileRecord) -> Bool {
        if lhs.displayPath != rhs.displayPath {
            return lhs.displayPath.localizedStandardCompare(rhs.displayPath) == .orderedAscending
        }
        if lhs.object.deviceID != rhs.object.deviceID {
            return lhs.object.deviceID < rhs.object.deviceID
        }
        return lhs.object.inode < rhs.object.inode
    }
}
