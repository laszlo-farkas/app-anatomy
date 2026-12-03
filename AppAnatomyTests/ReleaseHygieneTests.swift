import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The v1 release-hygiene fixes, each pinned by the behaviour that was wrong.
///
/// These are semantic tests, not snapshots: what matters is that a person can find an
/// application by the name they can see, that an identifier is never formatted as a quantity,
/// that an empty file reads as empty, and that a published schema is actually published.
final class ReleaseHygieneTests: XCTestCase {
    // MARK: Search identity

    private func application(file: String, declaredName: String,
                             identifier: String? = nil) -> InstalledApplication {
        let url = URL(fileURLWithPath: "/Applications/\(file)")
        return InstalledApplication(
            id: url, url: url, name: declaredName, bundleIdentifier: identifier,
            version: "1.0", build: "1", minimumSystemVersion: nil, executableName: nil,
            packageType: "APPL", category: nil, isSystemApp: false, sizeInBytes: nil,
            canonicalPath: url.path)
    }

    /// The defect: the row draws the file name, the filter matched only the declared name.
    /// Visual Studio Code ships as `Visual Studio Code.app` and declares `Code`.
    func testAnApplicationIsFoundByTheNameTheListDisplays() {
        let code = application(file: "Visual Studio Code.app", declaredName: "Code",
                               identifier: "com.microsoft.VSCode")
        XCTAssertEqual(code.fileName, "Visual Studio Code.app",
                       "This is what the list draws, so this is what must be searchable.")
        XCTAssertTrue(code.matchesSearch("Visual Studio Code"))
        XCTAssertTrue(code.matchesSearch("Visual Studio"))
        XCTAssertTrue(code.matchesSearch("visual studio code"), "Case must not matter.")
        XCTAssertTrue(code.matchesSearch("Visual Studio Code.app"), "With the extension too.")
    }

    func testTheDeclaredNameAndBundleIdentifierStaySearchable() {
        let code = application(file: "Visual Studio Code.app", declaredName: "Code",
                               identifier: "com.microsoft.VSCode")
        XCTAssertTrue(code.matchesSearch("Code"), "The declared name still works.")
        XCTAssertTrue(code.matchesSearch("com.microsoft"), "So does the identifier.")
        XCTAssertTrue(code.matchesSearch("VSCode"))
    }

    func testAnUnrelatedQueryStillMatchesNothing() {
        let code = application(file: "Visual Studio Code.app", declaredName: "Code")
        XCTAssertFalse(code.matchesSearch("Photoshop"))
        XCTAssertTrue(code.matchesSearch(""), "An empty query is not a filter.")
        XCTAssertTrue(code.matchesSearch("   "), "Nor is whitespace.")
    }

    /// The same, through the filter the library actually uses.
    func testTheLibraryFilterFindsAnApplicationByItsDisplayedName() {
        let code = application(file: "Visual Studio Code.app", declaredName: "Code",
                               identifier: "com.microsoft.VSCode")
        let safari = application(file: "Safari.app", declaredName: "Safari",
                                 identifier: "com.apple.Safari")
        func search(_ query: String) -> [String] {
            ApplicationFilter.apply([code, safari], scope: .all, search: query, sort: .name,
                                    includeSystem: true, recent: [], watchlist: [])
                .map(\.fileName)
        }
        XCTAssertEqual(search("Visual Studio Code"), ["Visual Studio Code.app"])
        XCTAssertEqual(search("Code"), ["Visual Studio Code.app"])
        XCTAssertEqual(search("Safari"), ["Safari.app"])
        XCTAssertEqual(search("nothing-like-this"), [])
    }

    // MARK: File size

    /// The defect: zero rendered as "Zero KB" directly beside "410 bytes".
    func testAnEmptyFileReadsAsNoBytesRatherThanARoundedUnit() {
        XCTAssertEqual(FileSize.string(0), "0 bytes")
        XCTAssertNotEqual(FileSize.string(0), "Zero KB")
    }

    func testSmallSizesStayInBytesAndLargeOnesAreHumanReadable() {
        XCTAssertEqual(FileSize.string(1), "1 byte")
        XCTAssertEqual(FileSize.string(41), "41 bytes")
        XCTAssertEqual(FileSize.string(410), "410 bytes")
        XCTAssertEqual(FileSize.string(999), "999 bytes")
        // Above a kilobyte the system's own file-size wording takes over, which is what the
        // rest of macOS shows; this type only corrects zero.
        XCTAssertTrue(FileSize.string(10_000).contains("KB"))
        XCTAssertTrue(FileSize.string(1_500_000_000).contains("GB"))
    }

    func testEveryFileSizeIsStatedInTheSameVocabulary() {
        // The sizes a reader sees side by side in one list must not be two kinds of answer.
        let rendered = [0, 41, 185, 410].map { FileSize.string(Int64($0)) }
        XCTAssertEqual(rendered, ["0 bytes", "41 bytes", "185 bytes", "410 bytes"])
    }

    // MARK: Memory size

    /// The same defect as the file-size one, in the other byte domain.
    func testNoMemoryReadsAsARoundedUnit() {
        XCTAssertEqual(MemorySize.string(UInt64(0)), "0 bytes")
        XCTAssertNotEqual(MemorySize.string(UInt64(0)), "Zero KB")
        XCTAssertEqual(MemorySize.string(Int64(0)), "0 bytes", "Signed and unsigned agree.")
    }

    /// Everything above zero must read exactly as it did — this is the guard against the fix
    /// quietly changing how memory is worded.
    func testNonZeroMemoryWordingIsUnchanged() {
        for value: Int64 in [1, 41, 410, 1_000, 1_024, 1_048_576, 1_073_741_824, 5_368_709_120] {
            XCTAssertEqual(MemorySize.string(value),
                           ByteCountFormatter.string(fromByteCount: value, countStyle: .memory),
                           "Memory wording changed at \(value) bytes.")
        }
    }

    func testMemoryAndFileSizesStayDifferentDomains() {
        // One megabyte of file is 1,000,000 bytes; one megabyte of memory is 1,048,576. A single
        // formatter would be wrong in one of the two places, so the two must not converge.
        XCTAssertNotEqual(MemorySize.string(Int64(1_000_000)), FileSize.string(1_000_000),
                          "Powers of two and powers of ten must not collapse into one answer.")
        XCTAssertEqual(MemorySize.string(Int64(0)), FileSize.string(0),
                       "They agree only at zero, where there is nothing to scale.")
    }

    func testTypicalProcessMemoryReadsSensibly() {
        XCTAssertTrue(MemorySize.string(UInt64(1)).contains("byte"))
        XCTAssertTrue(MemorySize.string(UInt64(64 * 1_048_576)).contains("MB"))
        XCTAssertTrue(MemorySize.string(UInt64(3 * 1_073_741_824)).contains("GB"))
    }

    // MARK: Export schemas

    /// Every document the command line publishes as a stable schema must carry one.
    func testEveryPublishedExportDeclaresItsSchema() throws {
        let advertised = [
            "appanatomy.code-signature/1", "appanatomy.privacy/1", "appanatomy.entitlements/1",
            "appanatomy.bundle/1", "appanatomy.anatomy/2", "appanatomy.network/1",
            "appanatomy.open-files/1",
        ]
        for schema in advertised {
            XCTAssertTrue(SignatureCommandLine.usage.contains(schema),
                          "\(schema) is no longer advertised; the list needs updating.")
        }
    }

    func testTheOpenFilesDocumentCarriesItsSchema() throws {
        let snapshot = OpenFileSnapshot(applicationURL: URL(fileURLWithPath: "/Applications/F.app"),
                                        readings: [], startedAt: Date(), completedAt: Date())
        let document = OpenFileExport.document(snapshot, application: URL(fileURLWithPath: "/Applications/F.app"))
        XCTAssertEqual(document.schema, "appanatomy.open-files/1")
    }

    // MARK: Accessibility wording

    private func record(paths: [String], descriptors: Int = 1, links: UInt16 = 1,
                        size: Int64? = 2_048, flags: UInt32 = 0x1) -> OpenFileRecord {
        let object = FileObjectIdentity(deviceID: 1, inode: 7)
        var built: [OpenFileDescriptor] = []
        for index in 0..<max(descriptors, paths.count) {
            let path = paths[min(index, paths.count - 1)]
            built.append(OpenFileDescriptor(
                process: ProcessIdentity(pid: pid_t(10 + index), startedAt: Date(timeIntervalSince1970: 1)),
                descriptor: Int32(3 + index), path: path, isPathComplete: true, kind: .regularFile,
                object: object, linkCount: links, sizeBytes: size,
                access: OpenFileInspector.accessMode(flags), observedAt: Date()))
        }
        return OpenFileRecord(object: object, descriptors: built, bundlePrefix: nil)
    }

    private func presentation(_ records: [OpenFileRecord]) -> OpenFilesPresentation {
        let descriptors = records.flatMap(\.descriptors)
        let reading = ProcessFileReading(
            process: ProcessIdentity(pid: 10, startedAt: Date(timeIntervalSince1970: 1)),
            processName: "Helper", component: nil,
            descriptors: .known(descriptors, .observed("test", by: .openFiles)),
            observedAt: Date())
        let snapshot = OpenFileSnapshot(applicationURL: URL(fileURLWithPath: "/Applications/F.app"),
                                        readings: [reading], startedAt: Date(), completedAt: Date())
        return OpenFilesPresentation(snapshot: snapshot, hasSampled: true)
    }

    /// One sentence per row, not eight fragments — and it still obeys the wording rules.
    func testARowIsSpokenAsOneSentenceThatDescribesLocationNotOwnership() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.canonicalPath
        let record = record(paths: ["\(home)/Documents/contract.pdf"])
        let label = presentation([record]).accessibilityLabel(for: record)
        XCTAssertTrue(label.hasPrefix("contract.pdf"))
        XCTAssertTrue(label.contains("User File"), "The location is spoken.")
        XCTAssertTrue(label.contains("Opened for reading"), "Never 'read'.")
        XCTAssertFalse(label.lowercased().contains("belongs to"))
        XCTAssertFalse(label.lowercased().contains(" wrote"))
        XCTAssertTrue(label.contains("\(home)/Documents/contract.pdf"), "The path is still spoken.")
    }

    func testTheSpokenRowSaysWhenAnObjectIsDeletedButStillOpen() {
        let record = record(paths: ["/private/tmp/gone"], links: 0)
        let label = presentation([record]).accessibilityLabel(for: record)
        XCTAssertTrue(label.contains("deleted, still open"))
        XCTAssertFalse(label.lowercased().contains("missing"))
        XCTAssertFalse(label.lowercased().contains("broken"))
    }

    func testTheSpokenRowUsesTheCorrectedFileSizeWording() {
        let record = record(paths: ["/private/tmp/empty"], size: 0)
        XCTAssertTrue(presentation([record]).accessibilityLabel(for: record).contains("0 bytes"))
    }

    func testAGroupHeadingIsSpokenAsOneHeadingWithItsCount() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.canonicalPath
        let model = presentation([record(paths: ["\(home)/Documents/a.pdf"])])
        let group = try XCTUnwrap(model.groups.first)
        XCTAssertEqual(group.accessibilityHeading, "User File, 1 filesystem object")

        let many = presentation([record(paths: ["\(home)/Documents/a.pdf"])])
        XCTAssertTrue(try XCTUnwrap(many.groups.first).accessibilityHeading.contains("filesystem object"))
    }

    func testMixedAccessModesAreSpokenWithoutClaimingActivity() {
        let object = FileObjectIdentity(deviceID: 1, inode: 9)
        let descriptors = [0x1, 0x2].enumerated().map { index, flags in
            OpenFileDescriptor(
                process: ProcessIdentity(pid: pid_t(10 + index), startedAt: Date(timeIntervalSince1970: 1)),
                descriptor: Int32(3 + index), path: "/private/tmp/shared", isPathComplete: true,
                kind: .regularFile, object: object, linkCount: 1, sizeBytes: 10,
                access: OpenFileInspector.accessMode(UInt32(flags)), observedAt: Date())
        }
        let record = OpenFileRecord(object: object, descriptors: descriptors, bundlePrefix: nil)
        let label = presentation([record]).accessibilityLabel(for: record)
        XCTAssertTrue(label.contains("opened for reading and for writing by different processes"))
        XCTAssertFalse(label.lowercased().contains("wrote"))
    }
}
