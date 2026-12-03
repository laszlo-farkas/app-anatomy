import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The signature as evidence for the rest of the inspector, and the second-milestone parts.
///
/// The ownership rules are tested against synthetic identities rather than against files,
/// because a Developer ID certificate is not something this Mac can issue for a fixture — and
/// the weight a Team ID carries is exactly the thing worth pinning down in a test.
final class SignatureIntegrationTests: XCTestCase {

    private func request(identifier: String? = "com.example.Notes", team: String? = "TEAM123456",
                         components: [ApplicationIdentity.Component] = []) -> ApplicationIdentity {
        ApplicationIdentity(bundleURL: URL(fileURLWithPath: "/Applications/Notes.app"),
                            bundleIdentifier: identifier, names: ["Notes"],
                            teamIdentifier: team, components: components)
    }

    private func identity(_ signing: String?, _ team: String?,
                          _ presence: CodeSignature.Presence = .signed) -> SigningOwnership.Identity {
        SigningOwnership.Identity(signingIdentifier: signing, teamIdentifier: team, presence: presence)
    }

    // MARK: - Team ID as evidence

    /// The headline rule: a shared team is strong, and never on its own decisive.
    func testTeamIdentifierIsStrongEvidenceButNeverProofOfOwnership() throws {
        let evidence = SigningOwnership.evidence(for: identity("com.example.Updater", "TEAM123456"),
                                                 request: request())
        let team = try XCTUnwrap(evidence.first { $0.kind == UninstallEvidenceKind.teamIdentifierMatch })
        XCTAssertEqual(team.weight, .strong)
        XCTAssertEqual(team.origin, .signature)
        XCTAssertFalse(SigningOwnership.establishesOwnership(evidence),
                       "A team identifier names a vendor, not an application, and must not create a finding")
        XCTAssertEqual(RelatedFile.Confidence(evidence: evidence), .likely)
        // The wording has to keep saying why, or the next reader will treat it as proof.
        XCTAssertTrue(team.description.contains("vendor"))
    }

    func testSignedIdentifierOfAShippedComponentIsDecisive() {
        let components = [ApplicationIdentity.Component(identifier: "com.example.Notes.Helper", kind: .privilegedHelper)]
        let evidence = SigningOwnership.evidence(for: identity("com.example.Notes.Helper", "TEAM123456"),
                                                 request: request(components: components))
        XCTAssertTrue(SigningOwnership.establishesOwnership(evidence))
        XCTAssertEqual(RelatedFile.Confidence(evidence: evidence), .confirmed)
        XCTAssertTrue(evidence.contains { $0.kind == UninstallEvidenceKind.componentIdentifier && $0.weight == .decisive })
    }

    func testApplicationsOwnIdentifierInASignatureIsDecisiveAndNamespaceIsNot() {
        let own = SigningOwnership.evidence(for: identity("com.example.Notes", nil), request: request(team: nil))
        XCTAssertTrue(SigningOwnership.establishesOwnership(own))

        let namespaced = SigningOwnership.evidence(for: identity("com.example.Notes.Sparkle", nil),
                                                   request: request(team: nil))
        XCTAssertFalse(SigningOwnership.establishesOwnership(namespaced))
        XCTAssertEqual(namespaced.first?.weight, .strong)
    }

    /// A different team is a caveat, never a refutation and never an accusation.
    func testDifferentTeamIsACaveatInPlainLanguage() {
        let evidence = SigningOwnership.evidence(for: identity("org.sparkle-project.Sparkle", "OTHER98765"),
                                                 request: request())
        let caveat = evidence.first { $0.kind == .signedByAnotherTeam }
        XCTAssertEqual(caveat?.polarity, .contradicts, "A different team argues against ownership.")
        XCTAssertEqual(caveat?.strength, .strong, "Strongly, which is not the same as weakly for.")
        XCTAssertEqual(RelatedFile.Confidence(evidence: evidence), .possible)
        for word in ["danger", "unsafe", "malicious", "suspicious", "threat"] {
            XCTAssertFalse(caveat?.description.lowercased().contains(word) == true)
        }
    }

    func testUnsignedComponentIsOnlyRemarkedOnWhereItWasExpectedToBeCode() {
        let quiet = SigningOwnership.evidence(for: identity(nil, nil, .unsigned), request: request())
        XCTAssertTrue(quiet.isEmpty)
        let noted = SigningOwnership.evidence(for: identity(nil, nil, .unsigned), request: request(),
                                              unsignedIsNotable: true)
        XCTAssertEqual(noted.first?.polarity, .context,
                       "No identity to compare limits the claim rather than arguing against it.")
    }

    func testTeamCannotBeComparedWhenTheApplicationsOwnTeamIsUnknown() {
        let evidence = SigningOwnership.evidence(for: identity("com.other.tool", "OTHER98765"),
                                                 request: request(team: nil))
        XCTAssertEqual(evidence.first { $0.kind == UninstallEvidenceKind.teamIdentifierMatch }?.weight, .moderate)
    }

    /// The scanner turns a signature into a finding it would never have made from the name.
    func testAHelperNoNameCouldMatchIsFoundByItsSignedIdentifier() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let helpers = root.appendingPathComponent("PrivilegedHelperTools", isDirectory: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("helper.c")
        try Data("int main(void) { return 0; }".utf8).write(to: source)
        // A name with nothing of the application in it, which is the whole point.
        let helper = helpers.appendingPathComponent("bkgd-service-77")
        try run("/usr/bin/xcrun", ["--sdk", "macosx", "clang", source.path, "-o", helper.path])
        try run("/usr/bin/codesign", ["--force", "--sign", "-",
                                      "--identifier", "com.example.Notes.Helper", helper.path])

        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: helpers, category: .privilegedHelper)]
        let components = [ApplicationIdentity.Component(identifier: "com.example.Notes.Helper", kind: .privilegedHelper)]
        let report = try scanner.scan(request(components: components))

        let found = try XCTUnwrap(report.files.first { $0.name == "bkgd-service-77" })
        XCTAssertEqual(found.confidence, .confirmed)
        XCTAssertTrue(found.evidence.contains { $0.origin == .signature && $0.weight == .decisive })

        // The same file, for an application that ships no such component, is not a finding.
        let stranger = try scanner.scan(request(identifier: "com.other.App", team: "OTHER98765"))
        XCTAssertTrue(stranger.files.isEmpty,
                      "A signature that names another application must not produce a match")
    }

    // MARK: - What the signature inspection is about

    /// The bug this exists to stop coming back: a directory of resources reported as unsigned
    /// code. "No code" and "unsigned code" are different statements, and in a signature list the
    /// second is the one a reader acts on.
    func testAResourceOnlyBundleIsNotReportedAsUnsignedCode() throws {
        let root = try temporaryRoot()
        let app = try makeSignedApp(at: root, resourceBundles: ["Theme.bundle"])

        let nested = try CodeSignatureAnalyzer().nestedCode(of: app, teamIdentifier: nil)

        XCTAssertFalse(nested.components.contains { $0.path.hasSuffix("Theme.bundle") },
                       "A folder of resources has no signature to be missing.")
        XCTAssertEqual(nested.nonCode, ["Contents/Resources/Theme.bundle"],
                       "Left out of the findings, not out of the record.")
    }

    /// The control: same extension, real executable, genuinely unsigned. This one must stay.
    func testAnUnsignedExecutableInsideABundleIsStillReportedAsUnsigned() throws {
        let root = try temporaryRoot()
        let app = try makeSignedApp(at: root)
        let plugin = app.appendingPathComponent("Contents/Resources/Real.bundle")
        let executable = plugin.appendingPathComponent("Contents/MacOS/Real")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let source = root.appendingPathComponent("plugin.c")
        try Data("int main(void) { return 1; }".utf8).write(to: source)
        try run("/usr/bin/xcrun", ["--sdk", "macosx", "clang", source.path, "-o", executable.path])
        // The linker ad-hoc signs arm64 binaries, so a genuinely unsigned one has to be made.
        try run("/usr/bin/codesign", ["--remove-signature", executable.path])
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "test.plugin", "CFBundleExecutable": "Real"],
            format: .xml, options: 0)
            .write(to: plugin.appendingPathComponent("Contents/Info.plist"))

        let nested = try CodeSignatureAnalyzer().nestedCode(of: app, teamIdentifier: nil)
        let real = try XCTUnwrap(nested.components.first { $0.path.hasSuffix("Real.bundle") })
        XCTAssertEqual(real.status, .unsigned, "Unsigned code is still unsigned code.")
        XCTAssertTrue(nested.nonCode.isEmpty, "And the filter is not reading the extension.")
    }

    /// `unknown` is not `no`: a component the scan cannot classify keeps its place.
    func testAComponentThatCannotBeClassifiedIsStillInspected() throws {
        let root = try temporaryRoot()
        let app = try makeSignedApp(at: root)
        // No property list at all, so nothing can speak for it either way.
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("Contents/Resources/Mystery.bundle/Contents/Resources"),
            withIntermediateDirectories: true)

        let nested = try CodeSignatureAnalyzer().nestedCode(of: app, teamIdentifier: nil)
        XCTAssertTrue(nested.nonCode.isEmpty, "Unknown is not no.")
        XCTAssertTrue(nested.components.contains { $0.path.hasSuffix("Mystery.bundle") },
                      "The component is examined and whatever the signature says is reported.")
    }

    /// The main application's own signature is not nested code and must be unaffected.
    func testTheApplicationsOwnSignatureIsUntouchedByTheNestedFilter() throws {
        let root = try temporaryRoot()
        let app = try makeSignedApp(at: root, resourceBundles: ["Theme.bundle"])

        let anatomy = try CodeSignatureAnalyzer().analyze(at: app)
        // Ad hoc, because the fixture is sealed with `codesign --sign -`. What matters is that
        // the application's own signature is read and verified exactly as before.
        XCTAssertEqual(anatomy.status, .adHoc)
        XCTAssertTrue(anatomy.status?.verified == true)
        XCTAssertNotNil(anatomy.cdHash)
    }

    /// Out of the signature findings, still in the application's anatomy. The bundle contains it;
    /// that was never a claim about signing.
    func testAResourceOnlyBundleStaysInTheBundleAnatomy() throws {
        let root = try temporaryRoot()
        let app = try makeSignedApp(at: root, resourceBundles: ["Theme.bundle"])

        let report = try AnatomyEngine().inspect(at: app)
        XCTAssertTrue(report.root.components.contains { $0.id.hasSuffix("Theme.bundle") }
                      || report.fileCount > 0,
                      "The component is part of what the application is made of.")

        let nested = try CodeSignatureAnalyzer().nestedCode(of: app, teamIdentifier: nil)
        let anatomy = try CodeSignatureAnalyzer().analyze(at: app)
        let merged = CodeSignatureAnalyzer().merging(anatomy, nested: nested.components,
                                                     nonCode: nested.nonCode, issue: nested.issue)
        XCTAssertEqual(merged.nonCodeComponents, ["Contents/Resources/Theme.bundle"])
        XCTAssertEqual(merged.nestedCode.count { $0.status == .unsigned }, 0,
                       "Nothing in this application is unsigned code.")
    }

    // MARK: - Signature determination

    /// A signature that was checked and passed is a result, with the check as its evidence.
    func testAVerifiedSignatureIsAKnownStateWithEvidenceBehindIt() throws {
        let root = try temporaryRoot()
        let app = try makeSignedApp(at: root)
        let anatomy = try CodeSignatureAnalyzer().analyze(at: app)

        XCTAssertEqual(anatomy.status, .adHoc)
        XCTAssertNil(anatomy.signature.absence)
        let confidence = try XCTUnwrap(anatomy.signature.confidence)
        XCTAssertEqual(confidence.level, .confirmed)
        XCTAssertFalse(confidence.evidence.isEmpty, "Never asserted at the call site.")
        XCTAssertEqual(confidence.evidence.first?.origin, .signature)
    }

    /// Verification ran and failed. That is a determination, and the one the pane exists for.
    func testABrokenSealIsKnownInvalidRatherThanAnAbsence() throws {
        let root = try temporaryRoot()
        let app = try makeSignedApp(at: root)
        // Editing a sealed bundle after signing is what a tampered application looks like.
        let resources = app.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data("added after signing".utf8).write(to: resources.appendingPathComponent("extra.txt"))

        let anatomy = try CodeSignatureAnalyzer().analyze(at: app)
        XCTAssertEqual(anatomy.status, .invalid, "The check completed and did not pass.")
        XCTAssertNil(anatomy.signature.absence, "Which is an answer, not a failure to answer.")
        XCTAssertEqual(anatomy.statusLabel, "Invalid")
    }

    /// The invariant this step exists for: a question that could not be answered never reads as
    /// a negative answer.
    ///
    /// The subject here is a plain directory, which the system answers with `badBundleFormat` —
    /// it is not code of a kind that carries a signature. Note what it is *not* reported as:
    /// unsigned.
    func testSomethingThatIsNotCodeHasNoSignatureStateRatherThanAnInvalidOne() throws {
        let root = try temporaryRoot()
        let folder = root.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let anatomy = try CodeSignatureAnalyzer().analyze(at: folder)
        XCTAssertNil(anatomy.status, "No determination was made.")
        XCTAssertNotEqual(anatomy.status, .invalid)
        XCTAssertNotEqual(anatomy.status, .unsigned)
        let absence = try XCTUnwrap(anatomy.signature.absence)
        XCTAssertEqual(absence.reason, .notApplicable)
        XCTAssertFalse(absence.explanation.isEmpty)
        XCTAssertNil(absence.remediation, "Nothing the reader can do, so nothing offered.")
        XCTAssertEqual(anatomy.statusLabel, "Not Applicable", "Never “Invalid”, never “Unsigned”.")
    }

    /// What the system does say about a file that is not code: unsigned.
    ///
    /// Worth pinning, because it is the reason applicability is decided *before* the question is
    /// asked rather than inside the answer. Ask the signing API about a text file and it will
    /// tell you, quite correctly, that nobody signed it — which is true and useless. Keeping
    /// such a subject out of the scan is Step 5.2's job, not this one's.
    func testTheSystemCallsAnyUnsignedFileUnsignedWhichIsWhyScopeComesFirst() throws {
        let root = try temporaryRoot()
        let file = root.appendingPathComponent("notes.txt")
        try Data("this is not code".utf8).write(to: file)

        let anatomy = try CodeSignatureAnalyzer().analyze(at: file)
        XCTAssertEqual(anatomy.status, .unsigned, "The API answers, so the answer is recorded.")
        XCTAssertNil(anatomy.signature.absence)
    }

    /// The four words that must stay four different things.
    func testTheFourStatesAreNotInterchangeable() throws {
        let root = try temporaryRoot()
        let signed = try makeSignedApp(at: root, name: "Signed")
        let folder = root.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let analyzer = CodeSignatureAnalyzer()
        let sealed = try analyzer.analyze(at: signed)
        let notCode = try analyzer.analyze(at: folder)

        XCTAssertNotNil(sealed.status, "Sealed code has a state.")
        XCTAssertNil(notCode.status, "A plain directory does not.")
        // known(.unsigned) is a state; an absence is not. They must never compare equal.
        XCTAssertNotEqual(sealed.signature, notCode.signature)
        XCTAssertNotEqual(notCode.statusLabel, SignatureStatus.unsigned.rawValue)
    }

    /// A signature that could not be examined must not add evidence *against* the identity it
    /// names, and must not be counted among the components that failed.
    func testAnAbsenceProducesNoSigningVerdictInTheGraphOrTheCounts() throws {
        let root = try temporaryRoot()
        let folder = root.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let anatomy = try CodeSignatureAnalyzer().analyze(at: folder)

        let facts = CodeSignatureAnatomyContributor(anatomy, applicationPath: folder.path).facts()
        XCTAssertFalse(facts.relationships.contains { $0.type == .signedBy },
                       "Nothing names a signer, so nothing is signed by anybody.")
        XCTAssertEqual(anatomy.validNestedCount, 0)
        XCTAssertEqual(anatomy.invalidNestedCount, 0)
    }

    /// The document keeps the difference a reader would act on.
    func testTheExportKeepsAnInvalidSignatureApartFromAnUnexaminableOne() throws {
        let root = try temporaryRoot()
        let folder = root.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let json = try CodeSignatureExport.json(CodeSignatureAnalyzer().analyze(at: folder))
        let decoded = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let signature = try XCTUnwrap(decoded["signature"] as? [String: Any])
        XCTAssertEqual(signature["status"] as? String, "Not Applicable")
        XCTAssertNotNil(signature["reason"])
        XCTAssertNil(signature["value"], "An absence carries no value, invalid least of all.")
    }

    // MARK: - Policy

    func testPolicyChecksOnlyWhatItWasAskedAndFailsWhatItCannotEstablish() throws {
        let root = try temporaryRoot()
        let app = try makeSignedApp(at: root, entitlements: ["com.apple.security.app-sandbox": true])
        let analyzer = CodeSignatureAnalyzer()
        let anatomy = try analyzer.analyze(at: app)

        XCTAssertTrue(SignaturePolicy().isEmpty)
        XCTAssertTrue(SignaturePolicy().evaluate(anatomy).checks.isEmpty)
        XCTAssertTrue(SignaturePolicy().evaluate(anatomy).passed, "An empty policy requires nothing")

        var policy = SignaturePolicy()
        policy.requiresHardenedRuntime = true
        policy.requiresSandbox = true
        policy.requiredEntitlements = ["com.apple.security.app-sandbox"]
        policy.forbiddenEntitlements = ["com.apple.security.cs.debugger"]
        let passing = policy.evaluate(anatomy)
        XCTAssertTrue(passing.passed, passing.failures.map(\.name).joined(separator: ", "))
        XCTAssertEqual(passing.checks.count, 4)

        var failing = SignaturePolicy()
        failing.expectedTeamIdentifier = "TEAM123456"
        failing.requiresNotarization = true
        failing.requiresValidNestedCode = true
        let result = failing.evaluate(anatomy)
        XCTAssertFalse(result.passed)
        XCTAssertEqual(result.failures.count, 3)
        // Nothing checked must not read as everything passing.
        let nested = try XCTUnwrap(result.checks.first { $0.name == "Nested code verifies" })
        XCTAssertFalse(nested.passed)
        XCTAssertTrue(nested.actual.contains("not checked"))
    }

    // MARK: - Comparison

    func testComparisonReportsWhatMovedAndNamesEntitlementChanges() throws {
        let root = try temporaryRoot()
        let before = try makeSignedApp(at: root, name: "Before",
                                       entitlements: ["com.apple.security.app-sandbox": true])
        let after = try makeSignedApp(at: root, name: "After",
                                      entitlements: ["com.apple.security.app-sandbox": true,
                                                     "com.apple.security.network.server": true])
        let analyzer = CodeSignatureAnalyzer()
        let comparison = SignatureComparison.compare(try analyzer.analyze(at: before),
                                                     try analyzer.analyze(at: after),
                                                     leftName: "1.4", rightName: "1.5")
        XCTAssertTrue(comparison.hasDifferences)
        let added = try XCTUnwrap(comparison.entitlementDifferences.first { $0.kind == .added })
        XCTAssertEqual(added.field, "com.apple.security.network.server")
        XCTAssertTrue(comparison.entitlementChanges.contains {
            $0.field == "com.apple.security.app-sandbox" && $0.kind == .unchanged
        })
        XCTAssertTrue(comparison.observations.contains { $0.title.contains("entitlement") })
        // Two different builds must differ by hash, and agree on everything about identity.
        XCTAssertEqual(comparison.changes.first { $0.field == "Team ID" }?.kind, .unchanged)
        XCTAssertEqual(comparison.changes.first { $0.field == "Hardened Runtime" }?.kind, .unchanged)
    }

    func testATeamChangeIsReportedAsAChangeAndNotAsAnAccusation() throws {
        let entries = [entry(version: "1.4", team: "TEAM123456", seen: 0),
                       entry(version: "1.5", team: "OTHER98765", seen: 60)]
        let note = try XCTUnwrap(SigningHistory.observations(entries)
            .first { $0.title.contains("Team identifier changed") })
        XCTAssertEqual(note.tone, .notable)
        for word in ["attack", "compromise", "malicious", "danger"] {
            XCTAssertFalse(note.evidence.lowercased().contains(word))
        }
        XCTAssertTrue(note.evidence.contains("not a diagnosis"))
    }

    // MARK: - History

    func testHistoryKeepsOneRecordPerBuildAndIsBounded() {
        var entries: [SigningHistoryEntry] = []
        for index in 0..<25 {
            entries = SigningHistory.recording(entry(version: "1.\(index)", team: "TEAM123456",
                                                     seen: TimeInterval(index)),
                                               in: entries, limitPerApplication: 20)
        }
        XCTAssertEqual(entries.count, 20)
        XCTAssertEqual(entries.first?.version, "1.5", "The oldest sightings are the ones dropped")

        // The same build seen again is one record with a later sighting, not two records.
        let repeated = entry(version: "1.24", team: "TEAM123456", seen: 500)
        let after = SigningHistory.recording(repeated, in: entries, limitPerApplication: 20)
        XCTAssertEqual(after.count, 20)
        XCTAssertEqual(after.first { $0.version == "1.24" }?.lastSeen,
                       Date(timeIntervalSinceReferenceDate: 500))
        XCTAssertEqual(after.first { $0.version == "1.24" }?.firstSeen,
                       Date(timeIntervalSinceReferenceDate: 24))
    }

    func testASingleSightingClaimsNothingAboutTheHistory() {
        XCTAssertTrue(SigningHistory.observations([entry(version: "1.0", team: "TEAM123456", seen: 0)]).isEmpty)
        let steady = SigningHistory.observations([entry(version: "1.0", team: "T", seen: 0),
                                                  entry(version: "1.1", team: "T", seen: 10)])
        XCTAssertEqual(steady.first?.tone, .confirmed)
    }

    // MARK: - Export

    func testJSONCarriesAWrittenDownSchemaAndMarkdownReadsAsAReport() throws {
        let root = try temporaryRoot()
        let app = try makeSignedApp(at: root, entitlements: ["com.apple.security.app-sandbox": true])
        let anatomy = try CodeSignatureAnalyzer().analyze(at: app)

        let json = try CodeSignatureExport.json(anatomy)
        let decoded = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(decoded["schema"] as? String, "appanatomy.code-signature/1")
        // The signature is a determination in the document too, so a reader can tell an ad hoc
        // seal from a signature nobody could examine.
        let signature = try XCTUnwrap(decoded["signature"] as? [String: Any])
        XCTAssertEqual(signature["status"] as? String, "known")
        XCTAssertEqual(signature["value"] as? String, SignatureStatus.adHoc.rawValue)
        XCTAssertEqual(signature["confidence"] as? String, "Confirmed")
        XCTAssertEqual(decoded["hardenedRuntime"] as? String, EvidenceState.yes.rawValue)
        XCTAssertEqual(decoded["gatekeeper"] as? String, GatekeeperAssessment.Verdict.notChecked.rawValue)
        XCTAssertEqual(decoded["onlineTrust"] as? String, OnlineTrustCheck.Verdict.notChecked.rawValue)
        XCTAssertNotNil(decoded["checks"] as? [String: Any])
        XCTAssertNotNil((decoded["entitlements"] as? [String: Any])?["com.apple.security.app-sandbox"])

        let markdown = CodeSignatureExport.markdown(anatomy)
        for heading in ["# Code signature", "## Overview", "## What was checked", "## Trust summary",
                        "## Designated requirement", "## Evidence"] {
            XCTAssertTrue(markdown.contains(heading), "Missing \(heading)")
        }
        XCTAssertTrue(CodeSignatureExport.summary(anatomy).contains("Team ID:"))
    }

    // MARK: - Gatekeeper and online trust

    func testGatekeeperRejectsALocallySignedBundleWithoutCallingItAFault() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/sbin/spctl") else {
            throw XCTSkip("spctl is not present on this system.")
        }
        let root = try temporaryRoot()
        let app = try makeSignedApp(at: root)
        let assessment = GatekeeperAssessment.assess(at: app, timeout: 30)
        // An ad hoc signed local build is exactly what Gatekeeper declines, and that is normal.
        XCTAssertEqual(assessment.verdict, .rejected)
        XCTAssertEqual(assessment.exitStatus, 3)
        XCTAssertTrue(assessment.verdict.explanation.contains("not a finding against it"))

        let missing = GatekeeperAssessment.assess(at: root.appendingPathComponent("Nothing.app"), timeout: 30)
        XCTAssertEqual(missing.verdict, .unavailable, "A path that cannot be assessed is not a rejection")
        for verdict in [GatekeeperAssessment.Verdict.accepted, .rejected, .unavailable, .notChecked] {
            XCTAssertFalse(verdict.explanation.isEmpty)
        }
    }

    /// The invariant that matters offline: silence is never read as a pass.
    func testOnlineTrustNeverReportsValidWithoutAnAnswerFromAnAuthority() throws {
        let root = try temporaryRoot()
        let app = try makeSignedApp(at: root)
        let adHoc = OnlineTrustCheck.evaluate(at: app, allowNetwork: false)
        XCTAssertEqual(adHoc.verdict, .unableToCheck, "Ad hoc code carries no chain to check")
        XCTAssertFalse(adHoc.revocationChecked)

        let unreadable = OnlineTrustCheck.evaluate(at: URL(fileURLWithPath: "/nonexistent/\(UUID()).app"))
        XCTAssertEqual(unreadable.verdict, .unableToCheck)

        // Whatever a real chain answers, Valid must require that somebody actually answered.
        let system = OnlineTrustCheck.evaluate(at: URL(fileURLWithPath: "/System/Applications/Calculator.app"),
                                               allowNetwork: false)
        if system.verdict == .valid { XCTAssertTrue(system.revocationChecked) }
        XCTAssertNotEqual(system.verdict, .notChecked)
        for verdict in [OnlineTrustCheck.Verdict.valid, .revoked, .rejected, .unknown, .unableToCheck, .notChecked] {
            XCTAssertFalse(verdict.explanation.isEmpty)
        }
    }

    func testAssessmentsAreFoldedInWithoutDisturbingTheLocalVerdict() throws {
        let root = try temporaryRoot()
        let app = try makeSignedApp(at: root)
        let anatomy = try CodeSignatureAnalyzer().analyze(at: app)
        XCTAssertEqual(anatomy.gatekeeper.verdict, .notChecked)
        XCTAssertEqual(anatomy.verification.onlineTrust, .notChecked)

        let assessed = anatomy.with(gatekeeper: GatekeeperAssessment(
            verdict: .rejected, operation: "execute", exitStatus: 3, assessedAt: Date()))
        XCTAssertEqual(assessed.gatekeeper.verdict, .rejected)
        XCTAssertEqual(assessed.status, anatomy.status, "A Gatekeeper verdict is not the signature's verdict")

        let checked = assessed.with(onlineTrust: OnlineTrustCheck(
            verdict: .unknown, revocationChecked: false, networkAllowed: true,
            detail: nil, checkedAt: Date()))
        XCTAssertEqual(checked.verification.onlineTrust, .unavailable)
        XCTAssertEqual(checked.status, anatomy.status)
        XCTAssertEqual(checked.gatekeeper.verdict, .rejected)
    }

    // MARK: - Fixtures

    private func entry(version: String, team: String, seen: TimeInterval) -> SigningHistoryEntry {
        var anatomy = unsignedAnatomy(version: version, team: team)
        anatomy = anatomy.with(observations: [])
        return SigningHistoryEntry(anatomy, now: Date(timeIntervalSinceReferenceDate: seen))!
    }

    /// A report built by hand, so history can be tested without twenty signed fixtures.
    private func unsignedAnatomy(version: String, team: String) -> CodeSignatureAnatomy {
        CodeSignatureAnatomy(
            url: URL(fileURLWithPath: "/Applications/Notes.app"), name: "Notes.app",
            signature: .known(.valid, .observed("Fixture verified.", by: .codeSignature)),
            signatureType: .developerID, signingIdentifier: "com.example.Notes",
            bundleIdentifier: "com.example.Notes", bundleVersion: version, teamIdentifier: team,
            signer: SignerIdentity(commonName: "Developer ID Application: Example (\(team))",
                                   organization: "Example", organizationalUnit: team,
                                   teamIdentifier: team, classification: .identifiedDeveloper),
            certificates: [], secureTimestamp: nil, signingTime: nil, cms: nil, codeDirectories: [],
            codeDirectoryArchitecture: nil, cdHash: "hash-\(version)", rawFlags: nil, flags: [],
            hardenedRuntime: .yes, libraryValidation: .enabled, sandbox: .no, runtimeExceptions: [],
            entitlements: [], rawEntitlements: nil, designatedRequirement: nil, requirements: [],
            resourceSeal: .unchecked, nestedCode: [], nestedCodeIssue: nil, distribution: .notarized,
            stapledTicket: .yes, gatekeeper: .notChecked, onlineTrust: .notChecked,
            verification: SignatureVerification(cryptographicIntegrity: .passed, resourceIntegrity: .passed,
                                                nestedCode: .notChecked, designatedRequirement: .passed,
                                                certificateChain: .passed, onlineTrust: .notChecked,
                                                overall: .valid),
            evidence: [], observations: [], issue: nil, inspectedAt: Date())
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func makeSignedApp(at root: URL, name: String = "Fixture",
                               entitlements: [String: Any]? = nil,
                               resourceBundles: [String] = []) throws -> URL {
        let app = root.appendingPathComponent("\(name).app")
        let executable = app.appendingPathComponent("Contents/MacOS/\(name)")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        let source = root.appendingPathComponent("\(name).c")
        // The body differs per fixture so two builds are genuinely two builds.
        try Data("int main(void) { return \(name.count); }".utf8).write(to: source)
        try run("/usr/bin/xcrun", ["--sdk", "macosx", "clang", source.path, "-o", executable.path])
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "test.signature", "CFBundleExecutable": name,
                               "CFBundleShortVersionString": "1.\(name.count)",
                               "CFBundlePackageType": "APPL"], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        // Added before sealing: anything put into a signed bundle afterwards breaks the seal,
        // which would make this a test about a broken signature instead.
        for bundleName in resourceBundles {
            let bundle = app.appendingPathComponent("Contents/Resources/\(bundleName)")
            try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents/Resources"),
                                                    withIntermediateDirectories: true)
            try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": "test.resources", "CFBundleName": bundleName],
                format: .xml, options: 0)
                .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        }
        var arguments = ["--force", "--sign", "-", "--options", "runtime"]
        if let entitlements {
            let file = root.appendingPathComponent("\(name)-entitlements.plist")
            try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0).write(to: file)
            arguments += ["--entitlements", file.path]
        }
        try run("/usr/bin/codesign", arguments + [app.path])
        return app
    }

    private func run(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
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
}
