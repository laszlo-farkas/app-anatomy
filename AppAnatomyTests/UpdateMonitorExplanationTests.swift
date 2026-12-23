import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class UpdateMonitorExplanationTests: XCTestCase {
    private func comparison() -> UpdateMonitorEvidence.Change {
        .init(previousVersion:"private-version-injection",currentVersion:"other-version",previousBuild:"24",currentBuild:"25",
              components:.compared(added:[.init(path:"private-path-injection",kind:"opaque-kind")],removed:[]),
              declarations:.compared(added:[.init(component:"private-id",category:"Microphone",key:"NSMicrophoneUsageDescription"),
                                            .init(component:".",category:"unknown-prompt-injection",key:"fake")],removed:[]),
              launchd:.notComparable,localSignature:.valid,rootCodeFingerprint:.changed,
              rootCapabilities:.notComparable)
    }

    func testBoundedPromptAndEvidenceOnlyRendering() throws {
        let input=try XCTUnwrap(UpdateMonitorExplanation.input(comparison()))
        XCTAssertEqual(input.eligible,[.privacy,.components,.signature])
        XCTAssertTrue(input.prompt.contains("Microphone"))
        for privateText in ["private-version","private-path","private-id","opaque-kind","unknown-prompt","NSMicrophoneUsageDescription"] {
            XCTAssertFalse(input.prompt.contains(privateText))
        }
        XCTAssertNil(input.review(.backgroundJobs))
        let review=try XCTUnwrap(input.review(.privacy))
        XCTAssertTrue(review.explanation.contains("2 added, 0 removed"))
        XCTAssertTrue(review.explanation.contains("not an actual permission grant"))
        XCTAssertTrue(review.otherFacts.contains(where:{$0.contains("insufficient comparable evidence")}))
        XCTAssertTrue(review.otherFacts.contains(where:{$0.contains("not a malware")}))
    }

    func testUnavailableDoesNotInvokeModelAndUnsupportedFocusFailsClosed() async throws {
        let input=try XCTUnwrap(UpdateMonitorExplanation.input(comparison()))
        let disabled=await UpdateMonitorExplanation.explain(input,available:false){_ in XCTFail("No invocation when disabled"); return .privacy}
        XCTAssertEqual(disabled,.unavailable)
        let rejected=await UpdateMonitorExplanation.explain(input,available:true){_ in .capabilities}
        XCTAssertEqual(rejected,.rejected)
        let valid=await UpdateMonitorExplanation.explain(input,available:true){_ in .privacy}
        XCTAssertEqual(valid,.explained(try XCTUnwrap(input.review(.privacy))))
        let failed=await UpdateMonitorExplanation.explain(input,available:true){_ in throw CocoaError(.fileReadUnknown)}
        XCTAssertEqual(failed,.failed)
    }

    func testNoChangesKeepsCoverageAsOnlyEligibleFocus() throws {
        let comparison=UpdateMonitorEvidence.Change(previousVersion:nil,currentVersion:nil,previousBuild:nil,currentBuild:nil,
              components:.compared(added:[],removed:[]),declarations:.notComparable,launchd:.notComparable,
              localSignature:.valid,rootCodeFingerprint:.unchanged,rootCapabilities:.notComparable)
        let input=try XCTUnwrap(UpdateMonitorExplanation.input(comparison))
        XCTAssertEqual(input.eligible,[.coverage])
        XCTAssertNotNil(input.review(.coverage))
        XCTAssertNil(input.review(.signature))
    }

    func testOptionalRealOnDeviceModelFictionalComparison() async throws {
        guard ProcessInfo.processInfo.environment["AA_TEST_LOCAL_APPLE_INTELLIGENCE"]=="1" else {
            throw XCTSkip("Explicit synthetic on-device model smoke only")
        }
        let input=try XCTUnwrap(UpdateMonitorExplanation.input(comparison()))
        guard UpdateMonitorExplanation.available else{throw XCTSkip("Apple Intelligence is unavailable")}
        let result=await UpdateMonitorExplanation.explain(input)
        guard case .explained(let review)=result else{return XCTFail("Local structured generation did not return valid evidence focus: \(result)")}
        XCTAssertEqual(input.review(review.focus),review)
    }
}
