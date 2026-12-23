import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class UpdateMonitorEvidenceTests: XCTestCase {
    let identity = "com.example.UpdateFixture"
    func create(_ fixture: BundleFixture, version: String, build: String, microphone: Bool) throws {
        var plist: [String:Any] = ["CFBundleIdentifier":identity,"CFBundleName":"UpdateFixture",
            "CFBundleExecutable":"Main","CFBundlePackageType":"APPL",
            "CFBundleShortVersionString":version,"CFBundleVersion":build]
        if microphone { plist["NSMicrophoneUsageDescription"]="Raw purpose fixture, not stored." }
        try fixture.infoPlist(plist)
        try fixture.file("Contents/MacOS/Main", contents:Data([0]), executable:true)
    }
    func signature(_ date: Date, team: String = "ABCDE12345", validation: CodeSignature.Validation = .passed) -> CodeSignature {
        .init(presence:.signed, validation:validation, identifier:identity, teamID:team,
              certificates:[], hardenedRuntime:.unknown, sandbox:.unknown, entitlements:[],
              rawEntitlements:nil, distribution:.unknown, issue:nil, inspectedAt:date)
    }
    struct Inputs {
        let subject: BundleDownloadProvenance.Subject
        let report: AnatomyReport
        let bundle: BundleAnatomy
        let privacy: PrivacyInspection
        let signature: CodeSignature
        let scope: UpdateMonitorEvidence.Scope
        func project(approved: UpdateMonitorEvidence.Scope?) -> UpdateMonitorEvidence.Projection {
            UpdateMonitorEvidence.project(approvedScope:approved,subject:subject,report:report,
                bundle:bundle,privacy:privacy,signature:signature)
        }
    }
    func inspect(_ fixture: BundleFixture, limited: Bool = false,
                 team: String = "ABCDE12345") async throws -> Inputs {
        let url = fixture.root.standardizedFileURL.resolvingSymlinksInPath()
        let report = try AnatomyEngine().inspect(at:url)
        let signature = signature(report.inspectedAt,team:team)
        var analyzer = BundleAnalyzer()
        if limited { analyzer.maximumComponents = 1 }
        let bundle = await analyzer.analyze(report:report,signature:signature)
        let options = PrivacyInspector.Options(maximumComponents:limited ? 1 : 120,
                                               maximumDepth:4,readsCapabilities:false)
        let privacy = try PrivacyInspector(options:options).inspect(at:url,signature:signature)
        let subject = try XCTUnwrap(BundleDownloadProvenance.Subject.installed(url, report:report.root.url,
            analysis:bundle.url,downloaded:false,inspectionDate:report.inspectedAt))
        let scope = try XCTUnwrap(UpdateMonitorEvidence.Scope.installed(subject:subject,
            declaredID:identity,signature:signature))
        return .init(subject:subject,report:report,bundle:bundle,privacy:privacy,signature:signature,scope:scope)
    }
    func accepted(_ inputs: Inputs) throws -> UpdateMonitorEvidence {
        guard case .accepted(let snapshot) = inputs.project(approved:inputs.scope) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return snapshot
    }

    func testRealSyntheticUpdateReportsNewDeclarationAndNewComponentWithoutPermissionOrNetworkInference() async throws {
        let fixture = try BundleFixture(name:"UpdateFixture.app")
        defer {fixture.remove()}
        try create(fixture,version:"2.4",build:"24",microphone:false)
        let before = try accepted(await inspect(fixture))
        try create(fixture,version:"2.5",build:"25",microphone:true)
        try fixture.file("Contents/MacOS/Worker",contents:Data([0]),executable:true)
        try fixture.infoPlist(["Label":"com.example.job","BundleProgram":"Contents/MacOS/Worker"],
                              at:"Contents/Library/LaunchAgents/job.plist")
        let after = try accepted(await inspect(fixture))
        let result = try XCTUnwrap(UpdateMonitorEvidence.compare(before,after))
        XCTAssertTrue(result.versionChanged)
        XCTAssertTrue(result.buildChanged)
        XCTAssertEqual(result.components,.compared(added:[.init(path:"Contents/MacOS/Worker",kind:"Executable")],removed:[]))
        XCTAssertEqual(result.declarations,.compared(added:[.init(component:".",category:"Microphone",key:"NSMicrophoneUsageDescription")],removed:[]))
        XCTAssertEqual(result.launchd,.compared(added:[.init(path:"Contents/Library/LaunchAgents/job.plist",
            label:"com.example.job",kind:"Launch Agent",bundledProgram:"Contents/MacOS/Worker")],removed:[]))
        XCTAssertEqual(result.localSignature,.valid) // Synthetic signed metadata only in this test.
        XCTAssertEqual(result.actualPermissions,.notComparable)
        XCTAssertEqual(result.observedNetworkEndpoints,.notComparable)
        XCTAssertEqual(result.signingCapabilities,.notComparable)
        XCTAssertFalse(String(describing:after).contains("Raw purpose fixture"))
        XCTAssertFalse(String(describing:after).contains(fixture.root.path))
        XCTAssertNil(UpdateMonitorEvidence.compare(after,before))
        XCTAssertNil(UpdateMonitorEvidence.compare(after,after))
    }

    func testApprovalIdentityAndUnavailableSectionsCannotBeMistakenForAbsence() async throws {
        let fixture = try BundleFixture(name:"UpdateFixture.app")
        defer {fixture.remove()}
        try create(fixture,version:"2.4",build:"24",microphone:true)
        let original = try await inspect(fixture)
        XCTAssertEqual(original.project(approved:nil),.notApproved)
        let before = try accepted(original)
        try fixture.nestedBundle("Contents/PlugIns/Helper.appex", identifier:"com.example.Helper",executable:nil)
        let partial = try await inspect(fixture,limited:true)
        let after = try accepted(partial)
        let result = try XCTUnwrap(UpdateMonitorEvidence.compare(before,after))
        XCTAssertEqual(result.components,.notComparable)
        XCTAssertEqual(result.declarations,.notComparable)
        XCTAssertFalse(result.versionChanged)
        let otherTeam = try await inspect(fixture,team:"ZZZZZ99999")
        XCTAssertEqual(otherTeam.project(approved:original.scope),.notApproved)
        XCTAssertNil(UpdateMonitorEvidence.compare(before,try accepted(otherTeam)))
        let otherLocation = try BundleFixture(name:"UpdateFixture.app")
        defer {otherLocation.remove()}
        try create(otherLocation,version:"2.5",build:"25",microphone:true)
        let another = try await inspect(otherLocation)
        XCTAssertEqual(another.project(approved:original.scope),.notApproved)
        XCTAssertNil(UpdateMonitorEvidence.compare(before,try accepted(another)))
        let rejected = UpdateMonitorEvidence.project(approvedScope:original.scope,subject:original.subject,
            report:original.report,bundle:original.bundle,privacy:original.privacy,
            signature:signature(original.subject.inspectionDate,validation:.failed))
        XCTAssertEqual(rejected,.signingIdentityUnverified)
        let wrongReport = UpdateMonitorEvidence.project(approvedScope:original.scope,subject:original.subject,
            report:partial.report,bundle:original.bundle,privacy:original.privacy,signature:original.signature)
        XCTAssertEqual(wrongReport,.mismatchedInspection)
    }

    func testMissingPrivacySectionAndSameVersionStructuralChange() async throws {
        let fixture = try BundleFixture(name:"UpdateFixture.app")
        defer {fixture.remove()}
        try create(fixture,version:"2.4",build:"24",microphone:true)
        let before = try accepted(await inspect(fixture))
        try fixture.file("Contents/MacOS/Another",contents:Data([0]),executable:true)
        let inputs = try await inspect(fixture)
        let outcome = UpdateMonitorEvidence.project(approvedScope:inputs.scope,subject:inputs.subject,
            report:inputs.report,bundle:inputs.bundle,privacy:nil,signature:inputs.signature)
        guard case .accepted(let after) = outcome else { return XCTFail("Missing privacy section does not reject other evidence") }
        let result = try XCTUnwrap(UpdateMonitorEvidence.compare(before,after))
        XCTAssertFalse(result.versionChanged)
        XCTAssertEqual(result.declarations,.notComparable)
        XCTAssertEqual(result.components,.compared(added:[.init(path:"Contents/MacOS/Another",kind:"Executable")],removed:[]))
    }
}
