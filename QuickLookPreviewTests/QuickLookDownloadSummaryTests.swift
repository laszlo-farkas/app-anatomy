import Foundation
import Darwin
import XCTest
@testable import QuickLookCore

final class QuickLookDownloadSummaryTests: XCTestCase {
    func testBoundedHashRecognizedMarkerAndLargeOmission() throws {
        let root = try fixture()
        let url = root.appendingPathComponent("Example.zip")
        try Data([0x50, 0x4b, 0x03, 0x04, 0x41]).write(to: url)
        let summary = try QuickLookDownloadSummary.inspect(url)
        XCTAssertEqual(summary.kind, .zip)
        XCTAssertEqual(summary.byteCount, 5)
        XCTAssertTrue(summary.recognizedHeader)
        XCTAssertEqual(summary.sha256?.count, 64)
        XCTAssertEqual(summary.displayName, "Example.zip")
        let shallow = try QuickLookDownloadSummary.inspect(url, hashLimit: 4)
        XCTAssertTrue(shallow.recognizedHeader)
        XCTAssertNil(shallow.sha256)
    }

    func testDiskImageFooterAndPackageMarkerAreNotTrustVerdicts() throws {
        let root = try fixture()
        let dmg = root.appendingPathComponent("Example.dmg")
        var data = Data(repeating: 0, count: 520)
        data.replaceSubrange(8..<12, with: Data("koly".utf8))
        try data.write(to: dmg)
        XCTAssertTrue(try QuickLookDownloadSummary.inspect(dmg).recognizedHeader)
        let pkg = root.appendingPathComponent("Example.pkg")
        try Data("xar!not validated".utf8).write(to: pkg)
        XCTAssertTrue(try QuickLookDownloadSummary.inspect(pkg).recognizedHeader)
        let bad = root.appendingPathComponent("Damaged.zip")
        try Data("not a ZIP".utf8).write(to: bad)
        XCTAssertFalse(try QuickLookDownloadSummary.inspect(bad).recognizedHeader)
    }

    func testLinkAndDirectoryAndUnknownTypeAreRejected() throws {
        let root = try fixture()
        let file = root.appendingPathComponent("Example.zip")
        try Data("fixture".utf8).write(to: file)
        let link = root.appendingPathComponent("Link.zip")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try QuickLookDownloadSummary.inspect(link))
        let directory = root.appendingPathComponent("Directory.pkg")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        XCTAssertThrowsError(try QuickLookDownloadSummary.inspect(directory))
        XCTAssertThrowsError(try QuickLookDownloadSummary.inspect(root.appendingPathComponent("unknown.txt")))
        XCTAssertThrowsError(try QuickLookDownloadSummary.inspect(file, hashLimit: QuickLookDownloadSummary.hashBudget + 1))
    }

    func testProvenanceOnlyDisplaysHostNeverPathOrCredentials() throws {
        let root = try fixture()
        let url = root.appendingPathComponent("Example.zip")
        try Data([0x50, 0x4b, 0x03, 0x04]).write(to: url)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["https://name:secret@Example.TEST/private?token=secret#fragment", "http://example.test/other", "file:///private", "https://downloads.example.net/file"], format: .binary, options: 0)
        let n = plist.withUnsafeBytes { setxattr(url.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, $0.count, 0, 0) }
        XCTAssertEqual(n, 0)
        let quarantine = Data("0081;65000000;Example;private-identifier".utf8)
        XCTAssertEqual(quarantine.withUnsafeBytes { setxattr(url.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0) }, 0)
        let report = try QuickLookDownloadSummary.inspect(url)
        XCTAssertEqual(report.provenance.sourceStatus, .recorded)
        XCTAssertEqual(report.provenance.hosts, ["example.test", "downloads.example.net"])
        XCTAssertEqual(report.provenance.quarantineStatus, .recorded)
        XCTAssertEqual(report.provenance.recordedQuarantineDate, Date(timeIntervalSince1970: Double(0x65000000)))
        XCTAssertFalse(String(describing: report).contains("secret"))
        XCTAssertFalse(String(describing: report).contains("private"))
    }

    func testMetadataMissingMalformedAndUnsupportedHostAreDifferent() throws {
        let url = try fixture().appendingPathComponent("Example.zip")
        try Data([0x50, 0x4b, 0x03, 0x04]).write(to: url)
        var report = try QuickLookDownloadSummary.inspect(url)
        XCTAssertEqual(report.provenance.sourceStatus, .notRecorded)
        XCTAssertEqual(report.provenance.quarantineStatus, .notRecorded)
        let bad = Data("invalid plist".utf8)
        XCTAssertEqual(bad.withUnsafeBytes { setxattr(url.path, "com.apple.metadata:kMDItemWhereFroms",
            $0.baseAddress, $0.count, 0, 0) }, 0)
        report = try QuickLookDownloadSummary.inspect(url)
        XCTAssertEqual(report.provenance.sourceStatus, .unavailable)
        XCTAssertTrue(report.provenance.hosts.isEmpty)
        let unsupported = try PropertyListSerialization.data(fromPropertyList: ["file:///private/path"], format: .binary, options: 0)
        XCTAssertEqual(unsupported.withUnsafeBytes { setxattr(url.path, "com.apple.metadata:kMDItemWhereFroms",
            $0.baseAddress, $0.count, 0, 0) }, 0)
        report = try QuickLookDownloadSummary.inspect(url)
        XCTAssertEqual(report.provenance.sourceStatus, .recorded)
        XCTAssertTrue(report.provenance.hosts.isEmpty)
        let malformedDate = Data("0081;fake;private".utf8)
        XCTAssertEqual(malformedDate.withUnsafeBytes { setxattr(url.path,"com.apple.quarantine",
            $0.baseAddress,$0.count,0,0) },0)
        report = try QuickLookDownloadSummary.inspect(url)
        XCTAssertEqual(report.provenance.quarantineStatus,.recorded)
        XCTAssertNil(report.provenance.recordedQuarantineDate)
    }

    func testSelectionEpochRejectsStaleDuplicateAndDismissedResults() {
        var epoch = QuickLookRequestEpoch()
        let first = epoch.begin()
        let second = epoch.begin()
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(epoch.finish(first))
        XCTAssertTrue(epoch.finish(second))
        XCTAssertFalse(epoch.finish(second))
        let dismissed = epoch.begin()
        epoch.invalidate()
        XCTAssertFalse(epoch.finish(dismissed))
        let next = epoch.begin()
        XCTAssertFalse(epoch.finish(dismissed))
        XCTAssertTrue(epoch.finish(next))
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
}
