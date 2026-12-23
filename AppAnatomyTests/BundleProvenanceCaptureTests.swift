import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class BundleProvenanceCaptureTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func fixture() throws -> BundleDownloadProvenance.Subject {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("Example.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: false)
        return BundleDownloadProvenance.Subject.installed(app, report: app, analysis: app,
            downloaded: false, inspectionDate: now)!
    }
    private func signature() -> CodeSignature {
        CodeSignature(presence: .signed, validation: .passed, identifier: "example.fixture",
            teamID: "TEAM1", certificates: [], hardenedRuntime: .unknown, sandbox: .unknown,
            entitlements: [], rawEntitlements: nil, distribution: .unknown, issue: nil, inspectedAt: now)
    }
    private let good = BundleProvenanceCapture.SignedIdentity(identifier: "example.fixture",
        declaredIdentifier: "example.fixture", team: "TEAM1")

    /// Optional smoke against a separately verified public release artifact.
    /// No installed app, real user history or package execution is involved.
    func testPublicSignedArtifactWhenExplicitlyProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["AA_PUBLIC_SIGNED_PROVENANCE_FIXTURE"]
        else { throw XCTSkip("No public signed artifact explicitly provided") }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let identity = try XCTUnwrap(BundleProvenanceCapture.verifyLocalSignature(url))
        XCTAssertEqual(identity.identifier, "com.laszlo-farkas.appanatomy")
        XCTAssertEqual(identity.declaredIdentifier, identity.identifier)
        XCTAssertEqual(identity.team, "CNC5873L5X")
        let subject = try XCTUnwrap(BundleDownloadProvenance.Subject.installed(url, report: url, analysis: url,
            downloaded: false, inspectionDate: now))
        let receipt = try XCTUnwrap(BundleProvenanceCapture.read(subject: subject))
        let inspected = CodeSignature(presence: .signed, validation: .passed, identifier: identity.identifier,
            teamID: identity.team, certificates: [], hardenedRuntime: .unknown, sandbox: .unknown,
            entitlements: [], rawEntitlements: nil, distribution: .unknown, issue: nil, inspectedAt: now)
        let reviewed = try XCTUnwrap(BundleProvenanceCapture.review(receipt, currentSubject: subject,
            declaredID: identity.declaredIdentifier, inspectedSignature: inspected,
            explicitlyApproved: true))
        XCTAssertEqual(reviewed.observation, receipt.observation)
    }

    func testSaveRequiresExactReceiptAndApprovalBeforeCreatingHistory() throws {
        let subject = try fixture()
        let receipt = try XCTUnwrap(BundleProvenanceCapture.read(subject: subject))
        let directory = subject.url.deletingLastPathComponent().appendingPathComponent("private-history")
        let store = BundleProvenanceHistoryStore(directory: directory)
        let updated = try XCTUnwrap(BundleDownloadProvenance.Subject.installed(subject.url,
            report: subject.url, analysis: subject.url, downloaded: false,
            inspectionDate: now.addingTimeInterval(1)))
        XCTAssertEqual(try BundleProvenanceCapture.save(receipt, currentSubject: subject,
            declaredID: "example.fixture", inspectedSignature: signature(),
            explicitlyApproved: false, store: store, verify: { _ in
                XCTFail("Denied save must not attempt verification"); return self.good
            }), .notApproved)
        XCTAssertEqual(try BundleProvenanceCapture.save(receipt, currentSubject: updated,
            declaredID: "example.fixture", inspectedSignature: signature(),
            explicitlyApproved: true, store: store, verify: { _ in
                XCTFail("Stale save must not attempt verification"); return self.good
            }), .stale)
        XCTAssertEqual(try BundleProvenanceCapture.save(receipt, currentSubject: subject,
            declaredID: "example.fixture", inspectedSignature: signature(),
            explicitlyApproved: true, store: store), .stale)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertEqual(try BundleProvenanceCapture.save(receipt, currentSubject: subject,
            declaredID: "example.fixture", inspectedSignature: signature(),
            explicitlyApproved: true, store: store, now: now, verify: { _ in self.good }), .recorded)
        let scope = try XCTUnwrap(BundleProvenanceHistory.Scope.installed(subject: subject,
            declaredID: "example.fixture", signature: signature()))
        XCTAssertEqual(try store.load().history(for: scope).first?.observation, receipt.observation)
        XCTAssertEqual(try BundleProvenanceCapture.save(receipt, currentSubject: subject,
            declaredID: "example.fixture", inspectedSignature: signature(),
            explicitlyApproved: true, store: store, now: now.addingTimeInterval(1),
            verify: { _ in self.good }), .unchanged)
        let before = try Data(contentsOf: directory.appendingPathComponent("observations.json"))
        let data = Data("0081;65000000;Fixture;opaque".utf8)
        XCTAssertEqual(data.withUnsafeBytes { setxattr(subject.url.path, "com.apple.quarantine",
            $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }, 0)
        XCTAssertEqual(try BundleProvenanceCapture.save(receipt, currentSubject: subject,
            declaredID: "example.fixture", inspectedSignature: signature(),
            explicitlyApproved: true, store: store, verify: { _ in self.good }), .stale)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("observations.json")), before)
    }

    func testFreshExplicitReviewAndDefaultVerifierRejectsUnsignedFixture() throws {
        let subject = try fixture()
        let receipt = try XCTUnwrap(BundleProvenanceCapture.read(subject: subject))
        XCTAssertEqual(receipt.observation.sourceStatus, .notRecorded)
        XCTAssertNil(BundleProvenanceCapture.review(receipt, currentSubject: subject, declaredID: "example.fixture",
            inspectedSignature: signature(), explicitlyApproved: false, verify: { _ in
                XCTFail("Denied review must not verify"); return self.good
            }))
        XCTAssertNil(BundleProvenanceCapture.review(receipt, currentSubject: subject, declaredID: "example.fixture",
            inspectedSignature: signature(), explicitlyApproved: true))
        let captured = try XCTUnwrap(BundleProvenanceCapture.review(receipt, currentSubject: subject,
            declaredID: "example.fixture", inspectedSignature: signature(),
            explicitlyApproved: true, now: now, verify: {_ in self.good}))
        XCTAssertEqual(captured.observation, receipt.observation)
        XCTAssertEqual(captured.observedAt, now)
    }

    func testRejectsWrongSignatureAndStaleSelection() throws {
        let subject = try fixture()
        let receipt = try XCTUnwrap(BundleProvenanceCapture.read(subject: subject))
        let updated = BundleDownloadProvenance.Subject.installed(subject.url, report: subject.url,
            analysis: subject.url, downloaded: false, inspectionDate: now.addingTimeInterval(1))!
        XCTAssertNil(BundleProvenanceCapture.review(receipt, currentSubject: updated, declaredID: "example.fixture",
            inspectedSignature: signature(), explicitlyApproved: true, verify: { _ in
                XCTFail("Stale selection must not verify"); return self.good
            }))
        for identity in [
            BundleProvenanceCapture.SignedIdentity(identifier: "other", declaredIdentifier: "example.fixture", team: "TEAM1"),
            .init(identifier: "example.fixture", declaredIdentifier: "wrong", team: "TEAM1"),
            .init(identifier: "example.fixture", declaredIdentifier: "example.fixture", team: "OTHER")
        ] {
            XCTAssertNil(BundleProvenanceCapture.review(receipt, currentSubject: subject, declaredID: "example.fixture",
                inspectedSignature: signature(), explicitlyApproved: true, verify: { _ in identity }))
        }
    }

    func testRejectsReplacementBeforeAndDuringFreshVerification() throws {
        for during in [false, true] {
            let subject = try fixture()
            let receipt = try XCTUnwrap(BundleProvenanceCapture.read(subject: subject))
            func swap() throws {
                let other = subject.url.deletingLastPathComponent().appendingPathComponent("old.app")
                try FileManager.default.moveItem(at: subject.url, to: other)
                try FileManager.default.createDirectory(at: subject.url, withIntermediateDirectories: false)
            }
            if !during { try swap() }
            XCTAssertNil(BundleProvenanceCapture.review(receipt, currentSubject: subject, declaredID: "example.fixture",
                inspectedSignature: signature(), explicitlyApproved: true, verify: { _ in
                    XCTAssertTrue(during)
                    try? swap()
                    return self.good
                }))
        }
    }

    func testChangedMetadataAndSymlinkCannotBeRecorded() throws {
        let subject = try fixture()
        let receipt = try XCTUnwrap(BundleProvenanceCapture.read(subject: subject))
        let data = Data("0081;65000000;Fixture;opaque".utf8)
        XCTAssertEqual(data.withUnsafeBytes { setxattr(subject.url.path, "com.apple.quarantine",
            $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }, 0)
        XCTAssertNil(BundleProvenanceCapture.review(receipt, currentSubject: subject, declaredID: "example.fixture",
            inspectedSignature: signature(), explicitlyApproved: true, verify: { _ in self.good }))
        let alias = subject.url.deletingLastPathComponent().appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: subject.url)
        let linked = BundleDownloadProvenance.Subject.installed(alias, report: alias, analysis: alias,
            downloaded: false, inspectionDate: now)!
        XCTAssertNil(BundleProvenanceCapture.read(subject: linked))
    }
    @MainActor
    func testCancelledFreshVerificationCannotSaveOrCreateStore() async throws {
        let subject = try fixture()
        let receipt = try XCTUnwrap(BundleProvenanceCapture.read(subject: subject))
        let directory = subject.url.deletingLastPathComponent().appendingPathComponent("private-history")
        let store = BundleProvenanceHistoryStore(directory: directory)
        let inspected = signature(), identity = good
        let result = try await Task.detached {
            try BundleProvenanceCapture.save(receipt, currentSubject: subject,
                declaredID: "example.fixture", inspectedSignature: inspected,
                explicitlyApproved: true, store: store, verify: { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return identity
                })
        }.value
        XCTAssertEqual(result, .stale)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

}
