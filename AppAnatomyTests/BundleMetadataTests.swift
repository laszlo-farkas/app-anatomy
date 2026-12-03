import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class BundleMetadataTests: XCTestCase {
    func testXMLAndBinaryDeclarations() throws {
        let info: [String: Any] = [
            "CFBundleIdentifier": "test.fixture", "CFBundleName": "Fixture",
            "CFBundleDisplayName": "Fixture App", "CFBundleShortVersionString": "1.2",
            "CFBundleVersion": "3", "LSMinimumSystemVersion": "26.0",
            "CFBundleExecutable": "Fixture", "LSApplicationCategoryType": "public.app-category.utilities",
            "NSHumanReadableCopyright": "Example",
            "CFBundleURLTypes": [["CFBundleURLName": "Link", "CFBundleTypeRole": "Viewer", "CFBundleURLSchemes": ["fixture", "fixture-secure"]]],
            "CFBundleDocumentTypes": [["CFBundleTypeName": "Text", "CFBundleTypeRole": "Editor", "LSItemContentTypes": ["public.text"], "CFBundleTypeExtensions": ["txt"]]],
            "NSCameraUsageDescription": "Scan a code", "NSMicrophoneUsageDescription": "",
            "UnrelatedUsageDescription": "Ignore"
        ]
        for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            let metadata = try BundleMetadata.parse(PropertyListSerialization.data(fromPropertyList: info, format: format, options: 0))
            XCTAssertEqual(metadata.identifier, "test.fixture")
            XCTAssertEqual(metadata.displayName, "Fixture App")
            XCTAssertEqual(metadata.minimumSystemVersion, "26.0")
            XCTAssertEqual(metadata.urlTypes.first?.schemes, ["fixture", "fixture-secure"])
            XCTAssertEqual(metadata.documentTypes.first?.contentTypes, ["public.text"])
            XCTAssertEqual(metadata.documentTypes.first?.extensions, ["txt"])
            XCTAssertEqual(metadata.privacyDeclarations.map(\.key), ["NSCameraUsageDescription", "NSMicrophoneUsageDescription"])
            XCTAssertEqual(metadata.privacyDeclarations.last?.explanation, "")
        }
    }

    func testUnexpectedTypesDoNotInventValues() throws {
        let info: [String: Any] = ["CFBundleIdentifier": 12, "NSCameraUsageDescription": true,
            "CFBundleURLTypes": [false, ["CFBundleURLSchemes": ["valid", 42]]],
            "CFBundleDocumentTypes": "invalid"]
        let metadata = try BundleMetadata.parse(PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0))
        XCTAssertNil(metadata.identifier)
        XCTAssertEqual(metadata.urlTypes.first?.schemes, ["valid"])
        XCTAssertTrue(metadata.documentTypes.isEmpty)
        XCTAssertTrue(metadata.privacyDeclarations.isEmpty)
        XCTAssertThrowsError(try BundleMetadata.parse(Data("broken".utf8)))
        let array = try PropertyListSerialization.data(fromPropertyList: ["invalid root"], format: .binary, options: 0)
        XCTAssertThrowsError(try BundleMetadata.parse(array))
    }

    func testMetadataFailurePreservesTreeAndRefreshReadsChangedPlist() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".app")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = try AnatomyEngine().inspect(at: root)
        XCTAssertNil(missing.metadata)
        XCTAssertNotNil(missing.metadataIssue)
        XCTAssertNotNil(missing.root.children)
        let plist = root.appendingPathComponent("Contents/Info.plist")
        for name in ["First", "Updated"] {
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": name], format: .binary, options: 0).write(to: plist)
            let report = try AnatomyEngine().inspect(at: root)
            XCTAssertEqual(report.metadata?.name, name)
            XCTAssertNil(report.metadataIssue)
        }
        try Data("corrupt".utf8).write(to: plist)
        XCTAssertNotNil(try AnatomyEngine().inspect(at: root).metadataIssue)
    }
}
