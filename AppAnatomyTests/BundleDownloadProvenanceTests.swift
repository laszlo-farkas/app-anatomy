import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class BundleDownloadProvenanceTests: XCTestCase {
    private func propertyList(_ values: [String]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
    }
    private func fixture() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("Example.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: false)
        return app
    }
    private func attribute(_ name: String, _ bytes: Data, on url: URL) throws {
        let result = bytes.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, bytes.count, 0, XATTR_NOFOLLOW) }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    func testHostOnlyAndDeduplication() throws {
        let data = try propertyList(["https://name:secret@Example.COM/private/path?token=key#fragment",
                                     "http://example.com/other", "file:///Users/example/private",
                                     "javascript:alert(1)", "https://downloads.example.net/archive"])
        XCTAssertEqual(BundleDownloadProvenance.parseHosts(data), ["example.com", "downloads.example.net"])
    }
    func testCorruptAndOversizedMetadataAreUnavailable() {
        XCTAssertNil(BundleDownloadProvenance.parseHosts(Data("not a plist".utf8)))
        XCTAssertNil(BundleDownloadProvenance.parseHosts(Data(repeating: 0, count: 16_385)))
    }
    func testQuarantineTimestampIsOnlyARecordedHint() {
        let data = Data("0081;65000000;Example Browser;private-identifier".utf8)
        XCTAssertEqual(BundleDownloadProvenance.parseQuarantineDate(data),
                       Date(timeIntervalSince1970: Double(0x65000000)))
        for raw in ["0081;;Browser", "0081;0x123;Browser", "0081;FFFFFFFFFFFFFFFF;Browser", "broken"] {
            XCTAssertNil(BundleDownloadProvenance.parseQuarantineDate(Data(raw.utf8)))
        }
    }
    func testDescriptorReadsRootOnlyAndDoesNotMutate() throws {
        let app = try fixture()
        let source = try propertyList(["https://example.com/private?secret=1"])
        let quarantine = Data("0081;65000000;Example;private".utf8)
        try attribute("com.apple.metadata:kMDItemWhereFroms", source, on: app)
        try attribute("com.apple.quarantine", quarantine, on: app)
        let result = BundleDownloadProvenance.inspect(app)
        XCTAssertEqual(result.sourceStatus, .recorded)
        XCTAssertEqual(result.hosts, ["example.com"])
        XCTAssertEqual(result.quarantineStatus, .recorded)
        XCTAssertNotNil(result.recordedQuarantineDate)
        XCTAssertEqual(BundleDownloadProvenance.inspect(app), result)
        let alias = app.deletingLastPathComponent().appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: app)
        XCTAssertEqual(BundleDownloadProvenance.inspect(alias), .unavailable)
    }
    func testInstalledPresentationRequiresExactSubjectAndNeverArchive() throws {
        let real = try fixture()
        let other = real.deletingLastPathComponent().appendingPathComponent("Replacement.app")
        let archived = URL(string: "app-anatomy-archive:///Example.app")!
        let now = Date()
        typealias Subject = BundleDownloadProvenance.Subject
        XCTAssertEqual(Subject.installed(real, report: real, analysis: real, downloaded: false, inspectionDate: now)?.url, real)
        XCTAssertNil(Subject.installed(real, report: real, analysis: real, downloaded: true, inspectionDate: now))
        XCTAssertNil(Subject.installed(nil, report: real, analysis: real, downloaded: false, inspectionDate: now))
        XCTAssertNil(Subject.installed(real, report: other, analysis: real, downloaded: false, inspectionDate: now))
        XCTAssertNil(Subject.installed(real, report: real, analysis: other, downloaded: false, inspectionDate: now))
        XCTAssertNil(Subject.installed(archived, report: archived, analysis: archived, downloaded: false, inspectionDate: now))
        XCTAssertNotEqual(Subject.installed(real, report: real, analysis: real, downloaded: false, inspectionDate: now),
                          Subject.installed(real, report: real, analysis: real, downloaded: false, inspectionDate: now.addingTimeInterval(1)))
    }

    func testMissingAndMalformedAreDifferent() throws {
        let app = try fixture()
        let result = BundleDownloadProvenance.inspect(app)
        XCTAssertEqual(result.sourceStatus, .notRecorded)
        XCTAssertEqual(result.quarantineStatus, .notRecorded)
        try attribute("com.apple.metadata:kMDItemWhereFroms", Data("bad".utf8), on: app)
        XCTAssertEqual(BundleDownloadProvenance.inspect(app).sourceStatus, .unavailable)
        XCTAssertEqual(BundleDownloadProvenance.inspect(app).hosts, [])
    }
}
