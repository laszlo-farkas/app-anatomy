import Darwin
import Foundation

/// Enumerates the live processes of one application, using `libproc` and `sysctl` only.
///
/// No shell tool is run, nothing is injected into the inspected application and no debugger is
/// attached: the kernel is asked what it already knows and nothing else. Processes owned by
/// another user are reported as unreadable rather than guessed at — macOS refuses their details
/// to an unprivileged caller and App Anatomy asks for no elevated rights.
///
/// Discovery happens in two passes, in this order for a reason. The first claims everything
/// running from inside the bundle, which no other explanation is needed for. The second looks
/// at the rest of the process table for the components that live *outside* the bundle — the
/// privileged helper, the login item, the updater launchd keeps alive — and admits one only
/// when something affirmative says so. Reading a signature is not free, so a candidate has to
/// earn the read: it is either a child of a process already claimed, or a file where such
/// components are installed carrying a name this application would recognise.
struct ProcessInspector: Sendable {
    /// Guards against an unbounded process table between the sizing and fetching calls.
    var maximumProcesses = 16_384
    /// How many external candidates may have their signature read in one sample. A ceiling
    /// rather than a policy: it keeps a pathological process table from turning one refresh
    /// into seconds of work.
    var maximumCandidates = 64

    init(maximumProcesses: Int = 16_384, maximumCandidates: Int = 64) {
        self.maximumProcesses = maximumProcesses
        self.maximumCandidates = maximumCandidates
    }

    // MARK: Snapshots

    /// Everything running that belongs to one application, with the reason for each claim.
    func snapshot(for identity: ApplicationIdentity, executableName: String?) throws -> ProcessSnapshot {
        let resolver = ProcessOwnershipResolver(identity: identity, executableName: executableName)
        var unreadable = 0
        var listing: [(pid: pid_t, path: String)] = []

        for pid in try identifiers() {
            try Task.checkCancellation()
            guard let path = executablePath(pid) else {
                unreadable += 1
                continue
            }
            listing.append((pid, path))
        }

        // Pass one: inside the bundle. Decisive, and the set the second pass hangs off.
        var members: [pid_t: RunningProcess] = [:]
        for entry in listing {
            guard let component = resolver.componentPath(for: entry.path) else { continue }
            let (classification, ownership) = resolver.embedded(component: component)
            members[entry.pid] = process(pid: entry.pid, path: entry.path, component: component,
                                         classification: classification, ownership: ownership)
        }

        // Pass two: outside the bundle. Walked repeatedly so that a helper whose parent is
        // itself an external component — an updater that spawned a downloader — is reached,
        // while a fixed number of rounds keeps the work bounded.
        var reads = 0
        var exhausted = false
        for _ in 0..<3 {
            var discovered = false
            for entry in listing where members[entry.pid] == nil {
                try Task.checkCancellation()
                let parent = parentIdentifier(entry.pid).flatMap { members[$0] }
                guard resolver.isCandidate(executablePath: entry.path, parentIsMember: parent != nil)
                else { continue }
                guard reads < maximumCandidates else {
                    exhausted = true
                    break
                }
                reads += 1
                let url = URL(fileURLWithPath: entry.path)
                guard let (classification, ownership) = resolver.external(
                    executableURL: url,
                    signing: Self.signingIdentity(at: enclosingBundle(for: url) ?? url),
                    bundleIdentifier: Self.bundleIdentifier(forExecutableAt: url),
                    parent: parent,
                    parentIsLaunchd: parentIdentifier(entry.pid) == 1)
                else { continue }
                members[entry.pid] = process(pid: entry.pid, path: entry.path, component: nil,
                                             classification: classification, ownership: ownership)
                discovered = true
            }
            if !discovered || exhausted { break }
        }

        var issues: [String] = []
        if unreadable > 0 {
            issues.append("\(unreadable) running processes could not be read; they belong to another user or to the system. Any of this application's components running under those accounts are not listed.")
        }
        if exhausted {
            issues.append("More processes resembled this application than one sample examines. The components running from inside the bundle are complete; the search outside it stopped after \(maximumCandidates) candidates.")
        }
        return ProcessSnapshot(
            processes: members.values.sorted(by: Self.ordered),
            capturedAt: Date(),
            issues: issues,
            restrictedCount: unreadable
        )
    }

    /// The same reading for a caller that has only a bundle path.
    ///
    /// Without a bundle identifier, a team or the identifiers the app declares, the second pass
    /// can establish nothing about a process outside the bundle, so this answers with what runs
    /// inside it and the children of those processes.
    func snapshot(forBundleAt url: URL, executableName: String?) throws -> ProcessSnapshot {
        try snapshot(for: ApplicationIdentity(bundleURL: url, bundleIdentifier: nil, names: []),
                     executableName: executableName)
    }

    /// Executable paths of every process this user can see.
    ///
    /// Used to answer "is any of this running?" for a path that is not an application bundle —
    /// a launch daemon's helper, a leftover updater — which the snapshot above answers only in
    /// the context of one application. Processes owned by another user are simply absent: the
    /// kernel refuses their paths, and App Anatomy asks for no elevated rights.
    func runningExecutablePaths() throws -> [String] {
        try runningProcesses().map(\.path)
    }

    /// The same listing with process identifiers, for stopping what is about to be removed.
    func runningProcesses() throws -> [(pid: pid_t, path: String)] {
        var found: [(pid: pid_t, path: String)] = []
        for pid in try identifiers() {
            try Task.checkCancellation()
            if let path = executablePath(pid) { found.append((pid, path)) }
        }
        return found
    }

    // MARK: Building one process

    private func process(pid: pid_t, path: String, component: String?,
                         classification: ProcessClassification,
                         ownership: ProcessOwnership) -> RunningProcess {
        let url = URL(fileURLWithPath: path)
        let bsd = bsdInfo(pid)
        let task = taskInfo(pid)
        let usage = resourceUsage(pid)
        let start = bsd.map {
            Date(timeIntervalSince1970: Double($0.pbi_start_tvsec) + Double($0.pbi_start_tvusec) / 1e6)
        }
        let bundle = enclosingBundle(for: url)
        return RunningProcess(
            identity: ProcessIdentity(pid: pid, startedAt: start),
            parentID: bsd.map { pid_t(bitPattern: $0.pbi_ppid) } ?? 0,
            name: bsd.flatMap { Self.name($0) } ?? url.lastPathComponent,
            executableURL: url,
            component: component,
            classification: classification,
            ownership: ownership,
            state: Self.state(bsd),
            architecture: architecture(pid: pid, executableURL: url),
            bundleIdentifier: Self.bundleIdentifier(forExecutableAt: url),
            signingIdentifier: Self.signingIdentity(at: bundle ?? url)?.signingIdentifier,
            teamIdentifier: Self.signingIdentity(at: bundle ?? url)?.teamIdentifier,
            uid: bsd?.pbi_uid,
            userName: bsd.flatMap { Self.userName(uid: $0.pbi_uid) },
            metrics: ProcessMetrics(
                cpuTime: usage.map { .nanoseconds(Int64(clamping: $0.ri_user_time + $0.ri_system_time)) },
                residentBytes: task?.pti_resident_size,
                physicalFootprintBytes: usage?.ri_phys_footprint,
                threadCount: task.map { Int($0.pti_threadnum) },
                diskReadBytes: usage?.ri_diskio_bytesread,
                diskWriteBytes: usage?.ri_diskio_byteswritten)
        )
    }

    /// The main process first, then the rest by what they are and then by name.
    private static func ordered(_ lhs: RunningProcess, _ rhs: RunningProcess) -> Bool {
        if lhs.classification.rank != rhs.classification.rank {
            return lhs.classification.rank < rhs.classification.rank
        }
        let comparison = lhs.name.localizedStandardCompare(rhs.name)
        return comparison == .orderedSame ? lhs.pid < rhs.pid : comparison == .orderedAscending
    }

    // MARK: Kernel reads

    private func identifiers() throws -> [pid_t] {
        let size = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard size > 0 else { throw ProcessInspectorError.processTableUnavailable }
        let capacity = min(Int(size) / MemoryLayout<pid_t>.size + 64, maximumProcesses)
        var buffer = [pid_t](repeating: 0, count: capacity)
        let written = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &buffer, Int32(capacity * MemoryLayout<pid_t>.size))
        guard written > 0 else { throw ProcessInspectorError.processTableUnavailable }
        return buffer.prefix(Int(written) / MemoryLayout<pid_t>.size).filter { $0 > 0 }
    }

    private func executablePath(_ pid: pid_t) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE; the macro itself is not exposed to Swift.
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, 4096)
        guard length > 0 else { return nil }
        return String(decoding: buffer[..<Int(length)], as: UTF8.self)
    }

    private func parentIdentifier(_ pid: pid_t) -> pid_t? {
        bsdInfo(pid).map { pid_t(bitPattern: $0.pbi_ppid) }
    }

    private func bsdInfo(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private func taskInfo(_ pid: pid_t) -> proc_taskinfo? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size ? info : nil
    }

    private func resourceUsage(_ pid: pid_t) -> rusage_info_current? {
        var usage = rusage_info_current()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, $0)
            }
        }
        return status == 0 ? usage : nil
    }

    /// `pbi_name` is a fixed-width C buffer imported into Swift as a tuple.
    private static func name(_ info: proc_bsdinfo) -> String? {
        let value = withUnsafeBytes(of: info.pbi_name) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        return value.isEmpty ? nil : value
    }

    /// The kernel's own `p_stat`, with the exit flag taking precedence over it.
    ///
    /// A process on its way out still reports a runnable state for a moment, and "Running" is
    /// the one thing it is not.
    private static func state(_ info: proc_bsdinfo?) -> ProcessState {
        guard let info else { return .unknown }
        if info.pbi_flags & UInt32(PROC_FLAG_INEXIT) != 0 { return .exiting }
        switch info.pbi_status {
        case 1: return .starting     // SIDL
        case 2: return .running      // SRUN
        case 3: return .sleeping     // SSLEEP
        case 4: return .stopped      // SSTOP
        case 5: return .zombie       // SZOMB
        default: return .unknown
        }
    }

    private static func userName(uid: uid_t) -> String? {
        guard let entry = getpwuid(uid), let name = entry.pointee.pw_name else { return nil }
        return String(cString: name)
    }

    // MARK: Architecture

    /// `P_TRANSLATED` from `sys/proc.h`, which is not re-exported to Swift.
    private static let translatedFlag: Int32 = 0x0002_0000

    /// Whether the kernel is running this process under Rosetta 2.
    private func isTranslated(_ pid: pid_t) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else {
            return false
        }
        return info.kp_proc.p_flag & Self.translatedFlag != 0
    }

    private func architecture(pid: pid_t, executableURL: URL) -> ProcessArchitecture? {
        ProcessArchitecture.resolve(slices: Self.slices(at: executableURL),
                                    isTranslated: isTranslated(pid),
                                    host: Self.hostArchitecture)
    }

    /// The architecture this Mac executes natively, read from the hardware rather than from
    /// how App Anatomy itself was built — a translated inspector must not report the whole
    /// machine as Intel.
    static let hostArchitecture: String = {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let hasARM = sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
        return hasARM ? "arm64" : "x86_64"
    }()

    // MARK: Caches
    //
    // The process table is re-read every couple of seconds while a live session is open, and
    // the answers below belong to the *file*, not to the sample: a signature, a bundle
    // identifier and a set of Mach-O slices do not change while a process is running it. They
    // are read once per path and kept, which is what makes a two-second refresh cost a process
    // table walk rather than a disk full of property lists and signature reads.

    private static let signingCache = PathCache<SigningOwnership.Identity?>(limit: 512)
    private static let bundleIdentifierCache = PathCache<String?>(limit: 512)
    private static let sliceCache = PathCache<[String]>(limit: 512)

    private static func signingIdentity(at url: URL) -> SigningOwnership.Identity? {
        signingCache.value(for: url.path) { SigningOwnership.identity(at: url) }
    }

    private static func slices(at url: URL) -> [String] {
        sliceCache.value(for: url.path) { (try? MachOInspector.architectures(at: url)) ?? [] }
    }

    /// The identifier of the bundle an executable runs from, where it runs from one.
    static func bundleIdentifier(forExecutableAt url: URL) -> String? {
        guard let bundle = enclosingBundleURL(for: url) else { return nil }
        return bundleIdentifierCache.value(for: bundle.path) {
            (try? BundleMetadata.read(at: bundle))?.identifier.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    private func enclosingBundle(for url: URL) -> URL? { Self.enclosingBundleURL(for: url) }

    /// The innermost `.app`, `.xpc`, `.appex` or `.framework` an executable sits inside.
    ///
    /// A process's signature belongs to the bundle where it has one, not to the executable
    /// file: reading the file alone would miss the sealed resources and answer for a part
    /// rather than for the component.
    static func enclosingBundleURL(for url: URL) -> URL? {
        var current = url.deletingLastPathComponent()
        for _ in 0..<12 {
            guard current.path != "/" else { return nil }
            if ["app", "xpc", "appex", "framework", "bundle"].contains(current.pathExtension) {
                return current
            }
            current = current.deletingLastPathComponent()
        }
        return nil
    }

    /// Clears everything remembered about files, for a caller that has changed one.
    static func forgetCachedFileFacts() {
        signingCache.clear()
        bundleIdentifierCache.clear()
        sliceCache.clear()
    }
}

/// A small bounded cache keyed by path, safe to touch from the sampling tasks.
///
/// Deliberately plain: entries are facts about a file that do not change while a process is
/// running it, so there is no expiry to get wrong, and the oldest is dropped when the cache is
/// full rather than the least used, because the cost of being wrong about that is one extra
/// read.
private final class PathCache<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: Value] = [:]
    private var order: [String] = []
    private let limit: Int

    init(limit: Int) { self.limit = limit }

    func value(for key: String, compute: () -> Value) -> Value {
        lock.lock()
        if let existing = entries[key] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        // Computed outside the lock: a signature read must not block every other sample.
        let value = compute()

        lock.lock()
        defer { lock.unlock() }
        if entries[key] == nil {
            entries[key] = value
            order.append(key)
            while order.count > limit, let oldest = order.first {
                entries[oldest] = nil
                order.removeFirst()
            }
        }
        return value
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        order.removeAll()
    }
}

enum ProcessInspectorError: LocalizedError {
    case processTableUnavailable
    var errorDescription: String? { "The system process list could not be read." }
}
