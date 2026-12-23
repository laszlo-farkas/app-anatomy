import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// Matching rules are tested directly, without depending on the developer's own library.
final class RelatedFileScannerTests: XCTestCase {
    private static let decisiveEvidence = Evidence(
        kind: .bundleIdentifier, description: "test", weight: .decisive, origin: .fileName)

    private func request(identifier: String? = "com.example.Notes",
                         names: [String] = ["Notes"],
                         groups: [String] = [],
                         bundle: URL = URL(fileURLWithPath: "/Applications/Notes.app")) -> RelatedFileScanner.Request {
        RelatedFileScanner.Request(bundleURL: bundle, bundleIdentifier: identifier,
                                   names: names, applicationGroups: groups)
    }

    /// `match` is exercised through a real directory so the rules and the walk stay in step.
    private func confidences(for entries: [String], request: RelatedFileScanner.Request) throws -> [String: RelatedFile] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let support = root.appendingPathComponent("Library/Application Support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for entry in entries {
            try Data().write(to: support.appendingPathComponent(entry))
        }
        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: support, category: .applicationSupport)]
        return Dictionary(uniqueKeysWithValues: try scanner.scan(request).files.map { ($0.name, $0) })
    }

    func testBundleIdentifierOwnershipOutranksNameResemblance() throws {
        let matches = try confidences(for: [
            "com.example.Notes",
            "com.example.Notes.plist",
            "com.example.Notes.Helper.plist",
            "Notes",
            "Notes Archive",
            "com.example.NotesPro",
            "Unrelated",
        ], request: request())

        XCTAssertEqual(matches["com.example.Notes"]?.confidence, .confirmed)
        XCTAssertEqual(matches["com.example.Notes.plist"]?.confidence, .confirmed)
        XCTAssertEqual(matches["com.example.Notes.Helper.plist"]?.confidence, .likely)
        XCTAssertEqual(matches["Notes"]?.confidence, .likely)
        XCTAssertEqual(matches["Notes Archive"]?.confidence, .possible)
        XCTAssertNil(matches["Unrelated"], "An unrelated name must not be reported at all.")
        XCTAssertEqual(matches["com.example.Notes"]?.reason.isEmpty, false, "Every match must explain itself.")
    }

    /// A different vendor's identifier must never be claimed, however similar it reads.
    func testForeignBundleIdentifierIsNotClaimed() throws {
        let matches = try confidences(for: ["com.other.Notes.plist", "com.example.NotesExtra"],
                                      request: request())
        XCTAssertNotEqual(matches["com.other.Notes.plist"]?.confidence, .confirmed)
        XCTAssertNotEqual(matches["com.example.NotesExtra"]?.confidence, .confirmed)
    }

    /// A substring buried in an unrelated name is not a resemblance worth reporting.
    func testResemblanceMustBeAnchoredAtTheStart() throws {
        let matches = try confidences(for: ["Notes Cache", "my-notes-backup", "SuperNotes"],
                                      request: request())
        XCTAssertEqual(matches["Notes Cache"]?.confidence, .possible)
        XCTAssertNil(matches["my-notes-backup"])
        XCTAssertNil(matches["SuperNotes"])
    }

    /// `com.example.Notes.Widget` is a sibling identifier, not the app's own with an extension.
    func testTrailingNameComponentIsNotMistakenForAFileExtension() throws {
        let matches = try confidences(for: [
            "com.example.Notes.Widget",
            "com.example.Notes.Widget.plist",
            "com.example.Notes.savedState",
        ], request: request())

        XCTAssertEqual(matches["com.example.Notes.Widget"]?.confidence, .likely)
        XCTAssertEqual(matches["com.example.Notes.Widget"]?.reason.contains("namespace"), true,
                       "A namespace match must not claim to be the identifier itself.")
        XCTAssertEqual(matches["com.example.Notes.Widget.plist"]?.confidence, .likely)
        // A real data extension is still stripped before comparing.
        XCTAssertEqual(matches["com.example.Notes.savedState"]?.confidence, .confirmed)
    }

    func testTotalSizeIsUnknownRatherThanZeroWhenNoSizeIsKnown() {
        let file = RelatedFile(
            id: "a", url: URL(fileURLWithPath: "/tmp/a"), name: "a", category: .caches,
            evidence: [Self.decisiveEvidence], isDirectory: true, bytes: nil, modificationDate: nil
        )
        let unknown = RelatedFileReport(files: [file], issues: [], scannedAt: Date())
        XCTAssertNil(unknown.knownBytes)
        XCTAssertTrue(unknown.hasUnknownSizes)

        let sized = RelatedFile(
            id: "b", url: URL(fileURLWithPath: "/tmp/b"), name: "b", category: .caches,
            evidence: [Self.decisiveEvidence], isDirectory: false, bytes: 42, modificationDate: nil
        )
        let partial = RelatedFileReport(files: [file, sized], issues: [], scannedAt: Date())
        XCTAssertEqual(partial.knownBytes, 42)
        XCTAssertTrue(partial.hasUnknownSizes, "A total over unknown sizes is only a lower bound.")
    }

    func testPerHostPreferencesAreConfirmed() throws {
        let uuid = UUID().uuidString
        let matches = try confidences(for: ["com.example.Notes.\(uuid).plist"], request: request())
        XCTAssertEqual(matches["com.example.Notes.\(uuid).plist"]?.confidence, .confirmed)
    }

    func testDeclaredApplicationGroupIsConfirmed() throws {
        let matches = try confidences(for: ["group.example.shared", "group.other.shared"],
                                      request: request(groups: ["group.example.shared"]))
        XCTAssertEqual(matches["group.example.shared"]?.confidence, .confirmed)
        XCTAssertNil(matches["group.other.shared"])
    }

    /// Without an identifier the scanner has only names, and must not overstate them.
    func testMissingBundleIdentifierNeverProducesConfirmedEvidence() throws {
        let matches = try confidences(for: ["Notes", "Notes Cache"], request: request(identifier: nil))
        XCTAssertEqual(matches["Notes"]?.confidence, .likely)
        XCTAssertEqual(matches["Notes Cache"]?.confidence, .possible)
        XCTAssertFalse(matches.values.contains { $0.confidence == .confirmed })
    }

    func testVendorFolderIsSearchedOneLevelDeep() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let support = root.appendingPathComponent("Application Support", isDirectory: true)
        try FileManager.default.createDirectory(at: support.appendingPathComponent("Example/Notes"),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support.appendingPathComponent("Example/Other/Notes"),
                                                withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: support, category: .applicationSupport, searchesNested: true)]
        let files = try scanner.scan(request()).files

        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files.first?.url.lastPathComponent, "Notes")
        XCTAssertTrue(files.first?.evidence.contains { $0.kind == .vendorFolder && $0.description.contains("Example") } == true,
                      "A nested match must say where it was found.")
    }

    /// A static declaration of an existing bundled program is useful
    /// association evidence, not proof of the job's ownership or execution.
    func testLaunchdJobPointingIntoTheBundleIsRelatedButNotConfirmed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let agents = root.appendingPathComponent("LaunchAgents", isDirectory: true)
        let bundle = root.appendingPathComponent("Notes.app", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        func write(_ name: String, _ job: [String: Any]) throws {
            try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
                .write(to: agents.appendingPathComponent(name))
        }
        let updater = bundle.appendingPathComponent("Contents/MacOS/Updater")
        try FileManager.default.createDirectory(at: updater.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0]).write(to: updater)
        try write("zz.unrelated.plist", [
            "Label": "zz.unrelated",
            "ProgramArguments": [updater.path],
        ])
        try write("zz.missing.plist", ["Label":"zz.missing",
            "Program":bundle.appendingPathComponent("Contents/MacOS/Missing").path])
        try write("com.example.Notes.Agent.plist", ["Label": "com.example.Notes.Agent"])
        try write("com.elsewhere.job.plist", ["Label": "com.elsewhere.job", "Program": "/usr/bin/true"])

        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: agents, category: .launchAgent, parsesLaunchdJobs: true)]
        let files = try scanner.scan(request(bundle: bundle)).files
        let byName = Dictionary(uniqueKeysWithValues: files.map { ($0.name, $0) })

        XCTAssertEqual(byName["zz.unrelated.plist"]?.confidence, .likely,
                       "A job declaring an existing bundled executable is related, not proven owned.")
        XCTAssertNil(byName["zz.missing.plist"], "A nonexistent program cannot establish association.")
        XCTAssertEqual(byName["zz.unrelated.plist"]?.reason.contains("Updater"), true)
        XCTAssertEqual(byName["com.example.Notes.Agent.plist"]?.confidence, .likely)
        XCTAssertNil(byName["com.elsewhere.job.plist"])
        XCTAssertTrue(files.allSatisfy(\.category.isBackgroundComponent))
    }

    /// A container is listed but never opened, so the system cannot record this app as
    /// having reached for the private data a sandbox store may hold.
    func testSandboxContainersAreListedButNeverOpened() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let containers = root.appendingPathComponent("Containers", isDirectory: true)
        let support = root.appendingPathComponent("Application Support", isDirectory: true)
        // Each location gets one matching directory holding a file of known size.
        for (parent, name) in [(containers, "com.example.Notes"), (support, "com.example.Notes")] {
            let directory = parent.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(repeating: 0, count: 2048).write(to: directory.appendingPathComponent("payload.bin"))
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: containers, category: .containers),
                             .init(url: support, category: .applicationSupport)]
        let files = try scanner.scan(request()).files
        let container = try XCTUnwrap(files.first { $0.category == .containers })
        let ordinary = try XCTUnwrap(files.first { $0.category == .applicationSupport })

        XCTAssertNil(container.bytes, "A container's size is not worth reading inside it for.")
        XCTAssertEqual(ordinary.bytes, 2048, "Ordinary folders are still measured.")
        XCTAssertTrue(container.isDirectory, "It is still reported, with its path and reason.")
        XCTAssertFalse(container.reason.isEmpty)
    }

    /// A refused location is reported as a closable gap, not lumped in with other issues.
    func testRefusedLocationsAreTrackedSeparatelyFromOtherIssues() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let readable = root.appendingPathComponent("Readable", isDirectory: true)
        let refused = root.appendingPathComponent("Refused", isDirectory: true)
        try FileManager.default.createDirectory(at: readable, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: refused, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: refused.path)
            try? FileManager.default.removeItem(at: root)
        }
        try Data().write(to: readable.appendingPathComponent("com.example.Notes.plist"))
        // Removing every permission makes the system refuse it the way a protected path is.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: refused.path)

        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: readable, category: .preferences),
                             .init(url: refused, category: .applicationSupport)]
        let report = try scanner.scan(request())

        XCTAssertTrue(report.isIncompleteWithoutPermission)
        XCTAssertEqual(report.deniedLocations.map(\.lastPathComponent), ["Refused"])
        XCTAssertTrue(report.issues.isEmpty, "A refusal is not an ordinary issue.")
        // What could be read is still reported.
        XCTAssertEqual(report.files.map(\.name), ["com.example.Notes.plist"])
    }

    /// With everything readable there is no gap to report, so the notice never appears.
    func testACompleteScanReportsNoPermissionGap() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let readable = root.appendingPathComponent("Readable", isDirectory: true)
        try FileManager.default.createDirectory(at: readable, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: readable.appendingPathComponent("com.example.Notes.plist"))

        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: readable, category: .preferences)]
        let report = try scanner.scan(request())

        XCTAssertFalse(report.isIncompleteWithoutPermission)
        XCTAssertTrue(report.deniedLocations.isEmpty)
        XCTAssertEqual(report.files.count, 1)
    }

    /// A folder belonging to another vendor is never opened, so its being unreadable is
    /// not reported as something missing from this application's result.
    func testAnotherVendorsFolderIsNeitherOpenedNorReportedAsAGap() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let support = root.appendingPathComponent("Application Support", isDirectory: true)
        let other = support.appendingPathComponent("SomeOtherVendor", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: other.path)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: other.path)

        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: support, category: .applicationSupport, searchesNested: true)]
        let report = try scanner.scan(request())

        XCTAssertFalse(report.isIncompleteWithoutPermission,
                       "Another vendor's folder is not this application's missing data.")
        XCTAssertTrue(report.files.isEmpty)
    }

    func testScanIsCancellable() async throws {
        let pending = request()
        let task = Task { try RelatedFileScanner().scan(pending) }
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
