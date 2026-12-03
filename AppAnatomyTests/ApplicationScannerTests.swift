import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class ApplicationScannerTests: XCTestCase, @unchecked Sendable {
    func testDiscoveryDeduplicatesAndSkipsNestedApplications() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Tools/Test.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/Helpers/Nested.app"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleDisplayName": "Test Display", "CFBundleIdentifier": "test.discovery"], format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let scanner = ApplicationScanner()
        let result = try await scanner.scan(roots: [root, root])
        XCTAssertEqual(result.applications.count, 1)
        XCTAssertEqual(result.applications.first?.name, "Test Display")
        XCTAssertNil(result.applications.first?.sizeInBytes)
        let imported = try await scanner.application(at: app)
        XCTAssertEqual(imported.id, result.applications.first?.id)
    }

    func testHiddenApplicationLinkIsDiscovered() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications")
        let target = root.appendingPathComponent("System/Fixture.app")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        var link = apps.appendingPathComponent("Fixture.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        var values = URLResourceValues()
        values.isHidden = true
        try link.setResourceValues(values)
        let scanner = ApplicationScanner()
        let result = try await scanner.scan(roots: [apps])
        XCTAssertEqual(result.applications.count, 1)
        XCTAssertTrue(result.issues.isEmpty)
    }

    func testImportValidationAndDamagedBundle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Damaged.APP")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let scanner = ApplicationScanner()
        let imported = try await scanner.application(at: app)
        XCTAssertEqual(imported.name, "Damaged")
        XCTAssertNil(imported.bundleIdentifier)
        for url in [root, URL(string: "https://example.com/Fake.app")!, root.appendingPathComponent("Missing.app")] {
            do { _ = try await scanner.application(at: url); XCTFail("Expected invalid import") }
            catch { }
        }
        let file = root.appendingPathComponent("File.app")
        try Data().write(to: file)
        do { _ = try await scanner.application(at: file); XCTFail("Expected directory") } catch { }
    }
}
