import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class MetadataPathTests: XCTestCase {
    func testFrameworkMetadataAndExternalLinkBoundary() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let framework = root.appendingPathComponent("Fixture.framework")
        let version = framework.appendingPathComponent("Versions/A/Resources")
        try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "test.framework"], format: .binary, options: 0)
        try data.write(to: version.appendingPathComponent("Info.plist"))
        try FileManager.default.createSymbolicLink(at: framework.appendingPathComponent("Resources"), withDestinationURL: version)
        XCTAssertEqual(try BundleMetadata.read(at: framework).identifier, "test.framework")
        let app = root.appendingPathComponent("Outside.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("outside.plist")
        try data.write(to: outside)
        try FileManager.default.createSymbolicLink(at: app.appendingPathComponent("Contents/Info.plist"), withDestinationURL: outside)
        XCTAssertThrowsError(try BundleMetadata.read(at: app))
    }
}
