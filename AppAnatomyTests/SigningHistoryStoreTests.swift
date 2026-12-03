#if !canImport(AnatomyCore)
import Foundation
import XCTest
@testable import App_Anatomy

/// The one part of the signature feature that outlives a launch, so the one worth persisting
/// carefully: a history that silently lost its records would quietly stop being able to notice
/// that a Team ID changed, which is the only thing it is for.
@MainActor
final class SigningHistoryStoreTests: XCTestCase {

    private func store(_ defaults: UserDefaults, limit: Int = 20) -> SigningHistoryStore {
        SigningHistoryStore(defaults: defaults, limitPerApplication: limit)
    }

    private func suite() -> UserDefaults {
        let name = "test.AppAnatomy.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func anatomy(identifier: String? = "com.example.Notes", version: String?,
                         team: String?, hash: String) -> CodeSignatureAnatomy {
        CodeSignatureAnatomy(
            url: URL(fileURLWithPath: "/Applications/Notes.app"), name: "Notes.app", status: .valid,
            signatureType: .developerID, signingIdentifier: identifier, bundleIdentifier: identifier,
            bundleVersion: version, teamIdentifier: team,
            signer: SignerIdentity(commonName: "Developer ID Application: Example",
                                   organization: "Example", organizationalUnit: team,
                                   teamIdentifier: team, classification: .identifiedDeveloper),
            certificates: [], secureTimestamp: nil, signingTime: nil, cms: nil, codeDirectories: [],
            codeDirectoryArchitecture: nil, cdHash: hash, rawFlags: nil, flags: [],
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

    func testSightingsSurviveARelaunchAndAreFiledByIdentifier() {
        let defaults = suite()
        let first = store(defaults)
        first.record(anatomy(version: "1.4", team: "TEAM123456", hash: "aaaa"),
                     now: Date(timeIntervalSinceReferenceDate: 0))
        first.record(anatomy(version: "1.5", team: "OTHER98765", hash: "bbbb"),
                     now: Date(timeIntervalSinceReferenceDate: 100))
        first.record(anatomy(identifier: "com.other.App", version: "2.0", team: "TEAM123456", hash: "cccc"),
                     now: Date(timeIntervalSinceReferenceDate: 200))

        // A second store reading the same defaults is what a relaunch looks like.
        let reopened = store(defaults)
        let notes = reopened.history(for: "com.example.Notes")
        XCTAssertEqual(notes.map(\.version), ["1.4", "1.5"])
        XCTAssertEqual(notes.map(\.teamIdentifier), ["TEAM123456", "OTHER98765"])
        XCTAssertEqual(reopened.history(for: "com.other.App").count, 1,
                       "Another application's sightings must not appear in this one's history")

        let observations = SigningHistory.observations(notes)
        XCTAssertTrue(observations.contains { $0.title.contains("Team identifier changed") })
    }

    func testTheSameBuildSeenAgainIsOneRecordWithALaterSighting() {
        let store = store(suite())
        let build = anatomy(version: "1.4", team: "TEAM123456", hash: "aaaa")
        store.record(build, now: Date(timeIntervalSinceReferenceDate: 0))
        let history = store.record(build, now: Date(timeIntervalSinceReferenceDate: 500))
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.firstSeen, Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertEqual(history.first?.lastSeen, Date(timeIntervalSinceReferenceDate: 500))
    }

    func testHistoryIsBoundedAndClearable() {
        let store = store(suite(), limit: 3)
        for index in 0..<6 {
            store.record(anatomy(version: "1.\(index)", team: "TEAM123456", hash: "hash\(index)"),
                         now: Date(timeIntervalSinceReferenceDate: TimeInterval(index)))
        }
        XCTAssertEqual(store.history(for: "com.example.Notes").map(\.version), ["1.3", "1.4", "1.5"])
        store.clear()
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(store.history(for: "com.example.Notes").isEmpty)
    }

    /// A report that establishes no identifier must not be filed under an empty key, or unrelated
    /// software ends up in one another's history.
    func testAReportWithNoIdentifierIsNotRecorded() {
        let store = store(suite())
        XCTAssertTrue(store.record(anatomy(identifier: nil, version: "1.0", team: "T", hash: "a")).isEmpty)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(store.history(for: nil).isEmpty)
        XCTAssertTrue(store.history(for: "").isEmpty)
    }

    /// History is a convenience. A record an older build wrote, which no longer decodes, is
    /// dropped rather than allowed to take the section down with it.
    func testUnreadableStoredDataIsDroppedRatherThanFatal() {
        let defaults = suite()
        defaults.set(Data("not json".utf8), forKey: "signingHistory")
        let store = store(defaults)
        XCTAssertTrue(store.entries.isEmpty)
        store.record(anatomy(version: "1.0", team: "T", hash: "a"))
        XCTAssertEqual(store.entries.count, 1)
    }
}
#endif
