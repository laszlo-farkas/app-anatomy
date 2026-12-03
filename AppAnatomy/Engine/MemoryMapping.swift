import Darwin
import Foundation

// MARK: - One region

/// One file-backed region of a process's virtual memory, as the kernel described it.
///
/// A *mapping observation*, and nothing more. It says that at the moment of the reading this
/// address range in this process was backed by this filesystem object. It does not say the
/// process read it, wrote it, loaded it, needed it, owns it or depends on it: a mapping is an
/// arrangement between a process and the virtual memory system, and what the process then did
/// with those pages is not in the answer. `pri_pages_resident` would say how much is in physical
/// memory right now, which is also not "was read" — nothing here counts as an access.
///
/// Deliberately shaped like `OpenFileDescriptor`, because it is the same kind of claim about the
/// same kind of subject: one process, one filesystem object, one observation with its own
/// details. The two are not merged, because a descriptor and a mapping are different facts.
struct MemoryMapping: Identifiable, Sendable, Equatable {
    let process: ProcessIdentity
    /// Which filesystem object backs the region — the same device-and-inode identity the open
    /// file inspector uses, read from the same kernel structure, so an object seen both ways is
    /// recognisably one object rather than two paths that happen to match.
    let object: FileObjectIdentity
    /// The path the kernel reported for this region. May be empty: the kernel answers with the
    /// vnode's path where it has one, and a mapping of an unlinked or unnamed vnode has none.
    let path: String
    /// Where the region sits in the process's address space, and how much of it there is.
    let address: UInt64
    let size: UInt64
    /// How far into the file the region starts.
    let fileOffset: UInt64
    /// `VM_PROT_*` as the kernel reported it.
    let protection: UInt32
    /// `SM_*`: how the pages are shared. Reported, not interpreted.
    let shareMode: UInt32
    /// The kernel's link count for the backing vnode. Zero means the last directory entry is
    /// gone while this mapping keeps the object alive.
    let linkCount: UInt16
    let observedAt: Date

    init(process: ProcessIdentity, object: FileObjectIdentity, path: String, address: UInt64,
         size: UInt64, fileOffset: UInt64, protection: UInt32, shareMode: UInt32,
         linkCount: UInt16, observedAt: Date) {
        self.process = process
        self.object = object
        self.path = path
        self.address = address
        self.size = size
        self.fileOffset = fileOffset
        self.protection = protection
        self.shareMode = shareMode
        self.linkCount = linkCount
        self.observedAt = observedAt
    }

    /// Identifies this observation, not the file: one process's region at one address.
    var id: String { "\(process.pid)\u{1}\(process.startedAt?.timeIntervalSince1970 ?? 0)\u{1}\(address)" }

    var isReadable: Bool { protection & 0x1 != 0 }
    var isWritable: Bool { protection & 0x2 != 0 }
    var isExecutable: Bool { protection & 0x4 != 0 }

    /// Whether the object's last name was removed while this mapping kept it alive.
    ///
    /// Read from the kernel's link count, exactly as the open file inspector does, and for the
    /// same reason: asking the filesystem whether the path still exists is a different question,
    /// asked at a different moment, about a name rather than about this object.
    var isDeletedButMapped: Bool { linkCount == 0 }

    /// How the protection reads to a person. Written as capability, never as activity: `rw-`
    /// says the pages may be written, not that anything wrote them.
    var protectionDescription: String {
        "\(isReadable ? "r" : "-")\(isWritable ? "w" : "-")\(isExecutable ? "x" : "-")"
    }

    /// What `SM_*` says about sharing, in the kernel's own vocabulary.
    var sharing: String {
        switch Int32(shareMode) {
        case SM_COW: "Copy-on-write"
        case SM_PRIVATE: "Private"
        case SM_EMPTY: "Empty"
        case SM_SHARED: "Shared"
        case SM_TRUESHARED: "Truly shared"
        case SM_PRIVATE_ALIASED: "Private, aliased"
        case SM_SHARED_ALIASED: "Shared, aliased"
        default: "Unknown (\(shareMode))"
        }
    }
}

// MARK: - One object, mapped

/// A filesystem object with every mapping of it that was observed, across every process.
///
/// The object is the subject, not the region. One dylib can sit behind three regions of one
/// process — its text mapped executable, its data mapped read-only — and those are three
/// observations of one file, not three files. The probe that led to this type found exactly
/// that: 650 file-backed regions in one application resolved to 117 filesystem objects.
struct MappedFileRecord: Identifiable, Sendable, Equatable {
    let object: FileObjectIdentity
    /// Every distinct path the kernel reported for this object, in stable order. More than one
    /// is possible and is recorded rather than resolved: a name is what a mapping was reported
    /// under, and this type does not decide which name is the real one.
    let observedPaths: [ObservedFilePath]
    let mappings: [MemoryMapping]
    let linkCount: UInt16
    /// What the bundle name the kernel reported for this object was observed to lead to. The
    /// same question the descriptor reading asks, answered the same way, from one observation
    /// mechanism — so the two panes cannot disagree about one object.
    let bundleNameObservation: FilesystemIdentityObservation?

    init(object: FileObjectIdentity, mappings: [MemoryMapping], bundlePrefix: String?,
         bundleNameObservation: FilesystemIdentityObservation? = nil) {
        self.object = object
        self.bundleNameObservation = bundleNameObservation
        let ordered = mappings.sorted(by: MemoryMappingSnapshot.ordered)
        self.mappings = ordered
        linkCount = ordered.first?.linkCount ?? 0
        var seen: Set<String> = []
        var paths: [ObservedFilePath] = []
        for mapping in ordered where !mapping.path.isEmpty && seen.insert(mapping.path).inserted {
            paths.append(ObservedFilePath(path: mapping.path, bundlePrefix: bundlePrefix))
        }
        observedPaths = paths
    }

    var id: FileObjectIdentity { object }
    var regionCount: Int { mappings.count }

    /// Whether the bundle name the kernel reported still leads to this object. `nil` when the
    /// question was not asked.
    var bundleCorrespondence: FilesystemCorrespondence? {
        guard let bundleNameObservation, let moment = mappings.first?.observedAt else { return nil }
        return bundleNameObservation.correspondence(with: object, runtimeObservedAt: moment)
    }

    /// The processes that mapped it, in stable order.
    var processes: [ProcessIdentity] {
        var seen: Set<ProcessIdentity> = []
        return mappings.compactMap { seen.insert($0.process).inserted ? $0.process : nil }
    }

    var processCount: Int { processes.count }

    /// How much address space these regions cover.
    ///
    /// The sum of the region sizes, which is address space rather than memory: the same file
    /// mapped by five processes is counted five times because it occupies five address spaces,
    /// and shared pages are not physically five copies. Named `mappedAddressSpace` rather than
    /// "size" so nothing reads it as the file's size or as memory used.
    var mappedAddressSpace: UInt64 { mappings.reduce(0) { $0 &+ $1.size } }

    var displayPath: String { observedPaths.first?.path ?? "" }
    var name: String {
        displayPath.isEmpty ? "Unnamed object \(object.description)"
            : (displayPath as NSString).lastPathComponent
    }

    var isDeletedButMapped: Bool { linkCount == 0 }
    var isExecutable: Bool { mappings.contains(where: \.isExecutable) }
    var isWritable: Bool { mappings.contains(where: \.isWritable) }

    /// Where the object sits, as the shared vocabulary describes it.
    var relationships: [FileRelationship] {
        var seen: Set<FileRelationship> = []
        return observedPaths.compactMap { seen.insert($0.relationship).inserted ? $0.relationship : nil }
    }
}

// MARK: - One process, asked

/// What asking one process for its mapped files produced.
///
/// Mirrors `ProcessFileReading` because it answers the same shape of question about the same
/// process: an answer with its evidence, or an absence with its reason. A refusal is not an
/// empty list, and `known([])` is a real answer meaning the process maps no file this reading
/// could see.
struct ProcessMappingReading: Identifiable, Sendable {
    let process: ProcessIdentity
    let processName: String
    let component: String?
    let mappings: Determination<[MemoryMapping]>
    /// Regions the kernel described with no file behind them at all. The overwhelming majority
    /// of a process's regions: counted so the reader can see how much of the address space this
    /// inspection is *not* about, rather than being shown as files.
    let anonymousRegionCount: Int
    /// Regions that carried a path but no vnode identity. Counted rather than turned into
    /// objects: an identity invented from a path would be a fact the kernel did not report.
    let unidentifiedRegionCount: Int
    /// Why the walk stopped before the end of the process's address space, when it did.
    ///
    /// `nil` means the walk ran to the end and this list is every file-backed region the process
    /// had. Anything else means the list is a beginning rather than a whole: the process exited
    /// part way, the kernel stopped answering, a region did not advance the address, or the
    /// region ceiling was reached. The reading is still `known` — what was read was read — and
    /// this is the sentence that stops it being mistaken for all of them.
    let endedEarly: String?
    let observedAt: Date

    init(process: ProcessIdentity, processName: String, component: String? = nil,
         mappings: Determination<[MemoryMapping]>, anonymousRegionCount: Int = 0,
         unidentifiedRegionCount: Int = 0, endedEarly: String? = nil, observedAt: Date) {
        self.process = process
        self.processName = processName
        self.component = component
        self.mappings = mappings
        self.anonymousRegionCount = anonymousRegionCount
        self.unidentifiedRegionCount = unidentifiedRegionCount
        self.endedEarly = endedEarly
        self.observedAt = observedAt
    }

    var id: ProcessIdentity { process }
    var knownMappings: [MemoryMapping] { mappings.value ?? [] }
    /// Whether this process's list is known to be a beginning rather than a whole.
    var isComplete: Bool { endedEarly == nil }
}

// MARK: - The whole reading

/// Every file-backed region observed across an application's processes, at one moment.
///
/// Coverage is the same idea as in the open file inspector and is deliberately the same type:
/// how much of the population answered is a different axis from how sure anybody is of what it
/// said, and a process that refused is not a process that maps nothing.
struct MemoryMappingSnapshot: Sendable {
    let applicationURL: URL?
    let readings: [ProcessMappingReading]
    let startedAt: Date
    let completedAt: Date

    /// Every mapping observed, across every process that answered, in stable order.
    let mappings: [MemoryMapping]
    /// The distinct filesystem objects those mappings refer to, in stable order.
    let objects: [MappedFileRecord]
    let coverage: OpenFileCoverage
    /// Regions with no file behind them, across the processes that answered.
    let anonymousRegionCount: Int
    /// Regions with a path but no identity, across the processes that answered.
    let unidentifiedRegionCount: Int
    /// The processes whose walk stopped before the end of their address space, each with the
    /// reason. Kept per process rather than summed: three processes stopping for three reasons
    /// is three facts.
    let incompleteReadings: [ProcessMappingReading]

    static let empty = MemoryMappingSnapshot(applicationURL: nil, readings: [],
                                             startedAt: .distantPast, completedAt: .distantPast)

    /// - Parameter resolver: How a bundle name is turned into a filesystem identity. Defaulted
    ///   to the real filesystem; a test supplies a table instead.
    init(applicationURL: URL?, readings: [ProcessMappingReading], startedAt: Date, completedAt: Date,
         resolver: FilesystemIdentityResolver = FilesystemIdentityObservation.filesystem) {
        self.applicationURL = applicationURL
        let ordered = readings.sorted { ($0.process.pid, $0.processName) < ($1.process.pid, $1.processName) }
        self.readings = ordered
        self.startedAt = startedAt
        self.completedAt = completedAt
        coverage = OpenFileCoverage(mappingReadings: ordered)
        anonymousRegionCount = ordered.reduce(0) { $0 + $1.anonymousRegionCount }
        unidentifiedRegionCount = ordered.reduce(0) { $0 + $1.unidentifiedRegionCount }
        incompleteReadings = ordered.filter { !$0.isComplete }

        let observed = ordered.flatMap(\.knownMappings).sorted(by: Self.ordered)
        mappings = observed
        let bundlePrefix = applicationURL?.canonicalPrefix
        var grouped: [FileObjectIdentity: [MemoryMapping]] = [:]
        for mapping in observed { grouped[mapping.object, default: []].append(mapping) }

        // Asked once per snapshot, of the bundle names only, exactly as the descriptor reading
        // asks it. One mechanism rather than two, so an object seen both ways gets one answer.
        let bundleNames = FilesystemIdentityObservation.observingBundleNames(
            of: grouped.mapValues { $0.map(\.path) }, bundlePrefix: bundlePrefix, using: resolver)

        objects = grouped
            .map { MappedFileRecord(object: $0.key, mappings: $0.value, bundlePrefix: bundlePrefix,
                                    bundleNameObservation: bundleNames[$0.key]) }
            .sorted(by: Self.ordered)
    }

    /// Whether there was a runtime subject at all. False is "there was nothing running to ask",
    /// never "this application maps nothing".
    var hasRunningProcesses: Bool { coverage.discoveredProcessCount > 0 }
    var objectCount: Int { objects.count }
    var regionCount: Int { mappings.count }

    /// The absences, in stable order, each still attached to the process it is about.
    var absentReadings: [ProcessMappingReading] {
        readings.filter { $0.mappings.absence != nil }
    }

    func record(for object: FileObjectIdentity) -> MappedFileRecord? {
        objects.first { $0.object == object }
    }

    // MARK: Stable order

    static func ordered(_ lhs: MemoryMapping, _ rhs: MemoryMapping) -> Bool {
        if lhs.process.pid != rhs.process.pid { return lhs.process.pid < rhs.process.pid }
        return lhs.address < rhs.address
    }

    static func ordered(_ lhs: MappedFileRecord, _ rhs: MappedFileRecord) -> Bool {
        let left = lhs.displayPath, right = rhs.displayPath
        if left != right { return left.localizedStandardCompare(right) == .orderedAscending }
        return lhs.object.description < rhs.object.description
    }
}
