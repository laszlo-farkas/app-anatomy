import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The evidence, footprint and safety rules behind the Uninstall Anatomy view.
///
/// Everything is driven from fixture directories, so no test depends on which applications
/// happen to be installed on the machine running it.
final class UninstallAnatomyTests: XCTestCase {
    private func temporaryRoot() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func identity(_ bundle: URL, identifier: String? = "com.example.Notes",
                          names: [String] = ["Notes"],
                          groups: [String] = [],
                          team: String? = nil,
                          components: [ApplicationIdentity.Component] = [],
                          others: [ApplicationIdentity.InstalledApplicationIdentity] = [])
        -> ApplicationIdentity {
        ApplicationIdentity(bundleURL: bundle, bundleIdentifier: identifier, names: names,
                            applicationGroups: groups, teamIdentifier: team,
                            components: components, otherApplications: others)
    }

    /// A minimal bundle: a real Info.plist is what the component reader is meant to read.
    @discardableResult
    private func writeBundle(at url: URL, info: [String: Any]) throws -> URL {
        try FileManager.default.createDirectory(at: url.appending(path: "Contents"),
                                                withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: url.appending(path: "Contents/Info.plist"))
        return url
    }

    // MARK: Evidence

    /// The label and the reasoning behind it cannot drift apart, because one is derived
    /// from the other.
    func testConfidenceIsDerivedFromTheEvidenceAndNothingIsReportedWithout() throws {
        let root = temporaryRoot()
        let support = root.appending(path: "Application Support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        for name in ["com.example.Notes.plist", "Notes Archive"] {
            try Data().write(to: support.appending(path: name))
        }

        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: support, category: .applicationSupport)]
        let files = try scanner.scan(identity(URL(fileURLWithPath: "/Applications/Notes.app"))).files

        XCTAssertEqual(files.count, 2)
        for file in files {
            XCTAssertFalse(file.evidence.isEmpty, "A finding with no evidence must never be reported.")
            XCTAssertEqual(file.confidence, RelatedFile.Confidence(evidence: file.evidence))
            XCTAssertFalse(file.reason.isEmpty)
            XCTAssertTrue(file.evidence.contains { $0.kind == .location },
                          "Where a file sits is part of the case for it.")
        }

        let weak = try XCTUnwrap(files.first { $0.name == "Notes Archive" })
        XCTAssertEqual(weak.confidence, .possible)
        XCTAssertTrue(weak.evidence.contains { $0.kind == UninstallEvidenceKind.noBundleIdentifierMatch && !$0.isAffirmative },
                      "What could not be established belongs in the evidence too.")

        let strong = try XCTUnwrap(files.first { $0.name == "com.example.Notes.plist" })
        XCTAssertEqual(strong.confidence, .confirmed)
        XCTAssertFalse(strong.evidence.contains { !$0.isAffirmative },
                       "A decisive match has nothing to qualify.")
    }

    /// An identifier the app ships is its own declaration, not a guess about a namespace.
    func testAnIdentifierTheApplicationShipsIsDecisive() throws {
        let root = temporaryRoot()
        let caches = root.appending(path: "Caches")
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        try Data().write(to: caches.appending(path: "com.vendor.updater"))

        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: caches, category: .caches)]
        let request = identity(URL(fileURLWithPath: "/Applications/Notes.app"),
                               components: [.init(identifier: "com.vendor.updater", kind: .privilegedHelper)])
        let file = try XCTUnwrap(try scanner.scan(request).files.first)

        XCTAssertEqual(file.confidence, .confirmed)
        XCTAssertEqual(file.componentIdentifier, "com.vendor.updater")
        XCTAssertTrue(file.evidence.contains { $0.kind == UninstallEvidenceKind.componentIdentifier && $0.origin == .bundleContents })
    }

    /// A folder matched by name alone is a guess; one holding a file named for the app's
    /// identifier is not. Only the names of its children are read, never their contents.
    func testAFolderWhoseContentsNameTheIdentifierIsMoreThanAResemblance() throws {
        let root = temporaryRoot()
        let support = root.appending(path: "Application Support")
        try FileManager.default.createDirectory(at: support.appending(path: "Notes Archive"),
                                                withIntermediateDirectories: true)
        try Data().write(to: support.appending(path: "Notes Archive/com.example.Notes.db"))

        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: support, category: .applicationSupport)]
        let file = try XCTUnwrap(try scanner.scan(identity(URL(fileURLWithPath: "/Applications/Notes.app"))).files.first)

        XCTAssertEqual(file.confidence, .likely)
        XCTAssertTrue(file.evidence.contains { $0.kind == .containedReference && $0.origin == .directoryContents })
        XCTAssertTrue(file.evidence.contains { $0.kind == UninstallEvidenceKind.nameResemblance },
                      "The weaker observation is kept, not replaced.")
    }

    // MARK: Background components

    /// The component that survives dragging the app to the Trash: a daemon plist can be
    /// removed and leave its helper installed, so both are reported.
    func testALaunchDaemonRevealsTheHelperItRuns() throws {
        let root = temporaryRoot()
        let daemons = root.appending(path: "LaunchDaemons")
        let tools = root.appending(path: "PrivilegedHelperTools")
        try FileManager.default.createDirectory(at: daemons, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let helper = tools.appending(path: "com.example.Notes.helper")
        try Data(repeating: 0, count: 128).write(to: helper)

        func write(_ name: String, _ job: [String: Any]) throws {
            try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
                .write(to: daemons.appending(path: name))
        }
        try write("com.example.Notes.helper.plist", [
            "Label": "com.example.Notes.helper",
            "ProgramArguments": [helper.path],
        ])
        // A job of the app's that runs a system tool says nothing about /usr/bin/true.
        try write("com.example.Notes.cleanup.plist", [
            "Label": "com.example.Notes.cleanup",
            "Program": "/usr/bin/true",
        ])

        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: daemons, category: .launchDaemon, parsesLaunchdJobs: true)]
        let files = try scanner.scan(identity(URL(fileURLWithPath: "/Applications/Notes.app"))).files
        let byName = Dictionary(uniqueKeysWithValues: files.map { ($0.name, $0) })

        let tool = try XCTUnwrap(byName["com.example.Notes.helper"])
        XCTAssertEqual(tool.category, .helperTool)
        XCTAssertEqual(tool.componentIdentifier, "com.example.Notes.helper")
        XCTAssertEqual(tool.bytes, 128)
        XCTAssertTrue(tool.evidence.contains { $0.kind == .launchdReference })
        XCTAssertTrue(tool.category.isBackgroundComponent)
        XCTAssertNil(byName["true"], "A system executable is never claimed as an app's component.")
        XCTAssertNotNil(byName["com.example.Notes.cleanup.plist"], "The job itself is still reported.")
    }

    /// An updater is labelled only once it is already established as the app's own.
    func testAnUpdaterIsRecognisedAmongTheComponentsItAlreadyOwns() throws {
        let root = temporaryRoot()
        let agents = root.appending(path: "LaunchAgents")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let updater = root.appending(path: "Autoupdate")
        try Data(repeating: 0, count: 16).write(to: updater)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "com.example.Notes.SparkleUpdater",
            "Program": updater.path,
        ], format: .xml, options: 0).write(to: agents.appending(path: "com.example.Notes.SparkleUpdater.plist"))

        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: agents, category: .launchAgent, parsesLaunchdJobs: true)]
        let files = try scanner.scan(identity(URL(fileURLWithPath: "/Applications/Notes.app"))).files

        XCTAssertEqual(files.first { $0.name == "Autoupdate" }?.category, .updater)
    }

    /// A job's own configuration naming the app, or the team that signed it, is evidence
    /// read from the plist rather than from its filename.
    func testAPrivilegedJobNamingItsClientAndTeamIsEvidence() throws {
        let root = temporaryRoot()
        let daemons = root.appending(path: "LaunchDaemons")
        try FileManager.default.createDirectory(at: daemons, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "com.example.Notes.privileged",
            "SMAuthorizedClients": [
                "identifier \"com.example.Notes\" and certificate leaf[subject.OU] = ABCDE12345",
            ],
        ], format: .xml, options: 0).write(to: daemons.appending(path: "com.example.Notes.privileged.plist"))

        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: daemons, category: .launchDaemon, parsesLaunchdJobs: true)]
        let request = identity(URL(fileURLWithPath: "/Applications/Notes.app"), team: "ABCDE12345")
        let file = try XCTUnwrap(try scanner.scan(request).files.first)

        XCTAssertTrue(file.evidence.contains { $0.kind == UninstallEvidenceKind.teamIdentifierMatch && $0.origin == .propertyList })
        XCTAssertEqual(file.confidence, .likely)
    }

    // MARK: Bundle identity

    func testComponentIdentifiersAreReadFromTheBundleItself() throws {
        let root = temporaryRoot()
        let app = root.appending(path: "Notes.app")
        try writeBundle(at: app, info: [
            "CFBundleIdentifier": "com.example.Notes",
            "SMPrivilegedExecutables": ["com.example.Notes.privileged": "identifier \"x\""],
        ])
        try writeBundle(at: app.appending(path: "Contents/XPCServices/Sync.xpc"),
                        info: ["CFBundleIdentifier": "com.example.Notes.Sync"])
        try FileManager.default.createDirectory(
            at: app.appending(path: "Contents/Library/LaunchAgents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["Label": "com.example.Notes.agent"],
                                           format: .xml, options: 0)
            .write(to: app.appending(path: "Contents/Library/LaunchAgents/agent.plist"))

        let components = ApplicationIdentity.components(inBundleAt: app)
        let byIdentifier = Dictionary(uniqueKeysWithValues: components.map { ($0.identifier, $0.kind) })

        XCTAssertEqual(byIdentifier["com.example.Notes.Sync"], .xpcService)
        XCTAssertEqual(byIdentifier["com.example.Notes.privileged"], .privilegedHelper)
        XCTAssertEqual(byIdentifier["com.example.Notes.agent"], .launchdJob)
        XCTAssertFalse(components.contains { $0.identifier == "com.example.Notes" },
                       "The app's own identifier is not one of its components.")
    }

    // MARK: Deletion safety

    func testAGroupContainerIsSharedStorageAndIsKept() {
        let analyzer = DeletionSafetyAnalyzer(identity: identity(URL(fileURLWithPath: "/Applications/Notes.app")))
        var file = RelatedFile(
            id: "g", url: FileManager.default.homeDirectoryForCurrentUser
                .appending(path: "Library/Group Containers/group.example.shared"),
            name: "group.example.shared", category: .groupContainers,
            evidence: [.init(kind: .applicationGroup, description: "declared",
                             weight: .decisive, origin: .signature)],
            isDirectory: true, bytes: nil, modificationDate: nil)
        analyzer.annotate(&file)

        XCTAssertTrue(file.isShared)
        XCTAssertEqual(file.deletionSafety, .shared)
        XCTAssertEqual(file.confidence, .confirmed, "Shared is not the same as unproven.")
    }

    func testAnotherInstalledApplicationOfTheSameVendorMakesANameMatchShared() {
        let analyzer = DeletionSafetyAnalyzer(identity: identity(
            URL(fileURLWithPath: "/Applications/Notes.app"),
            others: [.init(identifier: "com.example.Sketchbook", name: "Sketchbook"),
                     .init(identifier: "com.acme.Drawing", name: "Acme Drawing")]))
        let home = FileManager.default.homeDirectoryForCurrentUser

        var vendorFolder = RelatedFile(
            id: "v", url: home.appending(path: "Library/Application Support/Acme"),
            name: "Acme", category: .applicationSupport,
            evidence: [.init(kind: .applicationName, description: "name", weight: .strong, origin: .fileName)],
            isDirectory: true, bytes: 10, modificationDate: nil)
        analyzer.annotate(&vendorFolder)
        XCTAssertTrue(vendorFolder.isShared)
        XCTAssertEqual(vendorFolder.deletionSafety, .shared)

        var ours = RelatedFile(
            id: "o", url: home.appending(path: "Library/Preferences/com.example.Notes.plist"),
            name: "com.example.Notes.plist", category: .preferences,
            evidence: [.init(kind: .bundleIdentifier, description: "identifier",
                             weight: .decisive, origin: .fileName)],
            isDirectory: false, bytes: 10, modificationDate: nil)
        analyzer.annotate(&ours)
        XCTAssertFalse(ours.isShared, "A decisive match on our own identifier is exclusive.")
        XCTAssertEqual(ours.deletionSafety, .safe)
    }

    func testSystemPathsAreNeverReportedAsSafeToRemove() {
        let analyzer = DeletionSafetyAnalyzer(identity: identity(
            URL(fileURLWithPath: "/System/Applications/Calculator.app"), identifier: "com.apple.calculator"))
        var system = RelatedFile(
            id: "s", url: URL(fileURLWithPath: "/System/Applications/Calculator.app"),
            name: "Calculator.app", category: .application,
            evidence: [.init(kind: .applicationBundle, description: "bundle",
                             weight: .decisive, origin: .bundleContents)],
            isDirectory: true, bytes: 10, modificationDate: nil)
        analyzer.annotate(&system)
        XCTAssertEqual(system.deletionSafety, .protected)

        var daemon = RelatedFile(
            id: "d", url: URL(fileURLWithPath: "/Library/LaunchDaemons/com.example.Notes.plist"),
            name: "com.example.Notes.plist", category: .launchDaemon,
            evidence: [.init(kind: .bundleIdentifier, description: "identifier",
                             weight: .decisive, origin: .propertyList)],
            isDirectory: false, bytes: 10, modificationDate: nil)
        analyzer.annotate(&daemon)
        XCTAssertTrue(daemon.requiresPrivileges)
        XCTAssertEqual(daemon.deletionSafety, .reviewRequired,
                       "Confirmed ownership does not make a system location an easy removal.")
    }

    // MARK: Footprint

    func testTheFootprintAddsTheBundleToItsDataAndStaysALowerBound() {
        func file(_ category: RelatedFile.Category, _ bytes: Int64?) -> RelatedFile {
            RelatedFile(id: UUID().uuidString, url: URL(fileURLWithPath: "/tmp/\(UUID().uuidString)"),
                        name: "x", category: category,
                        evidence: [.init(kind: .bundleIdentifier, description: "d",
                                         weight: .decisive, origin: .fileName)],
                        isDirectory: true, bytes: bytes, modificationDate: nil)
        }
        let footprint = Footprint.measuring(
            application: file(.application, 184),
            related: [file(.caches, 512), file(.applicationSupport, 300), file(.containers, nil)])

        XCTAssertEqual(footprint.applicationBytes, 184)
        XCTAssertEqual(footprint.relatedBytes, 812)
        XCTAssertEqual(footprint.totalBytes, 996)
        XCTAssertTrue(footprint.isLowerBound, "A container is never opened, so the total is a floor.")
        XCTAssertEqual(footprint.slices.map(\.category), [.caches, .applicationSupport, .application, .containers])
        XCTAssertEqual(footprint.slices.first.map { footprint.fraction(of: $0) }, 512.0 / 996.0)
        XCTAssertEqual(footprint.slices.last?.isLowerBound, true)
    }

    func testAFootprintWithoutMeasurementsIsUnknownRatherThanZero() {
        let footprint = Footprint.measuring(application: nil, related: [])
        XCTAssertNil(footprint.totalBytes)
        XCTAssertNil(footprint.relatedBytes)
        XCTAssertTrue(footprint.slices.isEmpty)
    }

    // MARK: End to end

    func testTheAnalyzerReportsTheBundleItsDataAndItsFootprint() throws {
        let root = temporaryRoot()
        let app = try writeBundle(at: root.appending(path: "Notes.app"),
                                  info: ["CFBundleIdentifier": "com.example.Notes"])
        let preferences = root.appending(path: "Preferences")
        try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: true)
        try Data(repeating: 0, count: 2048).write(to: preferences.appending(path: "com.example.Notes.plist"))

        var analyzer = UninstallAnalyzer()
        analyzer.scanner.locations = [.init(url: preferences, category: .preferences)]
        let report = try analyzer.analyze(.init(identity: identity(app), applicationBytes: 4096,
                                                readsRunningState: false))

        XCTAssertEqual(report.application?.category, .application)
        XCTAssertEqual(report.application?.confidence, .confirmed)
        XCTAssertEqual(report.footprint.applicationBytes, 4096)
        XCTAssertEqual(report.footprint.relatedBytes, 2048)
        XCTAssertEqual(report.footprint.totalBytes, 6144)
        XCTAssertEqual(report.count(in: .preferences), 1)
        XCTAssertEqual(report.count(of: .confirmed), 2)
        XCTAssertEqual(report.related.files.first?.deletionSafety, .reviewRequired,
                       "A fixture outside the home folder is reviewed, not waved through.")
        XCTAssertFalse(report.running.isKnown)
        XCTAssertNil(report.running.summary, "Not reading the process table is not the same as nothing running.")
    }

    /// A missing bundle is not an error: orphaned data is a later feature, and until then
    /// the analysis simply has no application to report.
    func testAnAbsentBundleLeavesTheApplicationUnreported() throws {
        let root = temporaryRoot()
        var analyzer = UninstallAnalyzer()
        analyzer.scanner.locations = []
        let report = try analyzer.analyze(.init(identity: identity(root.appending(path: "Gone.app")),
                                                applicationBytes: nil, readsRunningState: false))
        XCTAssertNil(report.application)
        XCTAssertTrue(report.files.isEmpty)
        XCTAssertNil(report.footprint.totalBytes)
    }

    func testTheAnalysisIsCancellable() async throws {
        let request = UninstallAnalyzer.Request(
            identity: identity(URL(fileURLWithPath: "/Applications/Notes.app")))
        let task = Task { try UninstallAnalyzer().analyze(request) }
        task.cancel()
        do {
            _ = try await task.value
        } catch is CancellationError {
            return
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
