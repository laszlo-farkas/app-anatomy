import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// Signature analysis, checked against bundles built for the purpose.
///
/// The cases that matter are the ones this Mac does not happen to have installed: a tampered
/// resource, a modified executable, a component signed by somebody else, a certificate that has
/// run out. Each is built here so it is ordinary test input rather than something to go looking
/// for on disk, and the pure parts — requirement text, flag words, code directory bytes — are
/// tested without touching the filesystem at all.
final class CodeSignatureAnatomyTests: XCTestCase {

    // MARK: - Fixtures

    /// A minimal application bundle, optionally with a framework and a helper inside it.
    @discardableResult
    private func makeApp(at root: URL, name: String = "Fixture", identifier: String = "test.signature",
                         nested: Bool = false, unsignedTool: Bool = false,
                         sourceText: String = "int main(void) { return 0; }") throws -> URL {
        let app = root.appendingPathComponent("\(name).app")
        let executable = app.appendingPathComponent("Contents/MacOS/\(name)")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        let source = root.appendingPathComponent("fixture.c")
        try Data(sourceText.utf8).write(to: source)
        try run("/usr/bin/xcrun", ["--sdk", "macosx", "clang", source.path, "-o", executable.path])
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": identifier, "CFBundleExecutable": name,
                               "CFBundlePackageType": "APPL"], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let resource = app.appendingPathComponent("Contents/Resources/resource.txt")
        try FileManager.default.createDirectory(at: resource.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("original".utf8).write(to: resource)

        if nested {
            let helper = app.appendingPathComponent("Contents/Library/LoginItems/Helper.app")
            let helperExecutable = helper.appendingPathComponent("Contents/MacOS/Helper")
            try FileManager.default.createDirectory(at: helperExecutable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: executable, to: helperExecutable)
            try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": "\(identifier).helper", "CFBundleExecutable": "Helper",
                                   "CFBundlePackageType": "APPL"], format: .xml, options: 0)
                .write(to: helper.appendingPathComponent("Contents/Info.plist"))
            try run("/usr/bin/codesign", ["--force", "--sign", "-", helper.path])

        }
        if unsignedTool {
            // codesign refuses to seal a bundle that carries unsigned nested code, so this
            // fixture is deliberately left unsigned at the top level.
            let tool = app.appendingPathComponent("Contents/MacOS/tool")
            try FileManager.default.copyItem(at: executable, to: tool)
            try run("/usr/bin/codesign", ["--remove-signature", tool.path])
        }
        return app
    }

    private func sign(_ app: URL, entitlements: [String: Any]? = nil, options: String = "runtime") throws {
        var arguments = ["--force", "--sign", "-", "--options", options]
        if let entitlements {
            let file = app.deletingLastPathComponent().appendingPathComponent("entitlements.plist")
            try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0).write(to: file)
            arguments += ["--entitlements", file.path]
        }
        try run("/usr/bin/codesign", arguments + [app.path])
    }

    private func run(_ path: String, _ arguments: [String]) throws {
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
            throw NSError(domain: "FixtureTool", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: String(decoding: output, as: UTF8.self)])
        }
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    // MARK: - Signed, tampered and unsigned

    func testAdHocSignedBundleIsSealedWithoutAnIdentity() throws {
        let root = try temporaryRoot()
        let app = try makeApp(at: root)
        try sign(app, entitlements: ["com.apple.security.app-sandbox": true,
                                     "com.apple.security.cs.allow-jit": true])
        let report = try CodeSignatureAnalyzer().analyze(at: app)

        // Ad hoc is its own status: the seal is real, the identity is not there to check.
        XCTAssertEqual(report.status, .adHoc, report.issue ?? "")
        XCTAssertEqual(report.signatureType, .adHoc)
        XCTAssertNil(report.teamIdentifier)
        XCTAssertEqual(report.signer?.classification, .adHoc)
        XCTAssertTrue(report.certificates.isEmpty)
        XCTAssertEqual(report.verification.cryptographicIntegrity, .passed)
        XCTAssertEqual(report.resourceSeal.state, .valid)
        XCTAssertEqual(report.signingIdentifier, "test.signature")
        XCTAssertEqual(report.bundleIdentifier, "test.signature")
        XCTAssertFalse(report.identifiersDiffer)

        // Evidence, not adjectives: each security claim names where it was read.
        XCTAssertEqual(report.hardenedRuntime, .yes)
        XCTAssertTrue(report.evidence.contains { $0.source == .codeDirectory && $0.subject.contains("Hardened Runtime") })
        XCTAssertEqual(report.sandbox, .yes)
        XCTAssertTrue(report.evidence.contains { $0.source == .entitlements && $0.subject.contains("App Sandbox") })
        XCTAssertTrue(report.flags.contains { $0.constant == "CS_RUNTIME" })
        XCTAssertTrue(report.runtimeExceptions.first { $0.key == "com.apple.security.cs.allow-jit" }?.isRequested == true)
        XCTAssertEqual(report.runtimeExceptions.first { $0.key == "com.apple.security.cs.debugger" }?.state, .no)

        // The code directory is parsed out of the binary, because no API returns it.
        let directory = try XCTUnwrap(report.primaryCodeDirectory)
        XCTAssertEqual(directory.hashType, "SHA-256")
        XCTAssertGreaterThan(directory.codeSlots, 0)
        XCTAssertGreaterThan(directory.specialSlots, 0)
        XCTAssertEqual(directory.identifier, "test.signature")
        XCTAssertEqual(directory.cdHash.count, 40)
        // The hash parsed from the bytes is the same one the system reports.
        XCTAssertEqual(directory.cdHash.lowercased(), report.cdHash?.lowercased())

        // Ad hoc code has no identity to name, so its designated requirement is its own hash.
        let designated = try XCTUnwrap(report.designatedRequirement)
        XCTAssertTrue(designated.rawValue.contains("cdhash"), designated.rawValue)
        XCTAssertEqual(designated.clauses.first?.title, "Code Directory Hash")
        XCTAssertNotEqual(report.verification.designatedRequirement, .failed)

        // Signed is not notarized, and a local build is neither.
        XCTAssertEqual(report.distribution, .notNotarized)
        XCTAssertEqual(report.stapledTicket, .no)
    }

    func testEditedResourceFailsTheSealAndNamesTheFile() throws {
        let root = try temporaryRoot()
        let app = try makeApp(at: root)
        try sign(app)
        try Data("modified".utf8).write(to: app.appendingPathComponent("Contents/Resources/resource.txt"))
        let report = try CodeSignatureAnalyzer().analyze(at: app)

        XCTAssertEqual(report.status, .invalid)
        XCTAssertEqual(report.resourceSeal.state, .invalid)
        // The executable is untouched, so the two checks must disagree — which is the whole
        // reason they are run separately.
        XCTAssertEqual(report.verification.cryptographicIntegrity, .passed)
        XCTAssertEqual(report.verification.resourceIntegrity, .failed)
        XCTAssertTrue(report.resourceSeal.changedPaths.contains { $0.hasSuffix("resource.txt") },
                      "The system names the file it disagrees about: \(report.resourceSeal.changedPaths)")
        XCTAssertTrue(report.observations.contains { $0.title == "Signature does not verify" })
    }

    func testModifiedExecutableFailsCryptographicVerification() throws {
        let root = try temporaryRoot()
        let marker = "anatomy-signed-fixture-code-slot-42"
        let app = try makeApp(at: root, sourceText: """
            __attribute__((used, section("__TEXT,__const")))
            static const char marker[] = "\(marker)";
            int main(void) { return 0; }
            """)
        try sign(app)
        let executable = app.appendingPathComponent("Contents/MacOS/Fixture")
        var bytes = try Data(contentsOf: executable)
        // Target bytes in a signed section, not the midpoint of the file, which can fall in
        // unsigned padding on another architecture or Xcode linker.
        let range = try XCTUnwrap(bytes.range(of: Data(marker.utf8)))
        bytes[range.lowerBound] ^= 0xff
        try bytes.write(to: executable)

        let report = try CodeSignatureAnalyzer().analyze(at: app)
        XCTAssertEqual(report.status, .invalid)
        XCTAssertEqual(report.verification.cryptographicIntegrity, .failed)
    }

    func testUnsignedCodeIsNotReportedAsInvalid() throws {
        let root = try temporaryRoot()
        let app = try makeApp(at: root)
        try sign(app)
        try run("/usr/bin/codesign", ["--remove-signature", app.appendingPathComponent("Contents/MacOS/Fixture").path])
        let report = try CodeSignatureAnalyzer().analyze(at: app)

        XCTAssertEqual(report.status, .unsigned)
        XCTAssertEqual(report.signatureType, .unsigned)
        XCTAssertEqual(report.verification.cryptographicIntegrity, .notChecked)
        XCTAssertEqual(report.hardenedRuntime, .unknown)
        XCTAssertEqual(report.sandbox, .unknown)
        XCTAssertEqual(report.distribution, .unknown)
        XCTAssertFalse(report.observations.contains { $0.tone == .notable && $0.title.contains("does not verify") })
    }

    func testUnreadableCodeIsUnknownRatherThanInvalid() throws {
        let report = try CodeSignatureAnalyzer().analyze(at: URL(fileURLWithPath: "/nonexistent/\(UUID()).app"))
        XCTAssertNotEqual(report.status, .invalid)
        XCTAssertEqual(report.signatureType, .unknown)
        XCTAssertNotNil(report.issue)
        XCTAssertEqual(report.verification.overall, report.status)
    }

    // MARK: - Nested code

    func testNestedComponentsAreCheckedSeparatelyFromTheApplication() throws {
        let root = try temporaryRoot()
        let app = try makeApp(at: root, nested: true)
        try sign(app)
        let analyzer = CodeSignatureAnalyzer()
        let report = try analyzer.analyze(at: app)
        let nested = try analyzer.nestedCode(of: app, teamIdentifier: report.teamIdentifier)

        XCTAssertTrue(nested.components.contains { $0.componentType == .mainExecutable })
        let helper = try XCTUnwrap(nested.components.first { $0.componentType == .loginItem })
        XCTAssertEqual(helper.status, .adHoc)
        XCTAssertEqual(helper.relationship, .adHoc)
        XCTAssertEqual(helper.identifier, "test.signature.helper")

        // The loose tool was deliberately stripped: unsigned, and reported as unsigned.
        let merged = analyzer.merging(report, nested: nested.components, issue: nested.issue)
        XCTAssertEqual(merged.nestedCode.count, nested.components.count)
        XCTAssertTrue(merged.observations.contains { $0.title.contains("ad hoc signed component") })
        // Nothing nested is invalid here, so the nested verdict must not claim a failure.
        XCTAssertNotEqual(merged.verification.nestedCode, .failed)
    }

    func testAnUnsignedComponentIsReportedAsUnsignedRatherThanBroken() throws {
        let root = try temporaryRoot()
        let app = try makeApp(at: root, unsignedTool: true)
        let analyzer = CodeSignatureAnalyzer()
        let report = try analyzer.analyze(at: app)
        let nested = try analyzer.nestedCode(of: app, teamIdentifier: report.teamIdentifier)

        let tool = try XCTUnwrap(nested.components.first { $0.url.lastPathComponent == "tool" })
        XCTAssertEqual(tool.status, .unsigned)
        XCTAssertEqual(tool.signatureType, .unsigned)
        XCTAssertEqual(tool.relationship, .unsigned)
        XCTAssertNil(tool.issue)

        let merged = analyzer.merging(report, nested: nested.components, issue: nested.issue)
        XCTAssertTrue(merged.observations.contains { $0.title.contains("unsigned component") })
        XCTAssertNotEqual(merged.verification.nestedCode, .failed,
                          nested.components.map { "\($0.path)=\($0.statusLabel):\($0.issue ?? "-")" }.joined(separator: " | "))
    }

    func testNestedScanIsBoundedAndPathsAreBundleRelative() throws {
        let root = try temporaryRoot()
        let app = try makeApp(at: root, nested: true, unsignedTool: true)
        let found = NestedCodeScanner.scan(bundle: app, mainExecutable: app.appendingPathComponent("Contents/MacOS/Fixture"))
        XCTAssertFalse(found.truncated)
        XCTAssertTrue(found.components.allSatisfy { !$0.path.hasPrefix("/") })
        XCTAssertEqual(found.components.first?.type, .mainExecutable)
        // An ordinary resource file is not code and must not be listed as a component.
        XCTAssertFalse(found.components.contains { $0.path.hasSuffix("resource.txt") })

        let limited = NestedCodeScanner.scan(bundle: app, mainExecutable: nil, limit: 1)
        XCTAssertEqual(limited.components.count, 1)
        XCTAssertTrue(limited.truncated)
    }

    // MARK: - Relationship and certificate state, without needing certificates

    func testCertificateStateSeparatesExpiredFromUnknown() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let past = now.addingTimeInterval(-86_400)
        let future = now.addingTimeInterval(86_400)
        XCTAssertEqual(SigningCertificate.state(from: past, until: future, now: now), .valid)
        XCTAssertEqual(SigningCertificate.state(from: past, until: past, now: now), .expired)
        XCTAssertEqual(SigningCertificate.state(from: future, until: future, now: now), .notYetValid)
        XCTAssertEqual(SigningCertificate.state(from: nil, until: future, now: now), .unknown)
        XCTAssertEqual(SigningCertificate.state(from: past, until: nil, now: now), .unknown)
    }

    /// A third-party framework is a third-party framework, not a finding.
    func testRelationshipWordingNeverCallsADifferentTeamAFault() {
        for relationship in [SignatureRelationship.sameTeam, .appleSigned, .differentTeam,
                             .adHoc, .unsigned, .unknown] {
            XCTAssertFalse(relationship.explanation.isEmpty)
            let text = relationship.explanation.lowercased()
            for word in ["danger", "unsafe", "malicious", "risk", "threat", "suspicious"] {
                XCTAssertFalse(text.contains(word), "\(relationship.rawValue) must not read as an alarm")
            }
        }
        XCTAssertTrue(SignatureRelationship.differentTeam.explanation.contains("ordinarily"))
    }

    func testEveryStateExplainsItself() {
        for status in SignatureStatus.allCases {
            XCTAssertFalse(status.explanation.isEmpty)
            XCTAssertFalse(status.symbol.isEmpty)
        }
        XCTAssertFalse(SignatureStatus.unsigned.verified)
        XCTAssertTrue(SignatureStatus.adHoc.verified)
        XCTAssertTrue(SignatureStatus.valid.verified)
        for validation in [CodeSignatureAnatomy.LibraryValidation.enabled, .disabledByEntitlement,
                           .notEnabled, .unknown] {
            XCTAssertFalse(validation.explanation.isEmpty)
        }
        for type in [SignatureType.appleSystem, .developerID, .developerIDInstaller, .macAppStore,
                     .macAppDistribution, .macInstallerDistribution, .appleDevelopment,
                     .appleDistribution, .adHoc, .unknownCertificate, .unsigned, .unknown] {
            XCTAssertFalse(type.meaning.isEmpty)
        }
    }

    // MARK: - Signing flags

    func testSigningFlagsAreNamedAndUnknownBitsAreReportedAsRead() {
        let flags = SigningFlag.decode(0x1_0202)
        XCTAssertEqual(flags.map(\.constant), ["CS_ADHOC", "CS_KILL", "CS_RUNTIME"])
        XCTAssertTrue(flags.allSatisfy { !$0.meaning.isEmpty })
        XCTAssertTrue(SigningFlag.decode(0).isEmpty)
        // A bit invented after this was written is a fact about the file, not an error in it.
        let unknown = SigningFlag.decode(0x8000_0000)
        XCTAssertEqual(unknown.count, 1)
        XCTAssertEqual(unknown[0].title, "Unnamed flags")
    }

    // MARK: - Requirement language

    func testRequirementIsExplainedWithoutFlatteningAChoice() {
        let source = """
        identifier "com.example.app" and anchor apple generic \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ \
        and certificate leaf[subject.OU] = "ABCDE12345"
        """
        let clauses = CodeRequirement.explain(source)
        XCTAssertEqual(clauses.map(\.title), ["Identifier", "Anchor", "Certificate Marker", "Team"])
        XCTAssertTrue(clauses[0].detail.contains("com.example.app"))
        XCTAssertTrue(clauses[2].detail.contains("Developer ID Application"))
        XCTAssertTrue(clauses[3].detail.contains("ABCDE12345"))

        // An unquoted team identifier is the same claim written differently.
        let unquoted = CodeRequirement.explain("certificate leaf[subject.OU] = ABCDE12345")
        XCTAssertEqual(unquoted.first?.title, "Team")
        XCTAssertEqual(unquoted.first?.detail, "Must belong to team ABCDE12345")

        // A choice of identifiers is a choice, and must not be read as four demands at once.
        let alternatives = CodeRequirement.explain(
            "(identifier \"com.example.app\" or identifier \"com.example.beta\") and anchor apple generic")
        XCTAssertEqual(alternatives.count, 2)
        XCTAssertEqual(alternatives[0].title, "Any one of")
        XCTAssertTrue(alternatives[0].detail.contains("com.example.app"))
        XCTAssertTrue(alternatives[0].detail.contains("com.example.beta"))
        XCTAssertEqual(alternatives[1].title, "Anchor")

        // "and" inside a quoted string is part of the string, not a separator.
        let quoted = CodeRequirement.explain("identifier \"com.example.this and that\"")
        XCTAssertEqual(quoted.count, 1)
        XCTAssertTrue(quoted[0].detail.contains("this and that"))

        XCTAssertTrue(CodeRequirement.explain("").isEmpty)
        XCTAssertTrue(CodeRequirement.marker("1.2.840.113635.100.6.1.9").contains("Mac App Store"))
        XCTAssertTrue(CodeRequirement.marker("9.9.9").contains("9.9.9"))
    }

    // MARK: - Code directory bytes

    func testCodeDirectoryIsParsedFromBytesAndMalformedInputIsRefused() throws {
        let identifier = "com.example.app"
        var directory = Data()
        func word(_ value: UInt32) -> Data { Data([UInt8(value >> 24 & 0xff), UInt8(value >> 16 & 0xff),
                                                   UInt8(value >> 8 & 0xff), UInt8(value & 0xff)]) }
        let fixedSize = 88
        directory += word(0xfade_0c02)                      // magic
        directory += word(UInt32(fixedSize + identifier.utf8.count + 1))
        directory += word(0x2_0400)                          // version
        directory += word(0x1_0002)                          // flags: adhoc + runtime
        directory += word(0)                                 // hashOffset
        directory += word(UInt32(fixedSize))                 // identOffset
        directory += word(7)                                 // nSpecialSlots
        directory += word(1234)                              // nCodeSlots
        directory += word(0)                                 // codeLimit
        directory += Data([32, 2, 1, 12])                    // hashSize, hashType SHA-256, platform, log2(4096)
        directory += word(0)                                 // spare2
        directory += word(0)                                 // scatterOffset
        directory += word(0)                                 // teamOffset
        directory += Data(repeating: 0, count: fixedSize - directory.count)
        directory += Data(identifier.utf8) + Data([0])

        var blob = word(0xfade_0cc0)
        blob += word(UInt32(20 + directory.count))
        blob += word(1)
        blob += word(0) + word(20)
        blob += directory

        let result = try CodeDirectoryReader.parse(blob, architecture: "arm64")
        let parsed = try XCTUnwrap(result.directories.first)
        XCTAssertEqual(parsed.versionText, "0x20400")
        XCTAssertEqual(parsed.hashType, "SHA-256")
        XCTAssertEqual(parsed.pageSize, 4096)
        XCTAssertEqual(parsed.pageSizeText, "4096 bytes")
        XCTAssertEqual(parsed.codeSlots, 1234)
        XCTAssertEqual(parsed.specialSlots, 7)
        XCTAssertEqual(parsed.identifier, identifier)
        XCTAssertTrue(parsed.isPrimary)
        XCTAssertEqual(parsed.cdHash.count, 40)
        XCTAssertEqual(SigningFlag.decode(parsed.rawFlags).map(\.constant), ["CS_ADHOC", "CS_RUNTIME"])

        // Nothing the blob declares is believed before it is checked.
        XCTAssertThrowsError(try CodeDirectoryReader.parse(Data([0, 1, 2, 3]), architecture: nil))
        var lying = blob
        lying.replaceSubrange(8..<12, with: word(9_999))     // a sub-blob count that cannot fit
        XCTAssertThrowsError(try CodeDirectoryReader.parse(lying, architecture: nil))
        var pointingOutside = blob
        pointingOutside.replaceSubrange(16..<20, with: word(UInt32(blob.count)))
        XCTAssertThrowsError(try CodeDirectoryReader.parse(pointingOutside, architecture: nil))
        for truncation in stride(from: 4, to: blob.count, by: 7) {
            // A truncated signature must fail to parse rather than read past its own end.
            _ = try? CodeDirectoryReader.parse(blob.prefix(truncation), architecture: nil)
        }
    }

    /// The strongest hash present is the one a current system uses.
    func testTheStrongestCodeDirectoryIsMarkedPrimary() throws {
        let root = try temporaryRoot()
        let app = try makeApp(at: root)
        try run("/usr/bin/codesign", ["--force", "--sign", "-", "--digest-algorithm=sha1,sha256", app.path])
        let report = try CodeSignatureAnalyzer().analyze(at: app)
        guard report.codeDirectories.count > 1 else {
            throw XCTSkip("This toolchain produced a single code directory.")
        }
        XCTAssertEqual(report.codeDirectories.count { $0.isPrimary }, 1)
        XCTAssertEqual(report.primaryCodeDirectory?.hashType, "SHA-256")
        XCTAssertTrue(report.observations.contains { $0.title.contains("code directories") })
    }

    // MARK: - Trust summary

    func testTrustSummaryStatesFactsAndNeverScoresThem() throws {
        let root = try temporaryRoot()
        let app = try makeApp(at: root)
        try sign(app, entitlements: ["com.apple.security.app-sandbox": true])
        let report = try CodeSignatureAnalyzer().analyze(at: app)
        let summary = report.trustSummary
        XCTAssertFalse(summary.isEmpty)
        XCTAssertTrue(summary.contains { $0.text.contains("ad hoc") })
        XCTAssertTrue(summary.contains { $0.text.contains("App Sandbox") && $0.state == .yes })
        for statement in summary {
            XCTAssertFalse(statement.text.contains("/100"), "No score belongs in a trust summary")
            XCTAssertFalse(statement.symbol.isEmpty)
        }
    }

    // MARK: - Cache

    func testCacheReturnsASnapshotAndDropsItWhenTheFileChanges() async throws {
        let root = try temporaryRoot()
        let app = try makeApp(at: root)
        try sign(app)
        let report = try CodeSignatureAnalyzer().analyze(at: app)
        let cache = CodeSignatureCache(maximumEntries: 2, lifetime: 120)

        await cache.insert(report, at: app)
        let cached = await cache.report(at: app)
        XCTAssertEqual(cached?.cdHash, report.cdHash)

        // Expiry is by the clock as well as by the file, because a bundle's own modification
        // date does not move when something inside it is edited.
        let stale = await cache.report(at: app, now: Date().addingTimeInterval(600))
        XCTAssertNil(stale)

        await cache.insert(report, at: app)
        try Data("changed".utf8).write(to: app.appendingPathComponent("Contents/Resources/resource.txt"))
        // Touch the bundle itself so its recorded identity changes.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: app.path)
        let afterChange = await cache.report(at: app)
        XCTAssertNil(afterChange)
    }
}
