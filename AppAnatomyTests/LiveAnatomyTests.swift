import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// Who a running process belongs to, and how sure we are allowed to be about it.
///
/// These are the tests that keep the live view from becoming a filtered Activity Monitor: the
/// interesting cases are all about refusing to claim more than the evidence carries.
final class ProcessOwnershipTests: XCTestCase {
    private let bundle = URL(fileURLWithPath: "/Applications/Example.app")

    private func identity(components: [ApplicationIdentity.Component] = []) -> ApplicationIdentity {
        ApplicationIdentity(
            bundleURL: bundle, bundleIdentifier: "com.example.Example", names: ["Example"],
            teamIdentifier: "ABCDE12345", components: components)
    }

    private func resolver(components: [ApplicationIdentity.Component] = []) -> ProcessOwnershipResolver {
        ProcessOwnershipResolver(identity: identity(components: components),
                                 executableName: "Example")
    }

    private func signing(_ identifier: String?, team: String?) -> SigningOwnership.Identity {
        SigningOwnership.Identity(signingIdentifier: identifier, teamIdentifier: team,
                                  presence: identifier == nil ? .unsigned : .signed)
    }

    // MARK: Inside the bundle

    func testAnExactExecutablePathInsideTheBundleIsConfirmed() throws {
        let component = try XCTUnwrap(resolver()
            .componentPath(for: "/Applications/Example.app/Contents/MacOS/Example"))
        XCTAssertEqual(component, "Contents/MacOS/Example")

        let (classification, ownership) = resolver().embedded(component: component)
        XCTAssertEqual(classification, .main)
        XCTAssertEqual(ownership.confidence, .confirmed)
        XCTAssertTrue(ownership.evidence.contains { $0.kind == .physicalContainment })
        XCTAssertTrue(ownership.evidence.contains { $0.kind == .declaredExecutable },
                      "The main process is the one Info.plist declares, and says so.")
    }

    func testAKnownHelperAndAKnownXpcServiceInsideTheBundleAreMappedToTheirComponents() throws {
        let helper = try XCTUnwrap(resolver().componentPath(
            for: "/Applications/Example.app/Contents/Helpers/Example Helper.app/Contents/MacOS/Example Helper"))
        XCTAssertEqual(resolver().embedded(component: helper).0, .helper)

        let service = try XCTUnwrap(resolver().componentPath(
            for: "/Applications/Example.app/Contents/XPCServices/com.example.Sync.xpc/Contents/MacOS/Sync"))
        XCTAssertEqual(resolver().embedded(component: service).0, .xpcService)
        XCTAssertEqual(resolver().embedded(component: service).1.confidence, .confirmed)
    }

    func testASiblingBundleSharingAPathPrefixIsNotInsideTheBundle() {
        XCTAssertNil(resolver().componentPath(for: "/Applications/Example.app.backup/Contents/MacOS/Example"))
        XCTAssertNil(resolver().componentPath(for: "/Applications/Example Pro.app/Contents/MacOS/Example"))
    }

    // MARK: Outside the bundle

    func testAPrivilegedHelperTheApplicationDeclaresIsConfirmedByItsSignedIdentifier() throws {
        let resolver = resolver(components: [.init(identifier: "com.example.Example.helper",
                                                   kind: .privilegedHelper)])
        let result = try XCTUnwrap(resolver.external(
            executableURL: URL(fileURLWithPath: "/Library/PrivilegedHelperTools/com.example.Example.helper"),
            signing: signing("com.example.Example.helper", team: "ABCDE12345"),
            bundleIdentifier: nil, parent: nil, parentIsLaunchd: true))
        XCTAssertEqual(result.0, .privilegedHelper)
        XCTAssertEqual(result.1.confidence, .confirmed)
        XCTAssertTrue(result.1.evidence.contains { $0.kind == RelationshipEvidenceKind.componentIdentifier })
    }

    func testTheSameTeamAloneNeverConfirmsOwnership() throws {
        // A vendor signs every application it ships with one team identifier. "Same team"
        // places a process with the vendor, never with this application.
        let result = try XCTUnwrap(resolver().external(
            executableURL: URL(fileURLWithPath: "/Applications/Example Other.app/Contents/MacOS/Other"),
            signing: signing("com.example.Other", team: "ABCDE12345"),
            bundleIdentifier: "com.example.Other", parent: nil, parentIsLaunchd: false))
        XCTAssertEqual(result.1.confidence, .possible,
                       "A shared vendor is supporting evidence and nothing more.")
        XCTAssertTrue(result.1.evidence.contains { $0.kind == .sameTeam })
        XCTAssertFalse(result.1.evidence.contains { $0.strength == .decisive })
    }

    func testAnIdentifierInsideTheApplicationsNamespaceIsLikelyButNotConfirmed() throws {
        let result = try XCTUnwrap(resolver().external(
            executableURL: URL(fileURLWithPath: "/Library/Application Support/Example/Updater"),
            signing: signing("com.example.Example.Updater", team: "ABCDE12345"),
            bundleIdentifier: nil, parent: nil, parentIsLaunchd: true))
        XCTAssertEqual(result.0, .updater)
        XCTAssertEqual(result.1.confidence, .likely)
    }

    func testADifferentTeamIsRecordedAsACaveatRatherThanARefutation() throws {
        let result = try XCTUnwrap(resolver().external(
            executableURL: URL(fileURLWithPath: "/Library/Application Support/Example/Sparkle Autoupdate"),
            signing: signing("com.example.Example.Sparkle", team: "ZZZZZ99999"),
            bundleIdentifier: nil, parent: nil, parentIsLaunchd: false))
        XCTAssertEqual(result.1.confidence, .likely,
                       "The signed identifier still carries the claim.")
        XCTAssertTrue(result.1.evidence.contains { $0.kind == RelationshipEvidenceKind.differentTeam && $0.polarity == .contradicts },
                      "Who signed it is worth knowing even when it does not change the verdict.")
    }

    func testAProcessWithNothingAffirmativeIsNotClaimedAtAll() {
        XCTAssertNil(resolver().external(
            executableURL: URL(fileURLWithPath: "/Library/Application Support/Somebody/Example Tool"),
            signing: signing(nil, team: nil), bundleIdentifier: nil,
            parent: nil, parentIsLaunchd: false),
            "Resembling the application's name is not a reason to list a process as its own.")
    }

    func testAChildProcessIsRelatedButItsParentageIsNotOwnership() throws {
        let parent = RunningProcess(
            identity: ProcessIdentity(pid: 4217, startedAt: Date()), parentID: 1, name: "Example",
            executableURL: URL(fileURLWithPath: "/Applications/Example.app/Contents/MacOS/Example"),
            component: "Contents/MacOS/Example", classification: .main)
        let result = try XCTUnwrap(resolver().external(
            executableURL: URL(fileURLWithPath: "/usr/local/bin/ffmpeg"),
            signing: signing(nil, team: nil), bundleIdentifier: nil,
            parent: parent, parentIsLaunchd: false))
        XCTAssertEqual(result.0, .child)
        XCTAssertEqual(result.1.confidence, .possible,
                       "A parent is not an owner; what it started may be somebody else's code.")
        XCTAssertTrue(result.1.evidence.contains { $0.kind == .processParent })
    }

    func testALaunchdParentedComponentIsStillTheApplicationsWhenItsSignatureSaysSo() throws {
        let resolver = resolver(components: [.init(identifier: "com.example.Example.Agent",
                                                   kind: .launchdJob)])
        let result = try XCTUnwrap(resolver.external(
            executableURL: URL(fileURLWithPath: "/Library/Application Support/Example/Agent"),
            signing: signing("com.example.Example.Agent", team: "ABCDE12345"),
            bundleIdentifier: nil, parent: nil, parentIsLaunchd: true))
        XCTAssertEqual(result.0, .backgroundService)
        XCTAssertEqual(result.1.confidence, .confirmed,
                       "Being started by launchd says something about launchd, not about ownership.")
    }

    // MARK: Candidates

    func testOnlyProcessesWithAReasonToBeExaminedAreExamined() {
        let resolver = resolver()
        XCTAssertFalse(resolver.isCandidate(executablePath: "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock",
                                            parentIsMember: false),
                       "Nothing under /System is a third-party application's component.")
        XCTAssertFalse(resolver.isCandidate(executablePath: "/usr/libexec/secinitd", parentIsMember: false))
        XCTAssertFalse(resolver.isCandidate(executablePath: "/Applications/Unrelated.app/Contents/MacOS/Unrelated",
                                            parentIsMember: false))
        XCTAssertTrue(resolver.isCandidate(executablePath: "/Library/PrivilegedHelperTools/com.example.Example.helper",
                                           parentIsMember: false))
        XCTAssertTrue(resolver.isCandidate(executablePath: "/usr/local/bin/anything",
                                           parentIsMember: true),
                      "A child of a process already claimed is always worth examining.")
    }

    /// Being started by the application does not make macOS's own tools the application's.
    ///
    /// The order matters and is the only thing standing between "it spawned a shell" and "it
    /// owns a shell": the system-location test runs before parentage, so an application that
    /// shells out to `sleep`, a scripting runtime or `git` never puts them in its own reading.
    func testASystemToolSpawnedByTheApplicationIsStillNotExamined() {
        let resolver = resolver()
        for tool in ["/bin/sleep", "/bin/zsh", "/usr/bin/python3", "/usr/bin/git"] {
            XCTAssertFalse(resolver.isCandidate(executablePath: tool, parentIsMember: true),
                           "\(tool) is macOS's, whoever started it.")
        }
    }

    /// Where a component sits must not decide whether its evidence is ever read.
    ///
    /// macOS keeps inventing places for an application's own code to run from — a code-sign
    /// clone under the per-user temporary directory, a system extension under
    /// `/Library/SystemExtensions`. Each of those carries a signature that settles the question
    /// outright, and an allowlist of directories would have thrown it away unread.
    func testAnExecutableInAnUnfamiliarLocationIsStillWorthExamining() {
        let resolver = resolver()
        XCTAssertTrue(resolver.isCandidate(
            executablePath: "/private/var/folders/ab/cd/X/com.example.Example.code_sign_clone/clone.XYZ/Example.app.bundle/Contents/MacOS/Example",
            parentIsMember: false),
            "A clone of the application's own code is not disqualified by the folder it sits in.")
        XCTAssertTrue(resolver.isCandidate(
            executablePath: "/Library/SystemExtensions/1234-ABCD/com.example.Example.Shield.systemextension/Contents/MacOS/com.example.Example.Shield",
            parentIsMember: false),
            "A system extension is installed where macOS puts it, not where a list expects it.")
    }

    /// Widening where we look must not widen what we claim.
    func testExaminingAProcessIsNotClaimingIt() {
        let resolver = resolver()
        let imposter = "/tmp/anywhere/Example Helper.app/Contents/MacOS/imposter"
        XCTAssertTrue(resolver.isCandidate(executablePath: imposter, parentIsMember: false),
                      "A path carrying the application's name is worth a signature read.")
        XCTAssertNil(resolver.external(executableURL: URL(fileURLWithPath: imposter),
                                       signing: signing(nil, team: nil), bundleIdentifier: nil,
                                       parent: nil, parentIsLaunchd: false),
                     "A name in a path is not evidence, so nothing is claimed.")
    }

    /// Looking in more places must not start pulling in a vendor's other applications.
    ///
    /// `external(…)` grades a shared team as `possible` rather than refusing it outright — see
    /// `testTheSameTeamAloneNeverConfirmsOwnership` — so what keeps a sibling application out of
    /// the reading is the candidate gate, and it has to keep doing that without a location rule.
    func testAnotherApplicationByTheSameVendorIsNotExamined() {
        XCTAssertFalse(resolver().isCandidate(
            executablePath: "/Applications/Sibling.app/Contents/MacOS/Sibling",
            parentIsMember: false),
            "Another application by the same vendor does not carry this one's name.")
    }

    /// The clone case end to end: the signature, not the location, is what decides.
    func testTheApplicationsOwnSignatureClaimsItWhereverItRunsFrom() throws {
        let clone = URL(fileURLWithPath: "/private/var/folders/ab/cd/X/com.example.Example.code_sign_clone/clone.XYZ/Example.app.bundle/Contents/MacOS/Example")
        let (_, ownership) = try XCTUnwrap(resolver().external(
            executableURL: clone, signing: signing("com.example.Example", team: "ABCDE12345"),
            bundleIdentifier: "com.example.Example", parent: nil, parentIsLaunchd: true))
        XCTAssertEqual(ownership.confidence, .confirmed)
        XCTAssertTrue(ownership.evidence.contains {
            $0.kind == RelationshipEvidenceKind.bundleIdentifier && $0.strength == .decisive
        }, "Nobody else can sign code under this application's own identifier.")
    }

    /// An application running its own declared executable is not a background service, whoever
    /// started it and wherever the copy sits.
    func testTheApplicationsOwnExecutableOutsideTheBundleIsTheMainProcess() throws {
        let clone = URL(fileURLWithPath: "/private/var/folders/ab/cd/X/clone.XYZ/Example.app.bundle/Contents/MacOS/Example")
        let (classification, _) = try XCTUnwrap(resolver().external(
            executableURL: clone, signing: signing("com.example.Example", team: "ABCDE12345"),
            bundleIdentifier: "com.example.Example", parent: nil, parentIsLaunchd: true))
        XCTAssertEqual(classification, .main,
                       "launchd starting it says something about launchd, not about what it is.")
    }

    /// The same discipline `inBundle` uses: without the declaration, nothing is called main.
    func testAnotherExecutableSignedAsTheApplicationIsNotCalledTheMainProcess() throws {
        let other = URL(fileURLWithPath: "/private/var/folders/ab/cd/X/clone.XYZ/Example.app.bundle/Contents/MacOS/Renderer")
        let (classification, ownership) = try XCTUnwrap(resolver().external(
            executableURL: other, signing: signing("com.example.Example", team: "ABCDE12345"),
            bundleIdentifier: "com.example.Example", parent: nil, parentIsLaunchd: true))
        XCTAssertNotEqual(classification, .main,
                          "It is not the executable Info.plist declares, so the label would be a guess.")
        XCTAssertEqual(ownership.confidence, .confirmed,
                       "The claim still rests on the signature; only the label is withheld.")
    }

    /// A system extension is claimed at the strength its identifier earns, and no higher.
    func testAnIdentifierInsideTheNamespaceIsStrongButNotDecisive() throws {
        let extensionURL = URL(fileURLWithPath: "/Library/SystemExtensions/1234-ABCD/com.example.Example.Shield.systemextension/Contents/MacOS/com.example.Example.Shield")
        let (_, ownership) = try XCTUnwrap(resolver().external(
            executableURL: extensionURL, signing: signing("com.example.Example.Shield", team: "ABCDE12345"),
            bundleIdentifier: "com.example.Example.Shield", parent: nil, parentIsLaunchd: true))
        XCTAssertEqual(ownership.confidence, .likely,
                       "A namespace is the code's own claim, which is strong and not decisive.")
        XCTAssertFalse(ownership.evidence.contains { $0.strength == .decisive })
    }
}

/// Turning samples into a session: what started, what ended, and what the totals are.
final class LiveAnatomyRecorderTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    /// The metrics are optional so a process macOS would not measure can be expressed. The
    /// defaults are the zeros they always were, so every existing caller reads the same.
    private func process(_ pid: pid_t, name: String, classification: ProcessClassification,
                         component: String?, started: TimeInterval = 0,
                         cpu: Duration? = nil, resident: UInt64? = 0,
                         footprint: UInt64? = 0, threads: Int? = 1,
                         state: ProcessState = .running, parent: pid_t = 1) -> RunningProcess {
        RunningProcess(
            identity: ProcessIdentity(pid: pid, startedAt: base.addingTimeInterval(started)),
            parentID: parent, name: name,
            executableURL: URL(fileURLWithPath: "/Applications/Example.app/\(component ?? name)"),
            component: component, classification: classification,
            ownership: .embedded(component: component ?? name, bundleName: "Example.app",
                                 classification: classification),
            state: state,
            metrics: ProcessMetrics(cpuTime: cpu, residentBytes: resident,
                                    physicalFootprintBytes: footprint, threadCount: threads))
    }

    private func snapshot(_ processes: [RunningProcess], at offset: TimeInterval,
                          restricted: Int = 0) -> ProcessSnapshot {
        ProcessSnapshot(processes: processes, capturedAt: base.addingTimeInterval(offset),
                        restrictedCount: restricted)
    }

    // MARK: Session

    func testASessionRecordsWhenItStartedAndStoppedWithoutTouchingTheApplication() {
        var recorder = LiveAnatomyRecorder()
        XCTAssertFalse(recorder.isRunning)
        recorder.start(at: base)
        XCTAssertTrue(recorder.isRunning)
        XCTAssertEqual(recorder.events.first?.kind, .sessionStarted)
        recorder.stop(at: base.addingTimeInterval(30))
        XCTAssertFalse(recorder.isRunning)
        XCTAssertEqual(recorder.duration(at: base.addingTimeInterval(90))?.seconds, 30,
                       "A stopped session's duration is fixed at the moment it stopped.")
        XCTAssertEqual(recorder.events.last?.kind, .sessionEnded)
    }

    // MARK: Run state

    func testRunStateIsReadFromTheProcessesRatherThanFromIntent() {
        var recorder = LiveAnatomyRecorder()
        XCTAssertEqual(recorder.state, .unknown, "Before the first sample nothing is known.")

        recorder.ingest(snapshot([], at: 0))
        XCTAssertEqual(recorder.state, .notRunning)

        let main = process(10, name: "Example", classification: .main,
                           component: "Contents/MacOS/Example", started: 9.5)
        recorder.ingest(snapshot([main], at: 10))
        XCTAssertEqual(recorder.state, .launching, "A process the kernel just created is opening.")

        recorder.ingest(snapshot([main], at: 30))
        XCTAssertEqual(recorder.state, .running)

        let exiting = process(10, name: "Example", classification: .main,
                              component: "Contents/MacOS/Example", started: 9.5, state: .exiting)
        recorder.ingest(snapshot([exiting], at: 40))
        XCTAssertEqual(recorder.state, .terminating)
    }

    /// The observation the whole section exists to make: the app is closed and things run on.
    func testComponentsOutlivingTheMainApplicationAreReportedAsBackgroundComponents() {
        var recorder = LiveAnatomyRecorder()
        let main = process(10, name: "Example", classification: .main,
                           component: "Contents/MacOS/Example")
        let updater = process(11, name: "Example Updater", classification: .updater, component: nil)
        recorder.ingest(snapshot([main, updater], at: 5))
        recorder.ingest(snapshot([updater], at: 10))

        XCTAssertEqual(recorder.state, .backgroundOnly)
        XCTAssertEqual(recorder.backgroundComponents.map(\.name), ["Example Updater"])
        XCTAssertTrue(recorder.events.contains { $0.kind == .applicationExited })
        XCTAssertTrue(recorder.events.contains {
            $0.kind == .applicationExited && ($0.detail?.contains("1 component is still running") ?? false)
        })
    }

    // MARK: Lifecycle

    func testAProcessThatStartsAndEndsIsRecordedWithItsLifetime() {
        var recorder = LiveAnatomyRecorder()
        let main = process(10, name: "Example", classification: .main,
                           component: "Contents/MacOS/Example")
        let service = process(12, name: "Sync", classification: .xpcService,
                              component: "Contents/XPCServices/Sync.xpc/Contents/MacOS/Sync",
                              started: 4)
        recorder.start(at: base)
        recorder.ingest(snapshot([main], at: 2))
        recorder.ingest(snapshot([main, service], at: 6))
        recorder.ingest(snapshot([main], at: 8))

        XCTAssertTrue(recorder.events.contains { $0.kind == .processStarted && $0.title.contains("Sync") })
        let departed = try? XCTUnwrap(recorder.recent.first)
        XCTAssertEqual(departed?.name, "Sync")
        XCTAssertEqual(departed?.lifecycle, .exited)
        XCTAssertEqual(departed?.lifetime?.seconds ?? 0, 4, accuracy: 0.001,
                       "Measured from the kernel's start time, not from when we noticed.")
        XCTAssertFalse(recorder.current.processes.contains { $0.pid == 12 })
    }

    func testTheFirstSampleIsACensusRatherThanAListOfArrivals() {
        var recorder = LiveAnatomyRecorder()
        recorder.start(at: base)
        recorder.ingest(snapshot([
            process(10, name: "Example", classification: .main, component: "Contents/MacOS/Example"),
            process(11, name: "Helper", classification: .helper, component: "Contents/MacOS/Helper")
        ], at: 1))
        XCTAssertFalse(recorder.events.contains { $0.kind == .processStarted },
                       "Processes that were already running did not start while we watched.")
        XCTAssertTrue(recorder.events.contains { $0.kind == .applicationLaunched })
    }

    func testAProcessThatBecomesUnreadableIsNotReportedAsHavingExited() {
        var recorder = LiveAnatomyRecorder()
        let helper = process(11, name: "Helper", classification: .helper,
                             component: "Contents/MacOS/Helper")
        recorder.ingest(snapshot([helper], at: 1))
        recorder.ingest(snapshot([], at: 2, restricted: 3))

        XCTAssertEqual(recorder.recent.first?.lifecycle, .unknown)
        XCTAssertTrue(recorder.events.contains { $0.kind == .accessRestricted })
        XCTAssertFalse(recorder.events.contains { $0.kind == .processExited },
                       "A process we may not read is a different answer from a process that ended.")
    }

    func testDepartedProcessesAndEventsAreBounded() {
        var recorder = LiveAnatomyRecorder()
        recorder.recentLimit = 3
        recorder.historyLimit = 4
        recorder.eventLimit = 5
        for index in 0..<12 {
            let short = process(pid_t(100 + index), name: "Worker \(index)", classification: .child,
                                component: nil, started: TimeInterval(index))
            recorder.ingest(snapshot([short], at: TimeInterval(index) + 0.5))
            recorder.ingest(snapshot([], at: TimeInterval(index) + 0.9))
        }
        XCTAssertEqual(recorder.recent.count, 3)
        XCTAssertLessThanOrEqual(recorder.history.count, 4)
        XCTAssertLessThanOrEqual(recorder.events.count, 5)
        XCTAssertEqual(recorder.recent.first?.name, "Worker 11", "Most recent first.")
    }

    // MARK: Aggregation

    func testApplicationTotalsAddUpAcrossProcessesAndCpuMayExceedOneCore() {
        var recorder = LiveAnatomyRecorder()
        let first = [
            process(10, name: "Example", classification: .main, component: "Contents/MacOS/Example",
                    cpu: .seconds(1), resident: 400_000_000, footprint: 420_000_000, threads: 12),
            process(11, name: "Renderer", classification: .helper, component: "Contents/MacOS/Renderer",
                    cpu: .seconds(2), resident: 200_000_000, footprint: 260_000_000, threads: 8)
        ]
        let second = [
            process(10, name: "Example", classification: .main, component: "Contents/MacOS/Example",
                    cpu: .seconds(3), resident: 400_000_000, footprint: 420_000_000, threads: 12),
            process(11, name: "Renderer", classification: .helper, component: "Contents/MacOS/Renderer",
                    cpu: .seconds(5), resident: 200_000_000, footprint: 260_000_000, threads: 8)
        ]
        recorder.ingest(snapshot(first, at: 0))
        recorder.ingest(snapshot(second, at: 1))

        // Both processes run from inside the bundle, so both are established members and the
        // qualified half of every total is empty. That is the ordinary application, and its
        // numbers stay the plain sums they always were.
        let aggregate = recorder.aggregate
        XCTAssertEqual(aggregate.processCount.confirmed.value, 2)
        XCTAssertFalse(aggregate.processCount.hasQualified)
        XCTAssertEqual(aggregate.cpuPercentage.confirmed.value, 500, accuracy: 0.001,
                       "Two seconds and three seconds of CPU in one second is five cores' worth.")
        XCTAssertEqual(aggregate.residentBytes.confirmed.value, 600_000_000)
        XCTAssertEqual(aggregate.footprintBytes.confirmed.value, 680_000_000)
        XCTAssertEqual(aggregate.threadCount.confirmed.value, 20)

        let breakdown = recorder.current.breakdown(since: recorder.previous)
        XCTAssertEqual(breakdown.map(\.classification), [.main, .helper])
        XCTAssertEqual(breakdown[0].cpuPercentage.confirmed.value, 200, accuracy: 0.001)
        XCTAssertEqual(breakdown[1].footprintBytes.confirmed.value, 260_000_000)
    }

    func testTheHistorySeriesNeverContainsARateThatWasNotMeasured() {
        var recorder = LiveAnatomyRecorder()
        let sample = process(10, name: "Example", classification: .main,
                             component: "Contents/MacOS/Example", cpu: .seconds(1), footprint: 100)
        recorder.ingest(snapshot([sample], at: 0))
        XCTAssertEqual(recorder.history.count, 1)
        XCTAssertNil(recorder.history[0].cpuPercentage, "The first sample has no predecessor.")
        XCTAssertTrue(recorder.cpuSeries.isEmpty,
                      "A zero here would read as 'measured, and idle'.")
        XCTAssertEqual(recorder.memorySeries.count, 1)
    }

    func testPerProcessHistoryFollowsTheProcessAndIsDiscardedWhenItEnds() {
        var recorder = LiveAnatomyRecorder()
        let helper = process(11, name: "Helper", classification: .helper,
                             component: "Contents/MacOS/Helper", cpu: .seconds(1), footprint: 10)
        recorder.ingest(snapshot([helper], at: 0))
        recorder.ingest(snapshot([helper], at: 1))
        XCTAssertEqual(recorder.history(for: helper).count, 2)
        recorder.ingest(snapshot([], at: 2))
        XCTAssertTrue(recorder.history(for: helper).isEmpty)
    }

    // MARK: Hierarchy

    func testTheTreeFollowsParentageInsideTheApplicationOnly() {
        let main = process(10, name: "Example", classification: .main,
                           component: "Contents/MacOS/Example", parent: 1)
        let child = process(11, name: "Renderer", classification: .helper,
                            component: "Contents/MacOS/Renderer", parent: 10)
        let grandchild = process(12, name: "GPU", classification: .helper,
                                 component: "Contents/MacOS/GPU", parent: 11)
        let agent = process(13, name: "Agent", classification: .backgroundService,
                            component: nil, parent: 1)
        let snapshot = snapshot([main, child, grandchild, agent], at: 0)

        let roots = snapshot.tree()
        XCTAssertEqual(roots.count, 2, "A component launchd started is a root, not the app's child.")
        let first = try? XCTUnwrap(roots.first { $0.process.pid == 10 })
        XCTAssertEqual(first?.children.first?.process.pid, 11)
        XCTAssertEqual(first?.children.first?.children.first?.process.pid, 12)
        XCTAssertEqual(snapshot.treeRows().map(\.depth), [0, 1, 2, 0])
    }

    func testAProcessWhoseStaticComponentIsMissingStillAppearsWithItsExecutable() {
        let external = process(20, name: "com.example.helper", classification: .privilegedHelper,
                               component: nil)
        XCTAssertEqual(external.componentLabel, "com.example.helper")
        XCTAssertNil(external.component)
        let snapshot = snapshot([external], at: 0)
        XCTAssertEqual(snapshot.processes.count, 1)
        XCTAssertNil(snapshot.mainProcess)
    }

    // MARK: Export

    func testExportCarriesTheEvidenceAlongWithTheClaim() throws {
        var recorder = LiveAnatomyRecorder()
        recorder.start(at: base)
        let main = process(10, name: "Example", classification: .main,
                           component: "Contents/MacOS/Example", cpu: .seconds(1), footprint: 1024)
        recorder.ingest(snapshot([main], at: 1))
        recorder.ingest(snapshot([], at: 2))

        let json = LiveAnatomyExport.json(recorder, application: URL(fileURLWithPath: "/Applications/Example.app"),
                                          bundleIdentifier: "com.example.Example",
                                          now: base.addingTimeInterval(3))
        XCTAssertTrue(json.contains("\"relationship\"") || json.contains("departed"))
        let data = try XCTUnwrap(json.data(using: .utf8))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(LiveAnatomyExport.Document.self, from: data)
        XCTAssertEqual(document.session.bundleIdentifier, "com.example.Example")
        XCTAssertEqual(document.departed.first?.name, "Example")
        XCTAssertTrue(document.events.contains { $0.kind == RuntimeEvent.Kind.sessionStarted.rawValue })

        let markdown = LiveAnatomyExport.markdown(
            recorder, application: URL(fileURLWithPath: "/Applications/Example.app"),
            bundleIdentifier: "com.example.Example", now: base.addingTimeInterval(3))
        XCTAssertTrue(markdown.contains("# Live Anatomy — Example.app"))
        XCTAssertTrue(markdown.contains("Ended during") || markdown.contains("ended during")
                      || markdown.contains("Processes that ended during the session"))
    }

    // MARK: The exported contract

    /// The document as a script would read it, through a real JSON parser.
    private func exported(_ processes: [RunningProcess]) throws -> [String: Any] {
        var recorder = LiveAnatomyRecorder()
        recorder.ingest(snapshot(processes, at: 0))
        let json = LiveAnatomyExport.json(
            recorder, application: URL(fileURLWithPath: "/Applications/Example.app"),
            bundleIdentifier: "com.example.Example", now: base)
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
        return try XCTUnwrap(object as? [String: Any])
    }

    private func firstSample(_ processes: [RunningProcess]) throws -> [String: Any] {
        let samples = try XCTUnwrap(exported(processes)["samples"] as? [[String: Any]])
        return try XCTUnwrap(samples.first)
    }

    func testTheDocumentDeclaresTheSchemaItsSamplesActuallyKeep() throws {
        let json = try exported([process(10, name: "Example", classification: .main,
                                         component: "Contents/MacOS/Example")])
        XCTAssertEqual(json["schema"] as? String, "appanatomy.live-anatomy/2",
                       "The sample measurements became number|null, which /1 never promised.")
    }

    func testAMeasuredZeroIsWrittenAsZero() throws {
        let sample = try firstSample([
            process(10, name: "Example", classification: .main, component: "Contents/MacOS/Example",
                    resident: 0, footprint: 0, threads: 0)
        ])
        XCTAssertEqual(sample["residentBytes"] as? UInt64, 0)
        XCTAssertEqual(sample["physicalFootprintBytes"] as? UInt64, 0)
        XCTAssertEqual(sample["threadCount"] as? Int, 0)
    }

    func testAMeasuredValueIsWrittenAsThatNumber() throws {
        let sample = try firstSample([
            process(10, name: "Example", classification: .main, component: "Contents/MacOS/Example",
                    resident: 500, footprint: 1_024, threads: 7)
        ])
        XCTAssertEqual(sample["residentBytes"] as? UInt64, 500)
        XCTAssertEqual(sample["physicalFootprintBytes"] as? UInt64, 1_024)
        XCTAssertEqual(sample["threadCount"] as? Int, 7)
    }

    /// The three keys by name, and `null` rather than a missing key: a reader must be able to
    /// tell "macOS would not say" from "written by a version that had no such field".
    func testAnUnmeasurableProcessWritesNullAndNeverAFabricatedZero() throws {
        let sample = try firstSample([
            process(10, name: "Example", classification: .main, component: "Contents/MacOS/Example",
                    cpu: nil, resident: nil, footprint: nil, threads: nil)
        ])
        for key in ["residentBytes", "physicalFootprintBytes", "threadCount", "cpuPercentage"] {
            XCTAssertNotNil(sample.index(forKey: key), "\(key) must be present, carrying null.")
            XCTAssertTrue(sample[key] is NSNull, "\(key) must be null, not a manufactured value.")
            XCTAssertNil(sample[key] as? Int, "\(key) must not decode as a number.")
        }
        XCTAssertEqual(sample["processCount"] as? Int, 1,
                       "The process was there to be asked; that is not in doubt.")
    }

    func testOneUnreadableProcessDoesNotFloorTheWholeSample() throws {
        let sample = try firstSample([
            process(10, name: "Example", classification: .main, component: "Contents/MacOS/Example",
                    resident: 500, footprint: 1_024, threads: 7),
            process(11, name: "Helper", classification: .helper, component: "Contents/MacOS/Helper",
                    cpu: nil, resident: nil, footprint: nil, threads: nil)
        ])
        XCTAssertEqual(sample["physicalFootprintBytes"] as? UInt64, 1_024,
                       "The reading that was taken stands; the refused one adds nothing to it.")
        XCTAssertEqual(sample["processCount"] as? Int, 2)
    }

    func testTheDocumentStillDecodesBackIntoItsOwnType() throws {
        var recorder = LiveAnatomyRecorder()
        recorder.ingest(snapshot([
            process(10, name: "Example", classification: .main, component: "Contents/MacOS/Example",
                    cpu: nil, resident: nil, footprint: nil, threads: nil)
        ], at: 0))
        let json = LiveAnatomyExport.json(
            recorder, application: URL(fileURLWithPath: "/Applications/Example.app"),
            bundleIdentifier: "com.example.Example", now: base)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(LiveAnatomyExport.Document.self,
                                          from: try XCTUnwrap(json.data(using: .utf8)))
        XCTAssertNil(document.samples.first?.physicalFootprintBytes,
                     "A null decodes back to nothing, not to zero.")
    }
}
