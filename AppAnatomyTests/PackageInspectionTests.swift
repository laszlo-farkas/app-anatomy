import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class PackageInspectionTests: XCTestCase {
    func testSupportedKinds() {
        for (name, kind) in [("Download.ZIP", PackageInspection.Kind.zip), ("Install.pkg", .pkg),
                             ("Install.mpkg", .pkg), ("Disk.dmg", .dmg)] {
            XCTAssertEqual(PackageInspection.Kind(url: URL(fileURLWithPath: name)), kind)
        }
        XCTAssertNil(PackageInspection.Kind(url: URL(fileURLWithPath: "App.app")))
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testZIPListsEntriesAndUsesExactFileHash() throws {
        let root = try fixture()
        let file = root.appendingPathComponent("payload.txt")
        try Data("fixture".utf8).write(to: file)
        let archive = root.appendingPathComponent("Download.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-q", archive.path, file.lastPathComponent]
        process.currentDirectoryURL = root
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let before = try Data(contentsOf: archive)
        let report = try PackageInspection.inspect(archive)
        XCTAssertEqual(report.kind, .zip)
        XCTAssertEqual(report.sha256, try BundleContentHash.file(at: archive).hex)
        XCTAssertEqual(report.virusTotalURL?.lastPathComponent, report.sha256)
        XCTAssertTrue(report.detailsComplete, report.detailsError ?? "")
        XCTAssertTrue(report.details.contains("payload.txt"))
        XCTAssertEqual(try Data(contentsOf: archive), before)
    }

    /// Build a harmless local flat package, never invoking Installer.
    func testFlatPKGShowsContainerWithoutInstalling() throws {
        let root = try fixture()
        let payload = root.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: false)
        try Data("fixture".utf8).write(to: payload.appendingPathComponent("readme.txt"))
        let archive = root.appendingPathComponent("Sample.pkg")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pkgbuild")
        process.arguments = ["--root", payload.path, "--identifier", "invalid.fixture.preinstall",
                             "--version", "1.0", "--install-location", "/private/tmp/unused-fixture-root", archive.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let before = try Data(contentsOf: archive)
        let report = try PackageInspection.inspect(archive)
        XCTAssertEqual(report.kind, .pkg)
        XCTAssertTrue(report.detailsComplete, report.detailsError ?? "")
        XCTAssertTrue(report.details.contains("PackageInfo"))
        XCTAssertTrue(report.details.contains("Payload"))
        XCTAssertEqual(report.sha256, try BundleContentHash.file(at: archive).hex)
        XCTAssertEqual(try Data(contentsOf: archive), before)
    }

    /// The image is generated from fictional files. Inspection itself only runs imageinfo.
    func testDiskImageReportsMetadataWithoutMountingIt() throws {
        let root = try fixture()
        let payload = root.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: false)
        try Data("fixture".utf8).write(to: payload.appendingPathComponent("readme.txt"))
        let archive = root.appendingPathComponent("Sample.dmg")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["create", "-quiet", "-format", "UDZO", "-fs", "HFS+",
                             "-volname", "App Anatomy Fixture", "-srcfolder", payload.path, archive.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let before = try Data(contentsOf: archive)
        let report = try PackageInspection.inspect(archive)
        XCTAssertEqual(report.kind, .dmg)
        XCTAssertTrue(report.detailsComplete, report.detailsError ?? "")
        XCTAssertTrue(report.details.contains("<plist"))
        XCTAssertEqual(report.sha256, try BundleContentHash.file(at: archive).hex)
        XCTAssertEqual(try Data(contentsOf: archive), before)
    }

    func testCorruptPackageAndImageKeepCoverageUnavailable() throws {
        let root = try fixture()
        for name in ["damaged.pkg", "damaged.dmg"] {
            let item = root.appendingPathComponent(name)
            let data = Data("invalid container".utf8)
            try data.write(to: item)
            let report = try PackageInspection.inspect(item)
            XCTAssertFalse(report.detailsComplete, name)
            XCTAssertNotNil(report.detailsError, name)
            XCTAssertEqual(try Data(contentsOf: item), data)
            XCTAssertNotNil(report.sha256)
        }
    }

    func testZIPEntryListingIsBounded() throws {
        let root = try fixture()
        let payload = root.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: false)
        for index in 0..<1200 {
            let name = String(repeating: "x", count: 230) + "-\(index).txt"
            try Data().write(to: payload.appendingPathComponent(name))
        }
        let archive = root.appendingPathComponent("Many.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-q", "-r", archive.path, payload.lastPathComponent]
        process.currentDirectoryURL = root
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let report = try PackageInspection.inspect(archive)
        XCTAssertFalse(report.detailsComplete)
        XCTAssertTrue(report.detailsError?.contains("Output limit") == true)
        XCTAssertLessThanOrEqual(report.details.utf8.count, 256 * 1024)
    }

    func testCorruptArchiveIsNotPresentedAsComplete() throws {
        let archive = try fixture().appendingPathComponent("bad.zip")
        try Data("not a ZIP".utf8).write(to: archive)
        let report = try PackageInspection.inspect(archive)
        XCTAssertFalse(report.detailsComplete)
        XCTAssertNotNil(report.detailsError)
        XCTAssertNotNil(report.sha256, "The file digest does not depend on the archive reader.")
    }

    func testNonRegularFileAndSymlinkAreRejected() throws {
        let root = try fixture()
        let directory = root.appendingPathComponent("fake.zip")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        XCTAssertThrowsError(try PackageInspection.inspect(directory))
        let file = root.appendingPathComponent("file")
        try Data("fixture".utf8).write(to: file)
        let symlink = root.appendingPathComponent("link.zip")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: file)
        XCTAssertThrowsError(try PackageInspection.inspect(symlink))
    }

    func testDownloadProvenanceIsReadWithoutChangingIt() throws {
        let archive = try fixture().appendingPathComponent("download.zip")
        try Data("fixture".utf8).write(to: archive)
        let sources = ["https://name:secret@Example.TEST/private/path?token=key#fragment", "https://example.test", "file:///private/path", "https://downloads.example.net/file"]
        let data = try PropertyListSerialization.data(fromPropertyList: sources, format: .binary, options: 0)
        let result = data.withUnsafeBytes {
            setxattr(archive.path, "com.apple.metadata:kMDItemWhereFroms",
                     $0.baseAddress, $0.count, 0, 0)
        }
        XCTAssertEqual(result, 0)
        let quarantine = Data("0081;65000000;Example Browser;private-identifier".utf8)
        XCTAssertEqual(quarantine.withUnsafeBytes { setxattr(archive.path, "com.apple.quarantine",
            $0.baseAddress, $0.count, 0, 0) }, 0)
        let report = try PackageInspection.inspect(archive)
        XCTAssertEqual(report.provenance.hosts, ["example.test", "downloads.example.net"])
        XCTAssertEqual(report.provenance.sourceStatus, .recorded)
        XCTAssertEqual(report.provenance.quarantineStatus, .recorded)
        XCTAssertEqual(report.provenance.recordedQuarantineDate, Date(timeIntervalSince1970: Double(0x65000000)))
        XCTAssertEqual(try PackageInspection.inspect(archive).provenance, report.provenance)
        for (name, expected) in [("com.apple.metadata:kMDItemWhereFroms", data), ("com.apple.quarantine", quarantine)] {
            var bytes = Data(count: expected.count)
            XCTAssertEqual(bytes.withUnsafeMutableBytes { getxattr(archive.path, name, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }, expected.count)
            XCTAssertEqual(bytes, expected)
        }
    }

    func testMissingAndMalformedContainerMetadataRemainDistinct() throws {
        let archive = try fixture().appendingPathComponent("download.zip")
        try Data("fixture".utf8).write(to: archive)
        let absent = try PackageInspection.inspect(archive).provenance
        XCTAssertEqual(absent.sourceStatus, .notRecorded)
        XCTAssertEqual(absent.quarantineStatus, .notRecorded)
        let malformed = Data("not a plist".utf8)
        XCTAssertEqual(malformed.withUnsafeBytes { setxattr(archive.path, "com.apple.metadata:kMDItemWhereFroms",
            $0.baseAddress, $0.count, 0, 0) }, 0)
        let invalid = try PackageInspection.inspect(archive).provenance
        XCTAssertEqual(invalid.sourceStatus, .unavailable)
        XCTAssertTrue(invalid.hosts.isEmpty)
        XCTAssertEqual(invalid.quarantineStatus, .notRecorded)
    }

    func testSnapshotRejectsReplacedPinnedIdentity() throws {
        let root = try fixture()
        let archive = root.appendingPathComponent("download.zip")
        try Data("fixture".utf8).write(to: archive)
        let fd = open(archive.path, O_RDONLY | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        var original = stat()
        XCTAssertEqual(fstat(fd, &original), 0)
        try FileManager.default.moveItem(at: archive, to: root.appendingPathComponent("old"))
        try Data("fixture".utf8).write(to: archive)
        let copy = root.appendingPathComponent("copy.zip")
        XCTAssertThrowsError(try ReviewedContainerSnapshot.copy(archive, to: copy, expectedIdentity: original)) {
            XCTAssertEqual($0 as? ReviewedContainerSnapshot.Failure, .changed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }
}
