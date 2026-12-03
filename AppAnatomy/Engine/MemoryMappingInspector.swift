import Darwin
import Foundation

/// Reads the files a process has mapped into its virtual memory, using `libproc` only.
///
/// One supported call does all of it: `proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, address, …)`,
/// declared in the public `<libproc.h>` since macOS 10.5, which returns the region at or after
/// `address` together with the vnode behind it. Walking a process means calling it again from
/// the end of each region until the kernel says there is nothing further. Nothing is injected,
/// no task port is claimed, no debugger is attached and no privilege is asked for: a process
/// this user owns answers, and one it does not own refuses.
///
/// The `errno` vocabulary was established by probing a running system rather than assumed, and
/// it is the same one the open file inspector found:
///
///     errno 0     answered
///     EPERM       macOS will not let this user read that process
///     ESRCH       the process was gone before it could be read
///     EINVAL      the walk reached the end of the address space — the normal terminator
///
/// That last one is the trap. The walk *always* ends in `EINVAL`, so treating a failed call as a
/// failed reading would discard every process's answer; and treating `EPERM` as "no mappings"
/// would report a refusal as a measurement of zero. Both are kept apart here.
struct MemoryMappingInspector: Sendable {
    /// How many regions one process may contribute before the walk stops and says so.
    ///
    /// Measured rather than guessed: the largest application probed (Visual Studio Code, 18
    /// processes) produced 205,014 regions in 0.104 s, and the ceiling sits an order of magnitude
    /// above that so it is never reached in ordinary use. It exists because the walk is driven by
    /// addresses the kernel returns, and a budget is the honest way to bound a loop whose end
    /// condition comes from outside.
    static let regionCeiling = 2_000_000

    var now: @Sendable () -> Date = { Date() }

    init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    // MARK: One process

    /// Walks one process's regions and keeps the file-backed ones.
    func read(_ process: RunningProcess) -> ProcessMappingReading {
        let pid = process.pid
        var mappings: [MemoryMapping] = []
        var anonymous = 0
        var unidentified = 0
        var address: UInt64 = 0
        var visited = 0
        let observedAt = now()

        // Why the walk stopped, when it stopped before the end of the address space. A partial
        // list reported as a whole one is the same mistake as a refusal reported as a zero, so
        // every early exit says so and nothing assumes the walk finished.
        var endedEarly: String?

        while visited < Self.regionCeiling {
            errno = 0
            var info = proc_regionwithpathinfo()
            let size = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
            let result = proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, address, &info, size)
            if result <= 0 {
                let code = errno
                // The end of the address space, which is how a complete walk finishes.
                if code == EINVAL || (code == 0 && visited > 0) { break }
                // Nothing was read at all, so the reading is an absence rather than a list.
                if visited == 0 {
                    return ProcessMappingReading(
                        process: process.identity, processName: process.name,
                        component: process.component, mappings: .absent(Self.absence(code, process)),
                        observedAt: observedAt)
                }
                // Something was read and then the process stopped answering — it exited, or the
                // kernel refused part way. What was read stands; that it is all of them does not.
                endedEarly = Self.interruption(code, process, after: visited)
                break
            }
            visited += 1

            let region = info.prp_prinfo
            let stat = info.prp_vip.vip_vi.vi_stat
            let path = Self.path(from: info.prp_vip)

            if stat.vst_ino == 0 {
                // No vnode identity. A path without one is recorded as a count, never as an
                // object: an identity worked out from a path is a fact the kernel did not report.
                if path.isEmpty { anonymous += 1 } else { unidentified += 1 }
            } else {
                mappings.append(MemoryMapping(
                    process: process.identity,
                    object: FileObjectIdentity(deviceID: stat.vst_dev, inode: stat.vst_ino),
                    path: path, address: region.pri_address, size: region.pri_size,
                    fileOffset: region.pri_offset, protection: region.pri_protection,
                    shareMode: region.pri_share_mode, linkCount: stat.vst_nlink,
                    observedAt: observedAt))
            }

            let next = region.pri_address &+ region.pri_size
            // The kernel answers with the region at or after the address it was given, so a
            // region that does not advance would walk the same address for ever. Stopping is the
            // only safe move, and saying so is what keeps the result honest.
            if next <= address {
                endedEarly = "The walk of \(process.name) (PID \(process.pid)) stopped at a region that did not advance the address, after \(visited) \(visited == 1 ? "region" : "regions"). What was read stands; whether it is all of them is not known."
                break
            }
            address = next
        }

        if visited >= Self.regionCeiling {
            endedEarly = "The walk of \(process.name) (PID \(process.pid)) reached its ceiling of \(Self.regionCeiling) regions. What was read stands; whether it is all of them is not known."
        }

        return ProcessMappingReading(
            process: process.identity, processName: process.name, component: process.component,
            mappings: .known(mappings, Self.confidence(process, regions: visited)),
            anonymousRegionCount: anonymous, unidentifiedRegionCount: unidentified,
            endedEarly: endedEarly, observedAt: observedAt)
    }

    // MARK: Every process

    func readings(for processes: [RunningProcess]) throws -> [ProcessMappingReading] {
        var readings: [ProcessMappingReading] = []
        readings.reserveCapacity(processes.count)
        for process in processes {
            try Task.checkCancellation()
            readings.append(read(process))
        }
        return readings
    }

    /// One reading of everything running from this bundle.
    func snapshot(for processes: [RunningProcess], bundleURL: URL?) throws -> MemoryMappingSnapshot {
        let started = now()
        let readings = try readings(for: processes)
        return MemoryMappingSnapshot(applicationURL: bundleURL, readings: readings,
                                     startedAt: started, completedAt: now())
    }

    // MARK: Interpretation

    /// What a refusal means, from `errno` and nothing else.
    private static func absence(_ code: Int32, _ process: RunningProcess) -> Absence {
        switch code {
        case EPERM, EACCES:
            .accessRestricted(
                because: "macOS does not let this user read the memory regions of \(process.name) (PID \(process.pid)).")
        case ESRCH:
            .unavailable(
                because: "\(process.name) (PID \(process.pid)) exited before its memory regions could be read.")
        default:
            .unreadable(
                because: "Asking macOS for the memory regions of \(process.name) (PID \(process.pid)) failed: \(systemMessage(code)) (errno \(code)).")
        }
    }

    /// Why a walk that had already answered stopped answering.
    private static func interruption(_ code: Int32, _ process: RunningProcess,
                                     after regions: Int) -> String {
        let read = "after \(regions) \(regions == 1 ? "region" : "regions")"
        return switch code {
        case ESRCH:
            "\(process.name) (PID \(process.pid)) exited while its regions were being read, \(read). What was read stands; whether it is all of them is not known."
        case EPERM, EACCES:
            "macOS stopped letting this user read the regions of \(process.name) (PID \(process.pid)) \(read). What was read stands; whether it is all of them is not known."
        default:
            "Reading the regions of \(process.name) (PID \(process.pid)) failed \(read): \(systemMessage(code)) (errno \(code)). What was read stands; whether it is all of them is not known."
        }
    }

    private static func confidence(_ process: RunningProcess, regions: Int) -> Confidence {
        .observed("Walked \(regions) memory \(regions == 1 ? "region" : "regions") of \(process.name) (PID \(process.pid)) with PROC_PIDREGIONPATHINFO.",
                  by: .openFiles)
    }

    private static func systemMessage(_ code: Int32) -> String {
        String(cString: strerror(code))
    }

    /// The path the kernel reported, which is often empty and is never invented.
    private static func path(from vnode: vnode_info_path) -> String {
        withUnsafePointer(to: vnode.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }
}
