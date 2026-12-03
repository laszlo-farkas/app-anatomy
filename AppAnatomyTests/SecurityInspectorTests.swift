import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class SecurityInspectorTests: XCTestCase {
    func testEntitlementTypesArePreserved() throws {
        XCTAssertEqual(PlistValue(true), .boolean(true))
        XCTAssertEqual(PlistValue(1), .number("1"))
        XCTAssertEqual(CodeSignature.booleanEvidence(PlistValue(1)), .unknown)
        XCTAssertEqual(CodeSignature.booleanEvidence(.boolean(false)), .no)
        XCTAssertEqual(CodeSignature.booleanEvidence(.boolean(true)), .yes)
        XCTAssertEqual(PlistValue(["groups": ["example"], "enabled": true]), .dictionary(["groups": .array([.string("example")]), "enabled": .boolean(true)]))
    }

    func testMissingCodeDoesNotClaimSecurity() throws {
        let report = try SecurityInspector().inspect(at: URL(fileURLWithPath: "/nonexistent/\(UUID()).app"))
        XCTAssertEqual(report.presence, .unknown)
        XCTAssertEqual(report.validation, .notChecked)
        XCTAssertEqual(report.sandbox, .unknown)
        XCTAssertEqual(report.hardenedRuntime, .unknown)
        XCTAssertEqual(report.notarization, .unknown)
        XCTAssertEqual(report.distribution, .unknown)
        XCTAssertNotNil(report.issue)
    }

    /// Apple system code and App Store code carry no ticket; that is not a failed check.
    func testDistributionSeparatesAbsentTicketFromUnansweredQuestion() {
        XCTAssertEqual(CodeSignature.Distribution.notarized.evidence, .yes)
        XCTAssertEqual(CodeSignature.Distribution.notNotarized.evidence, .no)
        XCTAssertEqual(CodeSignature.Distribution.appleSystem.evidence, .unknown)
        XCTAssertEqual(CodeSignature.Distribution.appStore.evidence, .unknown)
        XCTAssertEqual(CodeSignature.Distribution.unknown.evidence, .unknown)
        for distribution in [CodeSignature.Distribution.notarized, .appStore, .appleSystem, .notNotarized, .unknown] {
            XCTAssertFalse(distribution.explanation.isEmpty, "Every distribution state must explain itself.")
        }
    }
    func testSignedFixtureAndTamperedResource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = root.appendingPathComponent("Fixture.app")
        let executable = app.appendingPathComponent("Contents/MacOS/Fixture")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("fixture.c")
        try Data("int main(void) { return 0; }".utf8).write(to: source)
        func run(_ path: String, _ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            // XCTest injects loader paths for its host; those must not leak into compiler tools.
            process.environment = ProcessInfo.processInfo.environment.filter {
                !$0.key.hasPrefix("DYLD_") && $0.key != "SDKROOT" && $0.key != "TOOLCHAINS"
            }
            let pipe = Pipe()
            process.standardError = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw NSError(domain: "FixtureTool", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: String(decoding: output, as: UTF8.self)])
            }
        }
        try run("/usr/bin/xcrun", ["--sdk", "macosx", "clang", source.path, "-o", executable.path])
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "test.signature", "CFBundleExecutable": "Fixture", "CFBundlePackageType": "APPL"], format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let entitlementFile = root.appendingPathComponent("entitlements.plist")
        try PropertyListSerialization.data(fromPropertyList: ["com.apple.security.app-sandbox": true, "com.apple.security.network.client": true], format: .xml, options: 0).write(to: entitlementFile)
        let resource = app.appendingPathComponent("Contents/Resources/resource.txt")
        try FileManager.default.createDirectory(at: resource.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("original".utf8).write(to: resource)
        try run("/usr/bin/codesign", ["--force", "--sign", "-", "--options", "runtime", "--entitlements", entitlementFile.path, app.path])
        let signed = try SecurityInspector().inspect(at: app)
        XCTAssertEqual(signed.presence, .adHoc)
        // A locally signed bundle has no notarization ticket, and saying so is not a guess.
        XCTAssertEqual(signed.distribution, .notNotarized)
        XCTAssertEqual(signed.notarization, .no)
        XCTAssertEqual(signed.validation, .passed, signed.issue ?? "")
        XCTAssertEqual(signed.sandbox, .yes)
        XCTAssertEqual(signed.hardenedRuntime, .yes)
        XCTAssertEqual(signed.entitlements.count, 2)
        XCTAssertNotNil(signed.rawEntitlements)
        try Data("modified".utf8).write(to: resource)
        let modified = try SecurityInspector().inspect(at: app)
        XCTAssertEqual(modified.presence, .adHoc)
        XCTAssertEqual(modified.validation, .failed)
        try run("/usr/bin/codesign", ["--remove-signature", executable.path])
        let unsigned = try SecurityInspector().inspect(at: app)
        XCTAssertEqual(unsigned.presence, .unsigned)
        XCTAssertEqual(unsigned.validation, .notChecked)
    }

}
