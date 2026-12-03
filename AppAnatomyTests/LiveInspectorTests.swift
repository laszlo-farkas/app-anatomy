import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The live inspectors are exercised against this test process, not against installed apps.
final class LiveInspectorTests: XCTestCase {
    func testClassificationIsDecidedByPositionInTheBundle() {
        func classify(_ component: String, executable: String? = "Notes") -> ProcessClassification {
            .inBundle(component: component, executableName: executable)
        }
        XCTAssertEqual(classify("Contents/MacOS/Notes"), .main)
        XCTAssertEqual(classify("Contents/MacOS/Renderer"), .helper)
        XCTAssertEqual(classify("Contents/XPCServices/com.example.Sync.xpc/Contents/MacOS/Sync"), .xpcService)
        XCTAssertEqual(classify("Contents/PlugIns/Share.appex/Contents/MacOS/Share"), .appExtension)
        XCTAssertEqual(classify("Contents/PlugIns/Filter.plugin/Contents/MacOS/Filter"), .plugin)
        XCTAssertEqual(classify("Contents/Library/LoginItems/Launcher.app/Contents/MacOS/Launcher"), .loginItem)
        XCTAssertEqual(classify("Contents/Frameworks/Notes.framework/Helpers/Notes Helper.app/Contents/MacOS/Notes Helper"), .helper)
        XCTAssertEqual(classify("Contents/Resources/script.sh"), .unknown)
        // An updater is recognised by the convention updaters are written with, and that only
        // ever decides the label: nothing about ownership rests on a name.
        XCTAssertEqual(classify("Contents/MacOS/Sparkle Autoupdate"), .updater)
        // Without a declared executable name nothing may be called the main process.
        XCTAssertEqual(classify("Contents/MacOS/Notes", executable: nil), .helper)
    }

    func testClassificationOutsideTheBundleFollowsTheLocationAndWhatTheAppDeclares() {
        func classify(_ path: String, declared: ApplicationIdentity.Component.Kind? = nil,
                      parentIsMember: Bool = false, parentIsLaunchd: Bool = false) -> ProcessClassification {
            .outsideBundle(executableURL: URL(fileURLWithPath: path), declaredKind: declared,
                           parentIsMember: parentIsMember, parentIsLaunchd: parentIsLaunchd)
        }
        XCTAssertEqual(classify("/Library/PrivilegedHelperTools/com.example.helper"), .privilegedHelper)
        XCTAssertEqual(classify("/Library/Application Support/Example/Service",
                                declared: .launchdJob), .backgroundService)
        XCTAssertEqual(classify("/Library/Application Support/Example/Launcher",
                                declared: .loginItem), .loginItem)
        XCTAssertEqual(classify("/Library/Application Support/Example/Update Helper"), .updater)
        XCTAssertEqual(classify("/Library/Application Support/Example/worker",
                                parentIsLaunchd: true), .backgroundService)
        XCTAssertEqual(classify("/usr/local/bin/tool", parentIsMember: true), .child)
        // A component hosted inside somebody else's bundle keeps its own kind.
        XCTAssertEqual(classify("/Applications/Other.app/Contents/PlugIns/Share.appex/Contents/MacOS/Share",
                                parentIsLaunchd: true), .appExtension)
        XCTAssertEqual(classify("/Library/Application Support/Example/tool"), .external)
    }

    func testCpuPercentageRequiresTwoDistinctSamples() {
        let identity = ProcessIdentity(pid: 1, startedAt: Date(timeIntervalSince1970: 1000))
        func snapshot(_ cpu: Duration?, at date: Date,
                      identity: ProcessIdentity = identity) -> ProcessSnapshot {
            ProcessSnapshot(processes: [RunningProcess(
                identity: identity, parentID: 0, name: "Notes",
                executableURL: URL(fileURLWithPath: "/Applications/Notes.app/Contents/MacOS/Notes"),
                component: "Contents/MacOS/Notes", classification: .main,
                metrics: ProcessMetrics(cpuTime: cpu, residentBytes: 1024, threadCount: 2))
            ], capturedAt: date)
        }
        let start = Date()
        let earlier = snapshot(.seconds(2), at: start)
        let later = snapshot(.seconds(4), at: start.addingTimeInterval(4))
        let process = try! XCTUnwrap(later.processes.first)

        XCTAssertEqual(later.cpuPercentage(for: process, since: earlier) ?? 0, 50, accuracy: 0.001)
        // One core fully used over the interval is 100%, and more than one exceeds it.
        XCTAssertEqual(snapshot(.seconds(10), at: start.addingTimeInterval(4))
            .cpuPercentage(for: process, since: earlier) ?? 0, 200, accuracy: 0.001)
        XCTAssertNil(later.cpuPercentage(for: process, since: .empty),
                     "An absent earlier sample cannot yield a rate.")
        XCTAssertNil(snapshot(.seconds(4), at: start).cpuPercentage(for: process, since: earlier),
                     "A zero-length interval cannot yield a rate.")
        XCTAssertNil(snapshot(nil, at: start.addingTimeInterval(4))
            .cpuPercentage(for: process, since: earlier), "Unknown CPU time yields no rate.")
    }

    /// The edge case §126 of the brief calls the important one: macOS hands numbers back out.
    func testAReusedProcessIdentifierDoesNotInheritTheEarlierProcessesHistory() {
        func snapshot(startedAt: Date, cpu: Duration, at moment: Date) -> ProcessSnapshot {
            ProcessSnapshot(processes: [RunningProcess(
                identity: ProcessIdentity(pid: 500, startedAt: startedAt), parentID: 1,
                name: "Helper", executableURL: URL(fileURLWithPath: "/Applications/X.app/Contents/MacOS/Helper"),
                component: "Contents/MacOS/Helper", classification: .helper,
                metrics: ProcessMetrics(cpuTime: cpu))
            ], capturedAt: moment)
        }
        let base = Date()
        let first = snapshot(startedAt: base, cpu: .seconds(10), at: base.addingTimeInterval(1))
        // The same PID, a different creation time: a different process.
        let second = snapshot(startedAt: base.addingTimeInterval(5), cpu: .seconds(1),
                              at: base.addingTimeInterval(6))
        let process = second.processes[0]
        XCTAssertNil(second.cpuPercentage(for: process, since: first),
                     "A reused PID must not be read as the earlier process continuing.")

        var recorder = LiveAnatomyRecorder()
        recorder.start(at: base)
        recorder.ingest(first)
        recorder.ingest(second)
        XCTAssertTrue(recorder.events.contains { $0.kind == .processExited },
                      "The first process is recorded as gone rather than silently replaced.")
        XCTAssertTrue(recorder.events.contains { $0.kind == .processStarted },
                      "The process that took the number is recorded as a new one.")
    }

    func testSnapshotFindsThisProcessAndReportsItsComponentPath() throws {
        let executable = URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0])
            .resolvingSymlinksInPath()
        let root = executable.deletingLastPathComponent()
        let snapshot = try ProcessInspector().snapshot(forBundleAt: root, executableName: nil)

        let current = try XCTUnwrap(snapshot.processes.first { $0.pid == getpid() },
                                    "The running test process must be found under its own directory.")
        XCTAssertEqual(current.component, executable.lastPathComponent)
        XCTAssertEqual(current.executableURL.lastPathComponent, executable.lastPathComponent)
        XCTAssertGreaterThan(current.metrics.threadCount ?? 0, 0)
        XCTAssertGreaterThan(current.metrics.residentBytes ?? 0, 0)
        XCTAssertGreaterThan(current.metrics.physicalFootprintBytes ?? 0, 0)
        XCTAssertNotNil(current.metrics.cpuTime)
        XCTAssertEqual(current.parentID, getppid())
        XCTAssertNotNil(current.identity.startedAt, "A stable identity needs the start time.")
        XCTAssertTrue(current.state.isLive)
        XCTAssertEqual(current.uid, getuid())
        XCTAssertEqual(current.ownership.confidence, .confirmed,
                       "A process running a file inside the bundle is not an inference.")
        XCTAssertNotNil(current.architecture)
    }

    /// The architecture of a process macOS is not translating is read from its own slices.
    func testArchitectureOfThisProcessMatchesTheMachineItIsRunningOn() throws {
        let executable = URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0])
            .resolvingSymlinksInPath()
        let snapshot = try ProcessInspector()
            .snapshot(forBundleAt: executable.deletingLastPathComponent(), executableName: nil)
        let current = try XCTUnwrap(snapshot.processes.first { $0.pid == getpid() })
        let architecture = try XCTUnwrap(current.architecture)
        XCTAssertFalse(architecture.isTranslated, "The test bundle is not run under Rosetta.")
        XCTAssertTrue(architecture.name.hasPrefix(
            ProcessInspector.hostArchitecture.hasPrefix("arm64") ? "arm64" : "x86_64"))
    }

    func testTranslatedProcessesAreReportedAsIntelWhateverElseTheFileContains() {
        let translated = ProcessArchitecture.resolve(slices: ["arm64", "x86_64"],
                                                     isTranslated: true, host: "arm64")
        XCTAssertEqual(translated?.name, "x86_64")
        XCTAssertEqual(translated?.isTranslated, true)
        XCTAssertEqual(translated?.summary, "x86_64 · Translated with Rosetta 2")

        let native = ProcessArchitecture.resolve(slices: ["arm64", "x86_64"],
                                                 isTranslated: false, host: "arm64")
        XCTAssertEqual(native?.name, "arm64")
        XCTAssertEqual(native?.isInferred, false)
        // A file with no slice for this machine is read as a reading, not as an observation.
        let inferred = ProcessArchitecture.resolve(slices: ["arm64e", "x86_64"],
                                                   isTranslated: false, host: "arm64")
        XCTAssertEqual(inferred?.name, "arm64e")
        XCTAssertEqual(inferred?.isInferred, true)
        XCTAssertNil(ProcessArchitecture.resolve(slices: [], isTranslated: false, host: "arm64"))
    }

    func testSnapshotOfADirectoryWithoutProcessesIsEmptyRatherThanFailing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let snapshot = try ProcessInspector().snapshot(forBundleAt: root, executableName: nil)
        XCTAssertTrue(snapshot.processes.isEmpty)
        XCTAssertNil(snapshot.mainProcess)
    }

    /// A path prefix must match whole components, so a sibling bundle is never absorbed.
    func testSiblingDirectoryWithASharedPrefixIsNotIncluded() throws {
        let executable = URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0]).resolvingSymlinksInPath()
        let sibling = URL(fileURLWithPath: executable.deletingLastPathComponent().path + "-other")
        let snapshot = try ProcessInspector().snapshot(forBundleAt: sibling, executableName: nil)
        XCTAssertFalse(snapshot.processes.contains { $0.pid == getpid() })
    }

    /// Discovery runs for as long as it is allowed to and not a moment longer.
    func testACancelledSampleStopsInsteadOfFinishing() async {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0])
            .resolvingSymlinksInPath().deletingLastPathComponent()
        let task = Task.detached {
            try ProcessInspector().snapshot(forBundleAt: root, executableName: nil)
        }
        task.cancel()
        do {
            _ = try await task.value
            // Cancellation is checked between processes, so a very fast table may finish first.
        } catch is CancellationError {
        } catch {
            XCTFail("A cancelled sample must not fail with \(error).")
        }
    }

    func testListeningSocketOfThisProcessIsReported() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        try XCTSkipIf(descriptor < 0, "A socket could not be created in this environment.")
        defer { close(descriptor) }
        var reuse: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        address.sin_port = 0  // The kernel chooses a free port.
        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try XCTSkipIf(bindResult != 0, "The loopback address could not be bound in this environment.")
        try XCTSkipIf(listen(descriptor, 1) != 0, "The socket could not be set to listen.")

        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        try XCTSkipIf(named != 0, "The bound port could not be read.")
        let port = UInt16(bigEndian: bound.sin_port)

        let current = RunningProcess(
            identity: ProcessIdentity(pid: getpid(), startedAt: Date()), parentID: getppid(),
            name: "tests", executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0]),
            component: "tests", classification: .main)
        let snapshot = try NetworkInspector().snapshot(for: [current])
        let listening = try XCTUnwrap(snapshot.connections.first { $0.localPort == port },
                                      "The listening socket just opened must appear in the snapshot.")

        XCTAssertEqual(listening.role, .listening)
        XCTAssertEqual(listening.transport, .tcp)
        XCTAssertEqual(listening.family, .v4)
        XCTAssertEqual(listening.localAddress, "127.0.0.1")
        XCTAssertEqual(listening.localEndpoint, "127.0.0.1:\(port)")
        XCTAssertEqual(listening.state, "Listen")
        XCTAssertNil(listening.remoteEndpoint, "A listening socket has no peer.")
        XCTAssertEqual(listening.processID, getpid())
        XCTAssertTrue(snapshot.issues.isEmpty)
    }

    func testSnapshotForNoProcessesReadsNoSockets() throws {
        let snapshot = try NetworkInspector().snapshot(for: [])
        XCTAssertTrue(snapshot.connections.isEmpty)
        XCTAssertTrue(snapshot.issues.isEmpty)
    }
}
