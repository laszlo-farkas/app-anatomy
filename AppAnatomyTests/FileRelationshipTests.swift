import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// Where an observed path is — and, at least as often, what that does not mean.
final class FileRelationshipTests: XCTestCase {
    private static let home = FileManager.default.homeDirectoryForCurrentUser.canonicalPath
    private static let bundle = "/Applications/Example.app/"

    private func relationship(_ path: String, bundle: String? = nil) -> FileRelationship {
        FileRelationship.of(path, bundlePrefix: bundle)
    }

    private func inHome(_ tail: String) -> String { "\(Self.home)/\(tail)" }

    // MARK: Containment

    func testContainmentComparesWholePathComponents() {
        XCTAssertTrue(StandardLocation.contains("/Applications/Foo.app",
                                                "/Applications/Foo.app/Contents/Info.plist"))
        XCTAssertTrue(StandardLocation.contains("/Applications/Foo.app/", "/Applications/Foo.app"))
        XCTAssertFalse(StandardLocation.contains("/Applications/Foo.app", "/Applications/Foo.app2"),
                       "A text prefix test would report one application's files as another's.")
        XCTAssertFalse(StandardLocation.contains("/Applications/Foo.app",
                                                 "/Applications/Foo.application/x"))
        XCTAssertFalse(StandardLocation.contains("/Applications/Foo.app", "/Applications/Fo"))
    }

    func testANeighbouringBundleIsNotInsideTheInspectedOne() {
        XCTAssertEqual(relationship("/Applications/Example.app2/Contents/MacOS/x", bundle: Self.bundle),
                       .other)
        XCTAssertEqual(relationship("/Applications/Example.app/Contents/MacOS/x", bundle: Self.bundle),
                       .insideApplicationBundle)
        XCTAssertEqual(relationship("/Applications/Example.app", bundle: Self.bundle),
                       .insideApplicationBundle, "The bundle itself is inside itself.")
    }

    func testAnotherApplicationsBundleIsNotThisApplicationsFile() {
        XCTAssertEqual(relationship("/Applications/Other.app/Contents/Resources/x.dat",
                                    bundle: Self.bundle), .other)
    }

    // MARK: Standard locations

    func testTheStandardLibraryLocationsAreRecognised() {
        XCTAssertEqual(relationship(inHome("Library/Application Support/Example/db.sqlite")),
                       .applicationSupport)
        XCTAssertEqual(relationship(inHome("Library/Preferences/com.example.app.plist")), .preferences)
        XCTAssertEqual(relationship(inHome("Library/Preferences/ByHost/com.example.plist")), .preferences)
        XCTAssertEqual(relationship(inHome("Library/Caches/com.example/data")), .cache)
        XCTAssertEqual(relationship(inHome("Library/Containers/com.example/Data/x")), .container)
        XCTAssertEqual(relationship(inHome("Library/Group Containers/ABC.com.example/x")), .groupContainer)
        XCTAssertEqual(relationship(inHome("Library/Logs/Example/run.log")), .logs)
    }

    func testTheMachineWideLibraryLocationsAreRecognised() {
        XCTAssertEqual(relationship("/Library/Application Support/Example/db"), .applicationSupport)
        XCTAssertEqual(relationship("/Library/Caches/com.example/x"), .cache)
        XCTAssertEqual(relationship("/Library/Preferences/com.example.plist"), .preferences)
        XCTAssertEqual(relationship("/Library/Logs/Example/run.log"), .logs)
    }

    /// The whole point of the category, stated as a test: location is not ownership.
    func testALocationCategorySaysNothingAboutWhichApplicationOwnsTheFile() {
        let other = relationship(inHome("Library/Application Support/OtherVendor/shared.db"))
        XCTAssertEqual(other, .applicationSupport,
                       "It is in Application Support. That is where it is.")
        XCTAssertTrue(FileRelationship.applicationSupport.explanation.contains("not whose it is"))
    }

    // MARK: Temporary

    func testTemporaryLocations() {
        XCTAssertEqual(relationship("/private/tmp/example.sock"), .temporary)
        XCTAssertEqual(relationship("/private/var/tmp/scratch"), .temporary)
        XCTAssertEqual(relationship("/private/var/folders/69/abc/T/example.db"), .temporary)
        // `/tmp` is a link to `/private/tmp`, and the table was built from resolved paths, so
        // the written form is recognised too.
        XCTAssertEqual(relationship("/tmp/example.sock"), .temporary)
    }

    func testThePerUserTemporaryAreaIsTemporaryRatherThanSystem() {
        XCTAssertEqual(relationship("/private/var/folders/69/x/C/com.example"), .temporary,
                       "macOS puts per-user caches here. It is not a system database.")
        XCTAssertEqual(relationship("/private/var/db/dslocal/x"), .systemResource)
    }

    // MARK: User content

    func testHomeFolderContentOutsideLibraryIsAUserFile() {
        XCTAssertEqual(relationship(inHome("Documents/customer-contract.pdf")), .userFile)
        XCTAssertEqual(relationship(inHome("Desktop/notes.txt")), .userFile)
        XCTAssertEqual(relationship(inHome("Downloads/installer.dmg")), .userFile)
        XCTAssertEqual(relationship(inHome("Projects/AppAnatomy/README.md")), .userFile,
                       "A project folder is the person's content as much as Documents is.")
        XCTAssertEqual(relationship(inHome("Pictures/photo.jpg")), .userFile)
        XCTAssertEqual(relationship(inHome("Music/song.mp3")), .userFile)
    }

    /// The distinction that keeps an application's own store from being described as somebody's
    /// documents.
    func testTheLibraryFolderIsNotUserContent() {
        XCTAssertEqual(relationship(inHome("Library/Something/unrecognised.db")), .library)
        XCTAssertNotEqual(relationship(inHome("Library/Something/unrecognised.db")), .userFile)
        XCTAssertFalse(FileRelationship.library.isUserContent)
        XCTAssertTrue(FileRelationship.userFile.isUserContent)
    }

    func testRecognisedLibrarySubfoldersWithNoCategoryOfTheirOwnReadAsLibrary() {
        XCTAssertEqual(relationship(inHome("Library/Saved Application State/com.example.savedState")),
                       .library)
        XCTAssertEqual(relationship(inHome("Library/HTTPStorages/com.example")), .library)
        XCTAssertEqual(relationship(inHome("Library/LaunchAgents/com.example.plist")), .library)
        XCTAssertEqual(relationship("/Library/LaunchDaemons/com.example.plist"), .library)
    }

    // MARK: System and third-party software

    func testMacOSOwnedLocationsAreSystemResources() {
        XCTAssertEqual(relationship("/System/Library/CoreServices/Finder.app/x"), .systemResource)
        XCTAssertEqual(relationship("/usr/share/icu/x"), .systemResource)
        XCTAssertEqual(relationship("/bin/zsh"), .systemResource)
        XCTAssertEqual(relationship("/sbin/mount"), .systemResource)
        XCTAssertEqual(relationship("/dev/null"), .systemResource)
        XCTAssertEqual(relationship("/private/etc/hosts"), .systemResource)
    }

    /// Homebrew is not Apple's, so calling it a system resource would be wrong in the one way
    /// that matters: it would imply macOS manages it.
    func testThirdPartySoftwareLocationsAreNotSystemResources() {
        XCTAssertEqual(relationship("/usr/local/lib/libfoo.dylib"), .localSoftware)
        XCTAssertEqual(relationship("/opt/homebrew/lib/libfoo.dylib"), .localSoftware)
        XCTAssertEqual(relationship("/opt/local/bin/port"), .localSoftware)
        XCTAssertNotEqual(relationship("/usr/local/lib/libfoo.dylib"), .systemResource)
    }

    /// `/usr/local` sits inside `/usr`, and the more specific answer has to win.
    func testTheMostSpecificLocationWins() {
        XCTAssertEqual(relationship("/usr/lib/libSystem.dylib"), .systemResource)
        XCTAssertEqual(relationship("/usr/local/lib/libSystem.dylib"), .localSoftware)
        XCTAssertEqual(relationship(inHome("Library/Caches/x")), .cache)
        XCTAssertEqual(relationship(inHome("Library/x")), .library)
        XCTAssertEqual(relationship(inHome("x")), .userFile)
    }

    // MARK: Volumes

    func testVolumesAreNamedForTheMountPointRatherThanForTheHardware() {
        XCTAssertEqual(relationship("/Volumes/Backup/archive.zip"), .mountedVolume)
        XCTAssertEqual(FileRelationship.mountedVolume.rawValue, "Mounted Volume")
        XCTAssertTrue(FileRelationship.mountedVolume.explanation.contains("disk image"),
                      "A mounted volume may not be an external disk, and the wording must not imply it is.")
    }

    func testABundleRunningFromAMountedVolumeIsStillInsideItsBundle() {
        XCTAssertEqual(relationship("/Volumes/Installer/Example.app/Contents/MacOS/Example",
                                    bundle: "/Volumes/Installer/Example.app/"),
                       .insideApplicationBundle)
    }

    // MARK: Other and unknown

    /// Processes that watch the filesystem hold the root open. It is macOS's, but it cannot be
    /// a prefix entry: every path is inside it.
    func testTheRootDirectoryIsASystemResourceWithoutSwallowingEverythingElse() {
        XCTAssertEqual(relationship("/"), .systemResource)
        XCTAssertEqual(relationship("/somewhere-unusual/data.bin"), .other,
                       "Matching the root as a prefix would make every unrecognised path system.")
        XCTAssertEqual(relationship("/cores/core.1234"), .other)
    }

    func testAnAbsolutePathInNoRecognisedLocationIsOtherRatherThanUnknown() {
        XCTAssertEqual(relationship("/cores/core.1234"), .other)
        XCTAssertEqual(relationship("/somewhere-unusual/data.bin"), .other)
    }

    func testAPathThatIsNotAPathIsUnknown() {
        XCTAssertEqual(relationship(""), .unknown)
        XCTAssertEqual(relationship("folders/69/T/truncated.db"), .unknown,
                       "A relative fragment is not a location, and nothing is prefixed onto it to make one.")
    }

    func testOtherAndUnknownAreDifferentAnswers() {
        XCTAssertNotEqual(relationship("/cores/x"), relationship("relative/x"))
    }

    // MARK: Normalisation and case

    /// The classifier must not reach for the filesystem: it runs over paths the kernel already
    /// resolved, at a later moment, when the name may no longer mean what it did.
    func testClassificationDoesNotDependOnThePathExisting() {
        let absent = inHome("Documents/this-file-does-not-exist-\(UUID().uuidString).pdf")
        XCTAssertFalse(FileManager.default.fileExists(atPath: absent))
        XCTAssertEqual(relationship(absent), .userFile,
                       "Where a path is does not depend on whether anything is there now.")
    }

    func testClassificationIsNotGloballyCaseFolded() {
        // An APFS volume may be case-sensitive, where these are two different folders.
        XCTAssertEqual(relationship("/SYSTEM/Library/x"), .other,
                       "Lowercasing everything would be wrong on a case-sensitive volume.")
        XCTAssertEqual(relationship("/System/Library/x"), .systemResource)
    }

    func testTheSameAnswerIsGivenEveryTime() {
        let path = inHome("Library/Application Support/Example/db.sqlite")
        XCTAssertEqual(Set((0..<50).map { _ in relationship(path) }).count, 1)
    }

    // MARK: Evidence

    func testEachClassificationCarriesEvidenceAboutLocation() throws {
        let observation = ObservedFilePath(path: inHome("Library/Caches/com.example/x"),
                                           bundlePrefix: nil)
        XCTAssertEqual(observation.relationship, .cache)
        XCTAssertEqual(observation.evidence.kind, .fileLocation)
        XCTAssertEqual(observation.evidence.source, .openFiles)
        XCTAssertEqual(observation.evidence.origin, .location)
        XCTAssertTrue(observation.evidence.detail.contains("not of who the file belongs to"),
                      "The evidence has to say what it is evidence of.")
    }

    func testTheConfidenceIsAboutTheLocationClaimAndIsDerived() throws {
        let observation = ObservedFilePath(path: "/System/Library/x", bundlePrefix: nil)
        let confidence = try XCTUnwrap(observation.confidence)
        XCTAssertEqual(confidence.level, .confirmed,
                       "Containment is arithmetic on the path. Where it is, is certain.")
        XCTAssertEqual(Confidence(evidence: confidence.evidence)?.level, confidence.level,
                       "Derived by the shared model rather than written down here.")
    }

    func testAnUnusablePathSupportsNoLocationAndSoHasNoConfidence() throws {
        let observation = ObservedFilePath(path: "not/absolute", bundlePrefix: nil)
        XCTAssertEqual(observation.relationship, .unknown)
        XCTAssertNil(observation.confidence,
                     "Nothing argues for a location, so no level is manufactured for one.")
        XCTAssertEqual(observation.evidence.polarity, .context)
    }

    func testEveryCaseExplainsItselfWithoutClaimingOwnership() {
        for relationship in FileRelationship.allCases {
            XCTAssertFalse(relationship.explanation.isEmpty, "\(relationship) explains nothing.")
            XCTAssertFalse(relationship.explanation.lowercased().contains("belongs to this application"),
                           "\(relationship) reads as an ownership claim.")
        }
    }

    // MARK: Performance

    func testClassifyingManyPathsDoesNoFilesystemWork() {
        let paths = (0..<5_000).map { inHome("Library/Application Support/Example/file-\($0).db") }
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for path in paths { _ = FileRelationship.of(path, bundlePrefix: Self.bundle) }
        }
        XCTAssertLessThan(elapsed, .milliseconds(250),
                          "Classification is lexical. Anything near a syscall per path would show here.")
    }
}
