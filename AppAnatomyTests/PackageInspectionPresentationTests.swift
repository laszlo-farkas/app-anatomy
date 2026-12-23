import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class PackageInspectionPresentationTests: XCTestCase {
    private func report(_ name: String, hash: String? = String(repeating: "a", count: 64)) -> PackageInspection {
        let url = URL(fileURLWithPath: "/private/tmp/" + name)
        return .init(url: url, kind: PackageInspection.Kind(url: url)!, size: 42, modified: nil,
                     sha256: hash, hashError: nil, provenance: .unavailable, details: "",
                     detailsComplete: false, detailsError: nil)
    }

    func testSelectionSwitchAndDismissRefuseOldReportAndApproval() throws {
        var state = PackageInspectionPresentation()
        let a = report("First.zip"), b = report("Second.pkg")
        let first = state.begin(a.url)
        XCTAssertTrue(state.publish(a, for: first))
        let approval = try XCTUnwrap(state.prepare(.virusTotal, report: a))
        let second = state.begin(b.url)
        XCTAssertFalse(state.publish(a, for: first))
        XCTAssertFalse(state.publish(a, for: second))
        XCTAssertTrue(state.publish(b, for: second))
        XCTAssertFalse(state.consume(approval, action: .virusTotal, report: b))
        let fresh = try XCTUnwrap(state.prepare(.installerTrust, report: b))
        state.invalidate()
        XCTAssertFalse(state.consume(fresh, action: .installerTrust, report: b))
        XCTAssertFalse(state.publish(b, for: second))
    }

    func testSamePathNewDigestCannotReuseOldReviewAndReviewIsOneUse() throws {
        var state = PackageInspectionPresentation()
        let a = report("Same.zip"), b = report("Same.zip", hash: String(repeating: "b", count: 64))
        let first = state.begin(a.url)
        XCTAssertTrue(state.publish(a, for: first))
        let approval = try XCTUnwrap(state.prepare(.virusTotal, report: a))
        XCTAssertFalse(state.publish(b, for: first))
        XCTAssertFalse(state.consume(approval, action: .virusTotal, report: b))
        let second = state.begin(b.url)
        XCTAssertTrue(state.publish(b, for: second))
        XCTAssertFalse(state.consume(approval, action: .virusTotal, report: a))
        let fresh = try XCTUnwrap(state.prepare(.virusTotal, report: b))
        XCTAssertFalse(state.consume(fresh, action: .installerTrust, report: b))
        XCTAssertTrue(state.consume(fresh, action: .virusTotal, report: b))
        XCTAssertFalse(state.consume(fresh, action: .virusTotal, report: b))
    }

    func testInvalidHashesAndUnreviewedActionAreRefused() throws {
        var state = PackageInspectionPresentation()
        for hash in [nil, "invalid", String(repeating: "A", count: 64)] {
            let a = report("File.pkg", hash: hash)
            let first = state.begin(a.url)
            XCTAssertTrue(state.publish(a, for: first))
            XCTAssertNil(state.prepare(.virusTotal, report: a))
            XCTAssertNil(state.prepare(.installerTrust, report: a))
        }
        let a = report("File.zip")
        let first = state.begin(a.url)
        XCTAssertTrue(state.publish(a, for: first))
        XCTAssertNil(state.prepare(.installerTrust, report: a))
        let one = try XCTUnwrap(state.prepare(.virusTotal, report: a))
        let two = try XCTUnwrap(state.prepare(.virusTotal, report: a))
        XCTAssertFalse(state.consume(one, action: .virusTotal, report: a))
        XCTAssertTrue(state.consume(two, action: .virusTotal, report: a))
    }
}
