import CryptoKit
import Foundation
import Darwin
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class ExactFileFingerprintTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = root.appendingPathComponent("Example.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return app
    }
    private func subject(_ root: URL, _ relative: String, kind: AnatomyNode.Kind = .file) throws -> ExactFileFingerprint.Subject {
        let node = AnatomyNode(id: relative, url: root.appendingPathComponent(relative), kind: kind,
                               bytes: 0, architectures: [], children: nil)
        return try XCTUnwrap(ExactFileFingerprint.Subject.installed(selected: root, reportRoot: root, node: node, inspectionDate: Date()))
    }

    func testExactBytesAndHashOnlyURLThenRetiredOnReplacement() throws {
        let root = try fixture()
        let scope = try subject(root, "Contents/Example", kind: .executable)
        let data = Data("fictional exact binary".utf8)
        try data.write(to: scope.file)
        let result = try ExactFileFingerprint.compute(scope)
        XCTAssertEqual(result.sha256, SHA256.hash(data: data).map { String(format:"%02x",$0) }.joined())
        XCTAssertEqual(result.bytes, Int64(data.count))
        XCTAssertEqual(result.virusTotalURL?.absoluteString, "https://www.virustotal.com/gui/file/" + result.sha256)
        XCTAssertTrue(ExactFileFingerprint.isCurrent(result, subject: scope))
        XCTAssertFalse(ExactFileFingerprint.isCurrent(result, subject: try subject(root, "Contents/Example")))
        let old = scope.file.deletingLastPathComponent().appendingPathComponent("old")
        try FileManager.default.moveItem(at: scope.file, to: old)
        try data.write(to: scope.file)
        XCTAssertFalse(ExactFileFingerprint.isCurrent(result, subject: scope))
    }

    func testNoDirectorySymbolicLinkTraversalOrOversizedFile() throws {
        let root = try fixture()
        let data = Data("fixture".utf8)
        let path = root.appendingPathComponent("Contents/file")
        try data.write(to: path)
        XCTAssertThrowsError(try ExactFileFingerprint.compute(subject(root, "Contents/file"), maximumBytes: 2))
        XCTAssertThrowsError(try ExactFileFingerprint.compute(subject(root, "Contents")))
        let link = root.appendingPathComponent("Contents/link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: path)
        XCTAssertThrowsError(try ExactFileFingerprint.compute(subject(root, "Contents/link")))
        let alias = root.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root.appendingPathComponent("Contents"))
        XCTAssertThrowsError(try ExactFileFingerprint.compute(subject(root, "Alias/file")))
        let fake = root.appendingPathComponent("Contents/fifo")
        XCTAssertEqual(mkfifo(fake.path, 0o600), 0)
        XCTAssertThrowsError(try ExactFileFingerprint.compute(subject(root, "Contents/fifo")))
        let hard = root.appendingPathComponent("Contents/hardlink")
        XCTAssertEqual(linkat(AT_FDCWD, path.path, AT_FDCWD, hard.path, 0), 0)
        XCTAssertThrowsError(try ExactFileFingerprint.compute(subject(root, "Contents/hardlink")))
        XCTAssertThrowsError(try ExactFileFingerprint.compute(subject(root, "Contents/file")))
    }

    func testOnlyMatchingInstalledRootAndActualFileKind() throws {
        let root = try fixture()
        let node = AnatomyNode(id: "Contents/file", url: root.appendingPathComponent("Contents/file"),
                               kind: .file, bytes: 0, architectures: [], children: nil)
        let directory = AnatomyNode(id: "Contents", url: root.appendingPathComponent("Contents"),
                                    kind: .directory, bytes: 0, architectures: [], children: [])
        let now = Date()
        XCTAssertNil(ExactFileFingerprint.Subject.installed(selected: nil, reportRoot: root, node: node, inspectionDate: now))
        XCTAssertNil(ExactFileFingerprint.Subject.installed(selected: root, reportRoot: root.appendingPathComponent("Other.app"), node: node, inspectionDate: now))
        XCTAssertNil(ExactFileFingerprint.Subject.installed(selected: root, reportRoot: root, node: directory, inspectionDate: now))
        let outside = AnatomyNode(id:"Contents/file",url:root.deletingLastPathComponent().appendingPathComponent("file"),
                                  kind:.file,bytes:0,architectures:[],children:nil)
        XCTAssertNil(ExactFileFingerprint.Subject.installed(selected: root, reportRoot: root, node: outside, inspectionDate: now))
    }
    func testLookupConsentBindsExactReceiptAndIsOneUse() throws {
        let root = try fixture()
        let scope = try subject(root, "Contents/file")
        try Data("fixture".utf8).write(to: scope.file)
        let first = try ExactFileFingerprint.compute(scope)
        let second = try ExactFileFingerprint.compute(scope)
        var consent = ExactFileFingerprint.LookupConsent()
        let review = try XCTUnwrap(consent.prepare(first, currentSubject: scope))
        XCTAssertNil(consent.consume(review, currentReceipt: second, currentSubject: scope))
        XCTAssertEqual(consent.consume(review, currentReceipt: first, currentSubject: scope), first.virusTotalURL)
        XCTAssertNil(consent.consume(review, currentReceipt: first, currentSubject: scope))
        let superseded = try XCTUnwrap(consent.prepare(first, currentSubject: scope))
        let newest = try XCTUnwrap(consent.prepare(second, currentSubject: scope))
        XCTAssertNil(consent.consume(superseded, currentReceipt: first, currentSubject: scope))
        consent.invalidate()
        XCTAssertNil(consent.consume(newest, currentReceipt: second, currentSubject: scope))
    }

    @MainActor
    func testPrecancelledHashCannotProduceReceipt() async throws {
        let root = try fixture()
        let scope = try subject(root, "Contents/file")
        try Data("fixture".utf8).write(to: scope.file)
        let refused = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try ExactFileFingerprint.compute(scope); return false }
            catch is CancellationError { return true }
            catch { return false }
        }.value
        XCTAssertTrue(refused)
    }

}
