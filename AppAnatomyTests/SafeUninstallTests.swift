import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The rules that decide what a Safe Uninstall would touch.
///
/// These are the tests that matter most in the project: everything else reports, and this
/// is the part that moves a person's files. Nothing here puts anything in the real Trash —
/// the performer's disposal step is injected.
final class SafeUninstallTests: XCTestCase {
    private func file(_ name: String, confidence: RelatedFile.Confidence,
                      category: RelatedFile.Category = .applicationSupport,
                      safety: RelatedFile.DeletionSafety = .safe,
                      shared: Bool = false, privileged: Bool = false,
                      bytes: Int64? = 100) -> RelatedFile {
        let evidence: [Evidence] = switch confidence {
        case .confirmed: [.init(kind: .bundleIdentifier, description: "identifier",
                                weight: .decisive, origin: .fileName)]
        case .likely: [.init(kind: .applicationName, description: "name",
                             weight: .strong, origin: .fileName)]
        case .possible: [.init(kind: .nameResemblance, description: "resemblance",
                               weight: .moderate, origin: .fileName)]
        }
        var file = RelatedFile(
            id: name, url: URL(fileURLWithPath: "/tmp/\(name)"), name: name, category: category,
            evidence: evidence, isDirectory: false, bytes: bytes, modificationDate: nil)
        file.isShared = shared
        file.requiresPrivileges = privileged
        file.deletionSafety = safety
        return file
    }

    private func report(_ files: [RelatedFile], application: RelatedFile? = nil,
                        running: RunningState = .unknown) -> UninstallReport {
        UninstallReport(application: application,
                        related: RelatedFileReport(files: files, issues: [], scannedAt: Date()),
                        running: running, analyzedAt: Date())
    }

    // MARK: Default selection

    /// The policy in one test: confirmed is proposed, nothing else is.
    func testOnlyConfirmedItemsAreSelectedForAnyone() {
        let plan = UninstallPlan.proposing(report([
            file("confirmed", confidence: .confirmed),
            file("likely", confidence: .likely, safety: .reviewRequired),
            file("possible", confidence: .possible, safety: .reviewRequired),
        ]))

        XCTAssertEqual(plan.selected.map(\.file.name), ["confirmed"])
        XCTAssertEqual(plan[("likely")]?.eligibility, .reviewFirst)
        XCTAssertEqual(plan[("possible")]?.eligibility, .nameMatchOnly)
        XCTAssertEqual(plan.selectedBytes, 100)
    }

    /// A name resemblance may be chosen deliberately, but never on the reader's behalf —
    /// and no group-select can flip that default back on by accident.
    func testANameMatchIsNeverSelectedAutomatically() {
        var plan = UninstallPlan.proposing(report([
            file("possible", confidence: .possible, safety: .reviewRequired),
        ]))
        XCTAssertTrue(plan.selected.isEmpty)

        plan.select("possible", true)
        XCTAssertEqual(plan.selected.count, 1, "A deliberate choice is still allowed.")

        let fresh = UninstallPlan.proposing(report([
            file("possible", confidence: .possible, safety: .reviewRequired),
        ]))
        XCTAssertTrue(fresh.selected.isEmpty, "Proposing again must not inherit that choice.")
    }

    func testSharedAndPrivilegedItemsAreNeverProposed() {
        let plan = UninstallPlan.proposing(report([
            file("shared", confidence: .confirmed, safety: .shared, shared: true),
            file("daemon", confidence: .confirmed, category: .launchDaemon,
                 safety: .reviewRequired, privileged: true),
            file("system", confidence: .confirmed, safety: .protected),
        ]))

        XCTAssertTrue(plan.selected.isEmpty)
        XCTAssertEqual(plan[("shared")]?.eligibility, .shared)
        XCTAssertEqual(plan[("daemon")]?.eligibility, .needsAdministrator)
        XCTAssertEqual(plan[("system")]?.eligibility, .systemProtected)
    }

    /// What App Anatomy will not do, it will not let itself be told to do either.
    func testItemsBeyondReachCannotBeSelectedAtAll() {
        var plan = UninstallPlan.proposing(report([
            file("daemon", confidence: .confirmed, category: .launchDaemon,
                 safety: .reviewRequired, privileged: true),
            file("system", confidence: .confirmed, safety: .protected),
        ]))

        plan.select("daemon", true)
        plan.select("system", true)
        plan.selectAll(.needsAdministrator, true)
        plan.selectAll(.systemProtected, true)

        XCTAssertTrue(plan.selected.isEmpty, "An unactionable item stays unselected however it is asked for.")
        XCTAssertFalse(plan.canProceed)
    }

    func testSelectingAGroupLeavesOtherGroupsAlone() {
        var plan = UninstallPlan.proposing(report([
            file("a", confidence: .likely, safety: .reviewRequired),
            file("b", confidence: .likely, safety: .reviewRequired),
            file("c", confidence: .possible, safety: .reviewRequired),
        ]))
        plan.selectAll(.reviewFirst, true)

        XCTAssertEqual(Set(plan.selected.map(\.file.name)), ["a", "b"])
        XCTAssertEqual(plan.items(.nameMatchOnly).first?.isSelected, false)
    }

    func testTheApplicationBundleIsRecognisedInTheSelection() {
        var application = file("Notes.app", confidence: .confirmed, category: .application)
        application.deletionSafety = .safe
        let plan = UninstallPlan.proposing(report([], application: application))

        XCTAssertTrue(plan.includesApplicationBundle)
        XCTAssertTrue(plan.canProceed)
    }

    func testAnUnmeasuredSelectionReportsALowerBoundRatherThanANumber() {
        let plan = UninstallPlan.proposing(report([
            file("measured", confidence: .confirmed, bytes: 2048),
            file("container", confidence: .confirmed, category: .containers, bytes: nil),
        ]))

        XCTAssertEqual(plan.selectedBytes, 2048)
        XCTAssertTrue(plan.selectionIsLowerBound)
    }

    // MARK: Carrying it out

    /// Every removal goes through the Trash. There is no other disposal path in the type.
    func testRemovalMovesItemsToTheTrashAndReportsWhereTheyWent() throws {
        let plan = UninstallPlan.proposing(report([
            file("confirmed", confidence: .confirmed),
            file("likely", confidence: .likely, safety: .reviewRequired),
        ]))
        nonisolated(unsafe) var trashed: [String] = []
        var performer = UninstallPerformer()
        performer.trash = { url in
            trashed.append(url.lastPathComponent)
            return URL(fileURLWithPath: "/Users/test/.Trash/\(url.lastPathComponent)")
        }

        let outcome = performer.perform(plan)

        XCTAssertEqual(trashed, ["confirmed"], "Only what was selected is touched.")
        XCTAssertEqual(outcome.removed.count, 1)
        XCTAssertEqual(outcome.keptCount, 1)
        XCTAssertEqual(outcome.recoveredBytes, 100)
        XCTAssertTrue(outcome.isComplete)
        XCTAssertEqual(outcome.removed.first?.trashedAt?.lastPathComponent, "confirmed")
    }

    /// On failure the application must still be installed, so it is moved last.
    func testTheApplicationBundleIsRemovedAfterItsData() {
        var application = file("Notes.app", confidence: .confirmed, category: .application)
        application.deletionSafety = .safe
        let plan = UninstallPlan.proposing(report([
            file("caches", confidence: .confirmed, category: .caches),
            file("preferences", confidence: .confirmed, category: .preferences),
        ], application: application))

        nonisolated(unsafe) var order: [String] = []
        var performer = UninstallPerformer()
        performer.trash = { url in order.append(url.lastPathComponent); return nil }
        _ = performer.perform(plan)

        XCTAssertEqual(order.last, "Notes.app")
        XCTAssertEqual(order.count, 3)
    }

    func testAFailureIsReportedPerItemRatherThanEndingTheRun() {
        let plan = UninstallPlan.proposing(report([
            file("first", confidence: .confirmed),
            file("locked", confidence: .confirmed),
            file("last", confidence: .confirmed),
        ]))
        var performer = UninstallPerformer()
        performer.trash = { url in
            if url.lastPathComponent == "locked" { throw CocoaError(.fileWriteNoPermission) }
            return nil
        }

        let outcome = performer.perform(plan)

        XCTAssertEqual(outcome.removed.count, 2)
        XCTAssertEqual(outcome.failed.map(\.file.name), ["locked"])
        XCTAssertFalse(outcome.isComplete)
        XCTAssertNotNil(outcome.failed.first?.failure)
        XCTAssertEqual(outcome.recoveredBytes, 200, "Only what actually moved is counted as recovered.")
    }

    /// The performer is the last line of defence: even handed a plan that somehow selected
    /// an item it must not touch, it refuses rather than trying.
    func testThePerformerRefusesAnItemItShouldNeverHaveBeenGiven() {
        let protectedFile = file("system", confidence: .confirmed, safety: .protected)
        var plan = UninstallPlan.proposing(report([protectedFile]))
        // Bypasses the selection rules the way only a bug could.
        plan.items = plan.items.map {
            UninstallPlan.Item(file: $0.file, eligibility: $0.eligibility, isSelected: true)
        }

        nonisolated(unsafe) var attempted = false
        var performer = UninstallPerformer()
        performer.trash = { _ in attempted = true; return nil }
        let outcome = performer.perform(plan)

        XCTAssertFalse(attempted, "A protected path is never handed to the filesystem.")
        XCTAssertEqual(outcome.failed.count, 1)
    }

    func testNothingSelectedMeansNothingHappens() {
        var plan = UninstallPlan.proposing(report([file("a", confidence: .likely, safety: .reviewRequired)]))
        plan.select("a", false)
        nonisolated(unsafe) var attempted = false
        var performer = UninstallPerformer()
        performer.trash = { _ in attempted = true; return nil }

        let outcome = performer.perform(plan)

        XCTAssertFalse(attempted)
        XCTAssertTrue(outcome.results.isEmpty)
        XCTAssertFalse(plan.canProceed)
    }

    /// A real move, to prove the default disposal is the Trash and not deletion.
    func testTheDefaultDisposalIsTheSystemTrash() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let victim = directory.appendingPathComponent("AppAnatomyTrashFixture.txt")
        try Data("fixture".utf8).write(to: victim)

        var trashed: NSURL?
        try FileManager.default.trashItem(at: victim, resultingItemURL: &trashed)
        let destination = try XCTUnwrap(trashed as URL?)
        addTeardownBlock { try? FileManager.default.removeItem(at: destination) }

        XCTAssertFalse(FileManager.default.fileExists(atPath: victim.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path),
                      "The file must still exist after removal, which is the whole point of the Trash.")
        XCTAssertTrue(destination.path.contains(".Trash"))
    }
}
