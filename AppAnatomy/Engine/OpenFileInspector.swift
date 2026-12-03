import Darwin
import Foundation

// MARK: - What the kernel returned

/// One descriptor as `PROC_PIDLISTFDS` lists it, before any detail has been read.
struct ListedDescriptor: Sendable, Equatable {
    let descriptor: Int32
    /// The `PROX_FDTYPE_*` value, which says which detail call would describe it.
    let type: UInt32

    init(descriptor: Int32, type: UInt32) {
        self.descriptor = descriptor
        self.type = type
    }

    var isVnode: Bool { type == UInt32(PROX_FDTYPE_VNODE) }
    var isSocket: Bool { type == UInt32(PROX_FDTYPE_SOCKET) }
}

/// What asking the kernel for a process's descriptor list produced.
///
/// The failure carries `errno` rather than a decoded reason, because deciding what a refusal
/// means is the inspector's job and this is only the wire. The distinction it preserves is the
/// one the previous revision lost: a list of nothing and a call that was refused both came back
/// as an empty array, and an empty array reads as an answer.
enum DescriptorListing: Sendable, Equatable {
    case listed([ListedDescriptor])
    case failed(code: Int32)
}

/// The vnode behind one descriptor, exactly as `libproc` reports it and not yet interpreted.
struct ListedVnode: Sendable, Equatable {
    /// The kernel's own flag word. Not `open(2)` flags — see `OpenFileAccessMode`.
    let openFlags: UInt32
    /// `enum vtype` from `sys/vnode.h`, as a bare integer.
    let vnodeType: Int32
    let deviceID: UInt32
    let inode: UInt64
    let linkCount: UInt16
    let sizeBytes: Int64
    let path: String

    init(openFlags: UInt32, vnodeType: Int32, deviceID: UInt32, inode: UInt64,
         linkCount: UInt16, sizeBytes: Int64, path: String) {
        self.openFlags = openFlags
        self.vnodeType = vnodeType
        self.deviceID = deviceID
        self.inode = inode
        self.linkCount = linkCount
        self.sizeBytes = sizeBytes
        self.path = path
    }
}

// MARK: - Inspector

/// Reads the filesystem objects a process holds open, using `libproc` only.
///
/// No shell tool is run, nothing is injected into the inspected process and no debugger is
/// attached: the kernel is asked what it already knows. Descriptor lists of processes this user
/// does not own are refused, and App Anatomy asks for no rights that would change that — a
/// refusal is reported as a refusal rather than worked around.
///
/// What this produces is a *snapshot of state*, never a history. A file opened and closed
/// between two readings is never seen, and nothing here should be read as saying what a process
/// has ever touched, only what it had open at one instant.
///
/// The two system calls sit behind closures so the cases that matter cannot be tested — a
/// refusal, a process that exited, a descriptor closing mid-read — can be. That is a seam of two
/// function properties scoped to this type, not an abstraction over `libproc`: the real
/// implementations are the defaults and are the only thing production ever uses.
struct OpenFileInspector: Sendable {
    /// A process may legitimately hold many descriptors; the cap keeps one reading bounded.
    var maximumDescriptorsPerProcess = 16_384
    /// Asks the kernel which descriptors a process has open.
    var listDescriptors: @Sendable (pid_t, Int) -> DescriptorListing = OpenFileInspector.systemListing
    /// Asks the kernel to describe one of them as a vnode. `nil` when it no longer will.
    var describeVnode: @Sendable (pid_t, Int32) -> ListedVnode? = OpenFileInspector.systemVnode

    // MARK: Reading

    /// One process, asked once.
    func read(_ process: RunningProcess) -> ProcessFileReading {
        let moment = Date()
        func reading(_ descriptors: Determination<[OpenFileDescriptor]>, listed: Int = 0,
                     sockets: Int = 0, volatile: Int = 0, unnamed: Int = 0) -> ProcessFileReading {
            ProcessFileReading(
                process: process.identity, processName: process.name, component: process.component,
                ownership: process.ownership.confidence,
                descriptors: descriptors, listedDescriptorCount: listed,
                socketDescriptorCount: sockets, volatileDescriptorCount: volatile,
                unnamedDescriptorCount: unnamed, observedAt: moment)
        }

        let entries: [ListedDescriptor]
        switch listDescriptors(process.pid, maximumDescriptorsPerProcess) {
        case let .failed(code):
            return reading(.absent(Self.absence(listingFailed: code, process: process)))
        case let .listed(listed):
            entries = listed
        }

        var found: [OpenFileDescriptor] = []
        var sockets = 0, volatile = 0, unnamed = 0
        for entry in entries {
            guard entry.isVnode else {
                if entry.isSocket { sockets += 1 }
                continue
            }
            // The descriptor was listed a moment ago and may already be closed. That is
            // ordinary runtime churn, not a failure: the one descriptor is dropped and the
            // rest of the reading stands.
            guard let vnode = describeVnode(process.pid, entry.descriptor) else {
                volatile += 1
                continue
            }
            guard let descriptor = Self.descriptor(vnode, listed: entry, process: process, at: moment)
            else {
                unnamed += 1
                continue
            }
            found.append(descriptor)
        }

        // Nothing could be described, and it was not for want of anything being open. The
        // listing is itself evidence that this process held filesystem objects, so "none are
        // open" is not something this reading established — whether the descriptors closed
        // before they could be read or the kernel named none of them.
        let undescribed = volatile + unnamed
        if found.isEmpty, undescribed > 0 {
            let noun = undescribed == 1 ? "descriptor" : "descriptors"
            return reading(
                .absent(.unknown(because: "macOS listed \(undescribed) open filesystem \(noun) for \(process.name) (PID \(process.pid)) and described \(undescribed == 1 ? "none of it" : "none of them") — \(volatile) closed before \(volatile == 1 ? "it" : "they") could be read, and \(unnamed) came back without a path. Something was open; what it was is not established.")),
                listed: entries.count, sockets: sockets, volatile: volatile, unnamed: unnamed)
        }

        let evidence = EvidenceRecord(
            .openFileDescriptor, from: .openFiles,
            detail: found.isEmpty
                ? "macOS listed the open descriptors of \(process.name) (PID \(process.pid)), and none of them refers to a filesystem object."
                : "macOS listed the open descriptors of \(process.name) (PID \(process.pid)): \(found.count) of \(entries.count) refer to a filesystem object, each named by the kernel itself.",
            value: "\(found.count)", strength: .decisive, polarity: .supports, origin: .kernel)
        guard let confidence = Confidence(evidence: [evidence]) else {
            return reading(.absent(.unknown(because: "The descriptor list of \(process.name) (PID \(process.pid)) was read, but nothing was gathered that would support a reading of it.")),
                           listed: entries.count, sockets: sockets, volatile: volatile, unnamed: unnamed)
        }
        return reading(.known(found, confidence), listed: entries.count, sockets: sockets,
                       volatile: volatile, unnamed: unnamed)
    }

    /// Every process of one application, each asked separately so that one refusal costs only
    /// that process's answer.
    func readings(for processes: [RunningProcess]) throws -> [ProcessFileReading] {
        var readings: [ProcessFileReading] = []
        readings.reserveCapacity(processes.count)
        for process in processes {
            try Task.checkCancellation()
            readings.append(read(process))
        }
        return readings
    }

    // MARK: Interpretation

    /// What a refused or empty-handed listing call means, from `errno` and nothing else.
    ///
    /// Three different answers used to arrive as one empty list. They differ in the way that
    /// decides what a reader should conclude: a refusal is about permissions and says nothing
    /// about the application, a process that has gone had its answer taken away by time, and
    /// anything else is a failure of the read itself.
    static func absence(listingFailed code: Int32, process: RunningProcess) -> Absence {
        switch code {
        case EPERM, EACCES:
            // No remediation. The restriction is lifted by running as another user or as root,
            // and App Anatomy asks for neither — offering a button here would teach the reader
            // to expect one where none can work.
            .accessRestricted(because: "macOS refuses the descriptor list of \(process.name) (PID \(process.pid)), which runs as a user this one may not inspect.")
        case ESRCH:
            .unavailable(because: "The process \(process.name) (PID \(process.pid)) exited before its open files could be read, and the kernel keeps no descriptor table for a process that has gone.")
        default:
            .unreadable(because: "Asking macOS for the descriptor list of \(process.name) (PID \(process.pid)) failed: \(Self.systemMessage(code)) (errno \(code)).")
        }
    }

    /// One descriptor turned into an observation, or `nil` when the kernel named nothing.
    static func descriptor(_ vnode: ListedVnode, listed: ListedDescriptor,
                           process: RunningProcess, at moment: Date) -> OpenFileDescriptor? {
        guard !vnode.path.isEmpty else { return nil }
        let kind = VnodeKind(vnodeType: vnode.vnodeType)
        return OpenFileDescriptor(
            process: process.identity,
            descriptor: listed.descriptor,
            path: vnode.path,
            // A path that does not start at the root is not a path anybody can follow. It is
            // reported as it came and marked incomplete rather than being completed by guess.
            isPathComplete: vnode.path.hasPrefix("/"),
            kind: kind,
            object: FileObjectIdentity(deviceID: vnode.deviceID, inode: vnode.inode),
            linkCount: vnode.linkCount,
            sizeBytes: kind == .regularFile ? vnode.sizeBytes : nil,
            access: Self.accessMode(vnode.openFlags),
            observedAt: moment)
    }

    /// What the descriptor was opened for, with the reason to believe it.
    ///
    /// The confidence is `likely` rather than `confirmed`, and that is the honest reading. The
    /// bits themselves are observed directly, but their meaning rests on how the kernel stores a
    /// file's flags — long-standing behaviour that no public interface documents as a contract.
    /// Claiming certainty about an undocumented encoding would be claiming Apple's guarantee for
    /// something Apple has not guaranteed, so the evidence says where the reading comes from and
    /// the level follows from its strength rather than from a call site asserting one.
    static func accessMode(_ flags: UInt32) -> Determination<OpenFileAccessMode> {
        let word = String(format: "0x%x", flags)
        guard let mode = OpenFileAccessMode(kernelOpenFlags: flags) else {
            return .absent(.unavailable(because: "The descriptor's flag word (\(word)) carries neither the kernel's read bit nor its write bit, so no access mode follows from it."))
        }
        let evidence = EvidenceRecord(
            .descriptorAccessFlags, from: .openFiles,
            detail: "macOS reports flags \(word) for this descriptor. A descriptor's access is stored as the kernel's own read and write bits rather than as the constants open(2) takes, and those bits read as \(mode.rawValue.lowercased()). That encoding is long-standing but is not published as an interface contract, so this is a reading of the flags rather than a guarantee.",
            value: mode.rawValue, strength: .strong, polarity: .supports, origin: .kernel)
        guard let confidence = Confidence(evidence: [evidence]) else {
            return .absent(.unknown(because: "The descriptor's flags were read but yielded nothing that supports an access mode."))
        }
        return .known(mode, confidence)
    }

    // MARK: The system calls

    /// `PROC_PIDLISTFDS`, sized and then fetched, with `errno` preserved across both.
    private static let systemListing: @Sendable (pid_t, Int) -> DescriptorListing = { pid, maximum in
        errno = 0
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else {
            let code = errno
            // A process really can list nothing, and `errno` untouched is how that is said.
            return code == 0 ? .listed([]) : .failed(code: code)
        }
        let capacity = min(Int(size) / MemoryLayout<proc_fdinfo>.size, maximum)
        guard capacity > 0 else { return .listed([]) }
        var buffer = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
        errno = 0
        let written = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &buffer,
                                   Int32(capacity * MemoryLayout<proc_fdinfo>.size))
        guard written > 0 else {
            let code = errno
            return code == 0 ? .listed([]) : .failed(code: code)
        }
        return .listed(buffer.prefix(Int(written) / MemoryLayout<proc_fdinfo>.size)
            .map { ListedDescriptor(descriptor: $0.proc_fd, type: $0.proc_fdtype) })
    }

    /// `PROC_PIDFDVNODEPATHINFO` for one descriptor. A short answer means the descriptor is
    /// gone or is not a vnode after all, which is a reason to skip it and not to fail.
    private static let systemVnode: @Sendable (pid_t, Int32) -> ListedVnode? = { pid, fd in
        var info = vnode_fdinfowithpath()
        let expected = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        guard proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, &info, expected) == expected else {
            return nil
        }
        let path = withUnsafeBytes(of: info.pvip.vip_path) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        let stat = info.pvip.vip_vi.vi_stat
        return ListedVnode(openFlags: info.pfi.fi_openflags, vnodeType: info.pvip.vip_vi.vi_type,
                           deviceID: stat.vst_dev, inode: stat.vst_ino, linkCount: stat.vst_nlink,
                           sizeBytes: Int64(stat.vst_size), path: path)
    }

    private static func systemMessage(_ code: Int32) -> String {
        guard let text = strerror(code) else { return "an unrecognised error" }
        return String(decoding: UnsafeBufferPointer(start: text, count: strlen(text))
            .map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

// MARK: - Evidence vocabulary

extension EvidenceRecord.Kind {
    /// The kernel's own list of what a process has open. The same words the graph already uses
    /// for this observation, so one fact does not arrive under two names.
    static let openFileDescriptor = EvidenceRecord.Kind(RelationshipEvidenceKind.openDescriptor)
    /// The flags a descriptor was opened with.
    static let descriptorAccessFlags: EvidenceRecord.Kind = "Descriptor access flags"
}

// MARK: - Application aggregation

extension OpenFileInspector {
    /// Every process attributed to one application, asked once each.
    ///
    /// The population comes in from the process inspector and is not rediscovered here: this is
    /// not a second process inspector, and a File pane that disagreed with the Live pane about
    /// which processes an application has would be two answers to one question. The population
    /// is also fixed for the duration — a helper that starts while this runs belongs to the next
    /// snapshot, because a denominator that grew during the count would make coverage
    /// meaningless.
    ///
    /// Sequential on purpose. Reading the descriptors of every process of Visual Studio Code —
    /// 17 processes, 587 descriptors — takes under a millisecond, and Google Chrome's 12
    /// processes take under three. Spreading that across tasks would buy nothing, cost the
    /// stable ordering that makes snapshots comparable, and add a concurrency model to a loop of
    /// syscalls that does not need one. Cancellation is checked between processes, and the whole
    /// call runs off the main actor in the caller's own detached task.
    func snapshot(for processes: [RunningProcess], bundleURL: URL) throws -> OpenFileSnapshot {
        let startedAt = Date()
        let readings = try readings(for: processes)
        return OpenFileSnapshot(applicationURL: bundleURL, readings: readings,
                                startedAt: startedAt, completedAt: Date())
    }
}

enum OpenFileInspectorError: LocalizedError {
    case descriptorsUnavailable
    var errorDescription: String? { "The open descriptors of this process could not be read." }
}
