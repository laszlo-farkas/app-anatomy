import Foundation

/// What the Open Files pane says when it is showing memory mappings rather than descriptors.
///
/// Shaped like `OpenFilesPresentation`, and separate from it, because the two answer different
/// questions about the same subject. Every sentence lives here rather than in the view, for the
/// same reason as there: the difference between "mapped into memory" and "read" is the whole
/// argument of this feature, and an argument belongs somewhere a test can hold it still.
struct MemoryMappingsPresentation: Sendable {
    /// The same five situations the descriptor reading distinguishes, for the same reasons.
    enum State: Sendable, Equatable {
        case awaitingFirstSample
        case notRunning
        /// Every discovered process answered, and none of them had a file mapped that this
        /// reading could identify. A complete answer, and the only case that may say "none".
        case nothingObserved
        /// Processes were found and none could be read. An unanswered question, not an empty one.
        case nothingInspected
        case observed
    }

    struct Group: Identifiable, Sendable {
        let relationship: FileRelationship
        let objects: [MappedFileRecord]

        var id: FileRelationship { relationship }
        var title: String { relationship.rawValue }
        var count: Int { objects.count }
        var regionCount: Int { objects.reduce(0) { $0 + $1.regionCount } }

        var accessibilityHeading: String {
            "\(title), \(count) mapped filesystem \(count == 1 ? "object" : "objects")"
        }

        var isCollapsedByDefault: Bool {
            relationship == .temporary || relationship == .systemResource
        }
    }

    let snapshot: MemoryMappingSnapshot
    /// The descriptor reading taken in the same pass, so an object observed both ways can be
    /// shown as one object seen twice — without either observation explaining the other.
    let openFiles: OpenFileSnapshot
    let groups: [Group]
    let state: State
    let searchText: String
    let matchedObjectCount: Int

    static let groupOrder = OpenFilesPresentation.groupOrder

    init(snapshot: MemoryMappingSnapshot, openFiles: OpenFileSnapshot, hasSampled: Bool,
         searchText: String = "") {
        self.snapshot = snapshot
        self.openFiles = openFiles
        self.searchText = searchText

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = query.isEmpty
            ? snapshot.objects
            : snapshot.objects.filter { Self.matches($0, query: query) }
        matchedObjectCount = matching.count

        var byRelationship: [FileRelationship: [MappedFileRecord]] = [:]
        for record in matching {
            byRelationship[record.relationships.first ?? .unknown, default: []].append(record)
        }
        groups = Self.groupOrder.compactMap { relationship in
            guard let objects = byRelationship[relationship], !objects.isEmpty else { return nil }
            return Group(relationship: relationship, objects: objects)
        }

        state = if !hasSampled {
            .awaitingFirstSample
        } else if !snapshot.hasRunningProcesses {
            .notRunning
        } else if snapshot.coverage.inspectedProcessCount == 0 {
            .nothingInspected
        } else if snapshot.objects.isEmpty {
            .nothingObserved
        } else {
            .observed
        }
    }

    private static func matches(_ record: MappedFileRecord, query: String) -> Bool {
        if record.name.localizedCaseInsensitiveContains(query) { return true }
        if record.observedPaths.contains(where: { $0.path.localizedCaseInsensitiveContains(query) }) {
            return true
        }
        return record.object.description.localizedCaseInsensitiveContains(query)
    }

    // MARK: What the pane says

    var objectCount: Int { snapshot.objectCount }
    var regionCount: Int { snapshot.regionCount }
    var coverage: OpenFileCoverage { snapshot.coverage }
    var absentReadings: [ProcessMappingReading] { snapshot.absentReadings }

    /// The headline, written as observation.
    var summary: String {
        guard state == .observed else { return emptyMessage ?? "" }
        let objects = "\(objectCount) filesystem \(objectCount == 1 ? "object" : "objects")"
        let regions = "\(regionCount) memory \(regionCount == 1 ? "region" : "regions")"
        let processes = coverage.inspectedProcessCount
        return "\(objects) observed mapped into memory across \(regions) in \(processes) inspected \(processes == 1 ? "process" : "processes")"
    }

    /// What to say when there is nothing to list, which is never "0 mapped files" unless the
    /// question was actually asked and answered.
    var emptyMessage: String? {
        switch state {
        case .observed: nil
        case .awaitingFirstSample: "No reading has been taken yet."
        case .notRunning:
            "This application is not running, so there were no processes to inspect. Nothing here was measured as zero."
        case .nothingInspected:
            "No process could be read, so nothing is known about what they have mapped. This is not a measurement of zero."
        case .nothingObserved:
            "Every process answered, and none of them had a file mapped into memory that this reading could identify."
        }
    }

    var isFilteredToNothing: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && matchedObjectCount == 0 && !snapshot.objects.isEmpty
    }

    /// The sentence that has to be read with every count here.
    var samplingExplanation: String {
        "A mapping is an arrangement between a process and the virtual memory system: it says the file is mapped into the address space, not that the process read it, wrote it or needs it. Read once per process, so this is a window rather than one instant."
    }

    /// What the reading deliberately leaves out, stated rather than silently dropped.
    var anonymousNotice: String? {
        guard snapshot.anonymousRegionCount > 0 else { return nil }
        return "\(snapshot.anonymousRegionCount) further regions have no file behind them — a process's own allocations, stacks and heaps. They are counted here and not listed, because they are not filesystem objects."
    }

    var unidentifiedNotice: String? {
        guard snapshot.unidentifiedRegionCount > 0 else { return nil }
        let count = snapshot.unidentifiedRegionCount
        return "\(count) \(count == 1 ? "region carries" : "regions carry") a path but no filesystem identity. They are counted rather than listed: an identity worked out from a path would be a fact the kernel did not report."
    }

    /// Processes whose walk stopped before the end of their address space.
    ///
    /// Distinct from coverage, which counts processes that answered at all. A process can answer
    /// and still be a partial answer, and that is a different sentence.
    var incompleteNotice: String? {
        let readings = snapshot.incompleteReadings
        guard !readings.isEmpty else { return nil }
        let count = readings.count
        let heading = "\(count) \(count == 1 ? "process was" : "processes were") not read to the end of \(count == 1 ? "its" : "their") address space."
        return ([heading] + readings.compactMap(\.endedEarly)).joined(separator: " ")
    }

    /// How the address space a set of regions covers is described.
    ///
    /// Always with the words "of address space". The number is the sum of region sizes across
    /// processes: it is not resident memory, not physical memory, not the footprint macOS
    /// charges the application, and not bytes read from the file. A bare byte count next to a
    /// process count reads as "memory used", which is the one thing this is not.
    static func addressSpaceDescription(_ bytes: UInt64) -> String {
        "\(MemorySize.string(Int64(clamping: bytes))) of address space"
    }

    var coverageNotice: String? {
        guard coverage.extent != .complete, snapshot.hasRunningProcesses else { return nil }
        return "\(coverage.inspectedProcessCount) of \(coverage.discoveredProcessCount) processes were read. Coverage limits what may be concluded about the application as a whole; it does not weaken any observation above."
    }

    // MARK: One object

    /// How one row is spoken. Observation only: nothing here says used, read, written or needed.
    func accessibilityLabel(for record: MappedFileRecord) -> String {
        var parts = [record.name]
        parts.append("\(record.regionCount) memory \(record.regionCount == 1 ? "region" : "regions")")
        parts.append("mapped by \(record.processCount) \(record.processCount == 1 ? "process" : "processes")")
        parts.append(Self.addressSpaceDescription(record.mappedAddressSpace))
        if record.isExecutable { parts.append("mapped executable") }
        if record.isDeletedButMapped { parts.append("its last name was removed while it stayed mapped") }
        if record.bundleCorrespondence?.namesADifferentObject == true {
            parts.append("the name inside the bundle leads to a different filesystem object")
        }
        if let descriptors = openDescriptorCount(for: record) {
            parts.append("also held open with \(descriptors) \(descriptors == 1 ? "descriptor" : "descriptors")")
        }
        parts.append(record.displayPath.isEmpty ? "no path reported" : record.displayPath)
        return parts.joined(separator: ". ")
    }

    /// How many descriptors the same filesystem object was also held open with, where it was.
    ///
    /// Two observations of one object, stated side by side. Deliberately no causal word: the
    /// descriptor did not create the mapping, the mapping does not hold the descriptor open, and
    /// this reading cannot tell which came first.
    func openDescriptorCount(for record: MappedFileRecord) -> Int? {
        guard let open = openFiles.objects.first(where: { $0.object == record.object }) else {
            return nil
        }
        return open.descriptorCount
    }

    /// The processes that mapped one object, with what each contributed.
    func holders(of record: MappedFileRecord) -> [Holder] {
        var byProcess: [ProcessIdentity: [MemoryMapping]] = [:]
        for mapping in record.mappings { byProcess[mapping.process, default: []].append(mapping) }
        return byProcess
            .map { identity, mappings in
                Holder(process: identity,
                       name: snapshot.readings.first { $0.process == identity }?.processName
                           ?? "PID \(identity.pid)",
                       component: snapshot.readings.first { $0.process == identity }?.component,
                       mappings: mappings.sorted { $0.address < $1.address })
            }
            .sorted { $0.process.pid < $1.process.pid }
    }

    struct Holder: Identifiable, Sendable {
        let process: ProcessIdentity
        let name: String
        let component: String?
        let mappings: [MemoryMapping]

        var id: ProcessIdentity { process }
        var regionCount: Int { mappings.count }

        /// One sentence per process, in the wording the whole feature is held to.
        var summary: String {
            "\(regionCount) \(regionCount == 1 ? "region" : "regions") observed mapped into the virtual memory of \(name)"
        }
    }
}
