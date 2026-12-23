import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class BundleProvenanceHistoryTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func signature(id: String = "example.fixture", team: String? = "TEAM1",
                           validation: CodeSignature.Validation = .passed) -> CodeSignature {
        CodeSignature(presence: .signed, validation: validation, identifier: id,
                      teamID: team, certificates: [], hardenedRuntime: .unknown,
                      sandbox: .unknown, entitlements: [], rawEntitlements: nil,
                      distribution: .unknown, issue: nil, inspectedAt: now)
    }

    private func subject(_ path: String = "/Applications/Fictional.app") -> BundleDownloadProvenance.Subject {
        let url = URL(fileURLWithPath:path, isDirectory:true)
        return BundleDownloadProvenance.Subject.installed(url, report:url, analysis:url,
                                                         downloaded:false, inspectionDate:now)!
    }

    private func scope(path: String = "/Applications/Fictional.app", team: String = "TEAM1") -> BundleProvenanceHistory.Scope {
        BundleProvenanceHistory.Scope.installed(subject:subject(path), declaredID:"example.fixture", signature: signature(team:team))!
    }

    private func evidence(_ host: String) -> BundleDownloadProvenance {
        .init(sourceStatus:.recorded, hosts:[host], quarantineStatus:.notRecorded, recordedQuarantineDate:nil)
    }

    func testScopeRequiresExactUsableSignatureAndSeparatesLocationAndTeam() {
        let one=scope()
        XCTAssertEqual(one,scope())
        XCTAssertNotEqual(one,scope(path:"/Applications/OtherCopy.app"))
        XCTAssertNotEqual(one,scope(team:"TEAM2"))
        XCTAssertNil(BundleProvenanceHistory.Scope.installed(subject:subject(), declaredID:"example.other", signature:signature()))
        XCTAssertNil(BundleProvenanceHistory.Scope.installed(subject:subject(), declaredID:"example.fixture", signature:signature(team:nil)))
        XCTAssertNil(BundleProvenanceHistory.Scope.installed(subject:subject(), declaredID:"example.fixture", signature:signature(validation:.failed)))
        XCTAssertNil(BundleProvenanceHistory.Scope.installed(subject:subject(), declaredID:nil, signature:signature()))
        XCTAssertEqual(one.digest.count,64)
        XCTAssertFalse(one.digest.contains("Fictional"))
    }

    func testHistoryRequiresExplicitApprovalAndRefusesIncompleteOrStaleReads() {
        var history=BundleProvenanceHistory()
        let key=scope(), a=evidence("example.com")
        XCTAssertEqual(history.record(scope:key, observation:a, explicitlyApproved:false, observedAt:now), .notApproved)
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertEqual(history.record(scope:key, observation:.unavailable, explicitlyApproved:true, observedAt:now), .unavailable)
        XCTAssertEqual(history.record(scope:key, observation:a, explicitlyApproved:true, observedAt:now), .recorded)
        XCTAssertEqual(history.record(scope:key, observation:evidence("different.example"), explicitlyApproved:true,
                                     observedAt:now.addingTimeInterval(-1)), .stale)
        XCTAssertEqual(history.history(for:key).map(\.observation),[a])
    }

    func testCoalescesOnlyConsecutiveObservationsAndBoundedScopes() {
        var history=BundleProvenanceHistory(perScope:2,globalLimit:3)
        let a=scope(), b=scope(team:"TEAM2"), c=scope(team:"TEAM3")
        let one=evidence("one.example"), two=evidence("two.example")
        XCTAssertEqual(history.record(scope:a, observation:one, explicitlyApproved:true, observedAt:now), .recorded)
        let first=history.history(for:a)[0]
        XCTAssertEqual(history.record(scope:a, observation:one, explicitlyApproved:true, observedAt:now.addingTimeInterval(1)), .unchanged)
        XCTAssertEqual(history.history(for:a)[0].id,first.id)
        XCTAssertEqual(history.history(for:a)[0].firstObserved,now)
        XCTAssertEqual(history.history(for:a)[0].lastObserved,now.addingTimeInterval(1))
        XCTAssertEqual(history.record(scope:a, observation:two, explicitlyApproved:true, observedAt:now.addingTimeInterval(2)), .recorded)
        XCTAssertEqual(history.record(scope:a, observation:one, explicitlyApproved:true, observedAt:now.addingTimeInterval(3)), .recorded)
        XCTAssertEqual(history.history(for:a).map(\.observation),[two,one])
        XCTAssertNotEqual(history.history(for:a).last?.id,first.id)
        XCTAssertEqual(history.record(scope:b, observation:one, explicitlyApproved:true, observedAt:now.addingTimeInterval(4)), .recorded)
        XCTAssertEqual(history.record(scope:c, observation:two, explicitlyApproved:true, observedAt:now.addingTimeInterval(5)), .recorded)
        XCTAssertEqual(history.entries.count,3)
        XCTAssertEqual(history.history(for:a).map(\.observation),[one])
        history.forget(b)
        XCTAssertTrue(history.history(for:b).isEmpty)
        XCTAssertEqual(history.history(for:c).count,1)
    }
    func testBoundedHistoryRoundTripAndRedactedSchema() throws {
        var history = BundleProvenanceHistory()
        let key = scope()
        let one = evidence("downloads.example.com")
        XCTAssertEqual(history.record(scope:key, observation:one, explicitlyApproved:true, observedAt:now), .recorded)
        XCTAssertEqual(history.record(scope:key, observation:one, explicitlyApproved:true, observedAt:now.addingTimeInterval(1)), .unchanged)
        let bytes = try history.encoded()
        let text = try XCTUnwrap(String(data:bytes, encoding:.utf8))
        XCTAssertFalse(text.contains("/Applications/"))
        XCTAssertFalse(text.contains("example.fixture"))
        XCTAssertFalse(text.contains("TEAM1"))
        XCTAssertEqual(try BundleProvenanceHistory.decoded(bytes), history)
        XCTAssertEqual(try BundleProvenanceHistory.decoded(try BundleProvenanceHistory().encoded()).entries, [])
    }

    func testHistoryDecodeRejectsUnsafeHostScopeVersionAndMalformedState() throws {
        var history = BundleProvenanceHistory()
        let key = scope()
        XCTAssertEqual(history.record(scope:key, observation:evidence("private.example"), explicitlyApproved:true, observedAt:now), .recorded)
        let data = try history.encoded()
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        let first = try XCTUnwrap((original["observations"] as? [[String:Any]])?.first)
        func reject(_ change: (inout [String:Any]) -> Void) throws {
            var root = original
            change(&root)
            let mutated = try JSONSerialization.data(withJSONObject:root)
            XCTAssertThrowsError(try BundleProvenanceHistory.decoded(mutated))
        }
        try reject { $0["version"] = 2 }
        for (field, value) in [("scope", "/Applications/Fictional.app" as Any),
                               ("hosts", ["example.com/private?token=secret"] as Any),
                               ("hosts", ["UPPER.example"] as Any),
                               ("sourceRecorded", false as Any),
                               ("quarantineDate", 99999999999 as Any),
                               ("firstObserved", 99999999999 as Any)] {
            try reject { root in
                var changed = first; changed[field] = value; root["observations"] = [changed]
            }
        }
        try reject { $0["observations"] = [first, first] }
        try reject { $0["observations"] = Array(repeating:first,count:201) }
        XCTAssertThrowsError(try BundleProvenanceHistory.decoded(Data(repeating:32,count:BundleProvenanceHistory.maximumEncodedBytes+1)))
        XCTAssertEqual(history.record(scope:key, observation:evidence("example.com/secret"), explicitlyApproved:true,
                                      observedAt:now.addingTimeInterval(1)), .unavailable)
    }

}
