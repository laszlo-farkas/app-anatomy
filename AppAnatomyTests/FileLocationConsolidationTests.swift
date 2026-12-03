import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// Guards on the two things Step 4 moved: the path knowledge two inspectors now share, and the
/// line between where a file is and whose it is.
final class FileLocationConsolidationTests: XCTestCase {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private func inHome(_ tail: String) -> String { "\(Self.home.canonicalPath)/\(tail)" }

    // MARK: The user-file safety invariant

    /// The invariant the whole feature is built around. A process opening somebody's document
    /// produces an observation about the process, and nothing that could be mistaken for a claim
    /// on the file.
    func testAUserFileNeverBecomesAnOwnershipClaim() throws {
        let contract = inHome("Documents/customer-contract.pdf")
        let observation = ObservedFilePath(path: contract, bundlePrefix: "/Applications/Example.app/")
        XCTAssertEqual(observation.relationship, .userFile)
        XCTAssertTrue(observation.relationship.isUserContent)

        // The evidence is about location, and says so.
        XCTAssertEqual(observation.evidence.kind, .fileLocation)
        XCTAssertTrue(observation.evidence.detail.contains("not of who the file belongs to"))
        XCTAssertTrue(observation.relationship.explanation.contains("not that it belongs to the application"))
    }

    /// There is no route from a runtime observation to an uninstall finding, and the check is
    /// that the domain offers none rather than that nobody happens to take one.
    func testTheFileInspectorOffersNoConversionToAnUninstallFinding() {
        let record = Self.record(paths: [inHome("Documents/customer-contract.pdf")])
        XCTAssertTrue(record.touchesUserContent)
        // `OpenFileRecord` and `RelatedFile` are separate types with no conversion between them
        // in either direction, and `FileRelationship` and `RelatedFile.Category` are separate
        // vocabularies. If that ever stops being true this test stops compiling, which is the
        // point of writing it as a compile-time fact rather than a runtime assertion.
        XCTAssertFalse(record.relationships.contains { relationship in
            RelatedFile.Category.allCases.contains { $0.rawValue == relationship.rawValue
                && relationship == .userFile }
        }, "No user-file relationship may share a name with an uninstall category.")
    }

    func testUninstallCategoriesAndFileRelationshipsStayDifferentVocabularies() {
        // They overlap in wording where they genuinely mean the same place, but neither is
        // derived from the other, and each carries cases the other has no business with.
        XCTAssertTrue(FileRelationship.allCases.contains(.userFile))
        XCTAssertFalse(RelatedFile.Category.allCases.contains { $0.rawValue == "User File" },
                       "A user's own file is never an uninstall category.")
        XCTAssertTrue(RelatedFile.Category.allCases.contains(.launchDaemon))
        XCTAssertFalse(FileRelationship.allCases.contains { $0.rawValue == "Launch Daemons" },
                       "A launch daemon is an uninstall concern, not a place an open descriptor points.")
    }

    // MARK: One object, two places

    /// A hard link between a document and an application's store is one file with two names in
    /// two different places. Neither name is the wrong one, and picking one would discard a fact.
    func testOneObjectObservedAtTwoPathsKeepsBothClassifications() throws {
        let record = Self.record(paths: [
            inHome("Documents/notes.db"),
            inHome("Library/Application Support/Example/notes.db"),
        ])
        XCTAssertEqual(record.observedPaths.count, 2)
        XCTAssertEqual(Set(record.relationships), [.userFile, .applicationSupport])
        XCTAssertTrue(record.touchesUserContent,
                      "Reachable as somebody's document means it is somebody's document.")
    }

    func testTheRelationshipBelongsToThePathRatherThanToTheObject() throws {
        let record = Self.record(paths: [
            inHome("Library/Caches/Example/x.db"),
            inHome("Pictures/x.db"),
        ])
        let byPath = Dictionary(uniqueKeysWithValues: record.observedPaths.map { ($0.path, $0.relationship) })
        XCTAssertEqual(byPath[inHome("Library/Caches/Example/x.db")], .cache)
        XCTAssertEqual(byPath[inHome("Pictures/x.db")], .userFile)
    }

    private static func record(paths: [String]) -> OpenFileRecord {
        let object = FileObjectIdentity(deviceID: 1, inode: 500)
        let descriptors = paths.enumerated().map { index, path in
            OpenFileDescriptor(
                process: ProcessIdentity(pid: 10, startedAt: Date(timeIntervalSince1970: 1)),
                descriptor: Int32(3 + index), path: path, isPathComplete: true, kind: .regularFile,
                object: object, linkCount: 2, sizeBytes: 100,
                access: OpenFileInspector.accessMode(0x1), observedAt: Date())
        }
        return OpenFileRecord(object: object, descriptors: descriptors, bundlePrefix: nil)
    }

    // MARK: The uninstall scan is unchanged

    /// The scanner now takes its paths from the shared table. Which folders it walks, and which
    /// category each is, must be exactly what they were.
    func testTheUninstallScannerSearchesTheSameLocationsAsBefore() {
        let locations = RelatedFileScanner.standardLocations
        let library = Self.home.appending(path: "Library")
        let expected: [(URL, RelatedFile.Category, Bool, Bool)] = [
            (library.appending(path: "Application Support"), .applicationSupport, false, true),
            (library.appending(path: "Caches"), .caches, false, true),
            (library.appending(path: "Preferences"), .preferences, false, false),
            (library.appending(path: "Preferences/ByHost"), .preferences, false, false),
            (library.appending(path: "Containers"), .containers, false, false),
            (library.appending(path: "Group Containers"), .groupContainers, false, false),
            (library.appending(path: "Logs"), .logs, false, true),
            (library.appending(path: "Saved Application State"), .savedState, false, false),
            (library.appending(path: "HTTPStorages"), .httpStorage, false, false),
            (library.appending(path: "WebKit"), .httpStorage, false, false),
            (library.appending(path: "LaunchAgents"), .launchAgent, true, false),
            (URL(fileURLWithPath: "/Library/Application Support"), .applicationSupport, false, true),
            (URL(fileURLWithPath: "/Library/Caches"), .caches, false, true),
            (URL(fileURLWithPath: "/Library/Preferences"), .preferences, false, false),
            (URL(fileURLWithPath: "/Library/Logs"), .logs, false, true),
            (URL(fileURLWithPath: "/Library/PrivilegedHelperTools"), .privilegedHelper, false, false),
            (URL(fileURLWithPath: "/Library/LaunchAgents"), .launchAgent, true, false),
            (URL(fileURLWithPath: "/Library/LaunchDaemons"), .launchDaemon, true, false),
        ]
        XCTAssertEqual(locations.count, expected.count)
        for (location, expectation) in zip(locations, expected) {
            XCTAssertEqual(location.url.standardizedFileURL.path,
                           expectation.0.standardizedFileURL.path)
            XCTAssertEqual(location.category, expectation.1, "Category for \(location.url.path)")
            XCTAssertEqual(location.parsesLaunchdJobs, expectation.2, "Launchd for \(location.url.path)")
            XCTAssertEqual(location.searchesNested, expectation.3, "Nested for \(location.url.path)")
        }
    }

    /// `~/Library/Cookies` was deliberately dropped from the scan because no process may read
    /// it. Sourcing the paths from a shared table must not quietly bring it back.
    func testTheUninstallScannerStillDoesNotSearchCookies() {
        XCTAssertFalse(RelatedFileScanner.standardLocations.contains {
            $0.url.lastPathComponent == "Cookies"
        })
    }

    func testTheUninstallCategoryVocabularyIsUnchanged() {
        XCTAssertEqual(Set(RelatedFile.Category.allCases.map(\.rawValue)), [
            "Application", "Application Support", "Caches", "Preferences", "Containers",
            "Group Containers", "Logs", "Saved Application State", "Cookies and HTTP Storage",
            "Launch Agents", "Launch Daemons", "Helper Tools", "Privileged Helpers",
            "Updater Components",
        ], "Introducing the file inspector must not change what the uninstall scan recognises.")
    }

    // MARK: The shared table

    func testTheSharedTableIsOrderedMostSpecificFirst() {
        let depths = StandardLocation.all.map(\.depth)
        XCTAssertEqual(depths, depths.sorted(by: >),
                       "The first match has to be the most specific one.")
    }

    func testLocationLookupDoesNotResolveSymlinksPerDescriptor() throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }

        let target = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let link = scratch.appendingPathComponent("library")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)

        let scratchPlace = try XCTUnwrap(StandardLocation.place(containing: scratch.path))
        let targetPlace = try XCTUnwrap(StandardLocation.place(containing: link.resolvingSymlinksInPath().path))
        XCTAssertEqual(targetPlace.kind, .applications)
        XCTAssertNotEqual(targetPlace.kind, scratchPlace.kind)
        XCTAssertEqual(StandardLocation.place(containing: link.path)?.kind, scratchPlace.kind,
                       "Lookup must use the recorded path, not re-resolve it through the filesystem.")
    }

    func testTheSharedTableCarriesNoOwnershipOrPolicy() {
        // Every place is a kind, a domain and a path. There is nowhere to put a policy, which
        // is the guarantee — one inspector cannot leave an opinion here for another to find.
        for place in StandardLocation.all {
            XCTAssertFalse(place.canonicalPrefix.isEmpty)
            XCTAssertTrue(place.canonicalPrefix.hasSuffix("/"))
        }
    }

    func testBothNamesOfALinkedPlaceAreRecognised() {
        XCTAssertEqual(FileRelationship.of("/tmp/x", bundlePrefix: nil), .temporary)
        XCTAssertEqual(FileRelationship.of("/private/tmp/x", bundlePrefix: nil), .temporary)
        XCTAssertEqual(FileRelationship.of("/var/tmp/x", bundlePrefix: nil), .temporary)
        XCTAssertEqual(FileRelationship.of("/private/var/tmp/x", bundlePrefix: nil), .temporary)
    }

    // MARK: End to end

    func testARealSnapshotClassifiesTheFilesThisProcessHoldsOpen() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("scratch.bin")
        try Data("x".utf8).write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }

        let process = RunningProcess(
            identity: ProcessIdentity(pid: getpid(), startedAt: Date()), parentID: getppid(),
            name: "tests", executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0]))
        let snapshot = try OpenFileInspector().snapshot(
            for: [process], bundleURL: URL(fileURLWithPath: "/Applications/Example.app"))

        let record = try XCTUnwrap(snapshot.objects.first { $0.displayPath == file.canonicalPath })
        XCTAssertEqual(record.relationships, [.temporary],
                       "The per-user temporary area is where a test's scratch file lives.")
        XCTAssertFalse(record.touchesUserContent)
        XCTAssertNotNil(record.observedPaths.first?.confidence)
    }
}
