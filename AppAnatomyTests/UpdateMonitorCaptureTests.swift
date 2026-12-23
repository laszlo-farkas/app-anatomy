import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class UpdateMonitorCaptureTests: XCTestCase {
    let identity = "com.example.UpdateFixture"
    func make(_ fixture: BundleFixture, version: String = "2.4", build: String = "24", microphone: Bool = false) throws {
        var plist: [String:Any] = ["CFBundleIdentifier":identity,"CFBundleName":"UpdateFixture",
            "CFBundleExecutable":"Main","CFBundlePackageType":"APPL",
            "CFBundleShortVersionString":version,"CFBundleVersion":build]
        if microphone { plist["NSMicrophoneUsageDescription"]="Fixture only, not a grant." }
        try fixture.infoPlist(plist)
        try fixture.file("Contents/MacOS/Main", contents:Data([0]), executable:true)
    }
    func signed(_ version: String = "2.4", _ build: String = "24", code: UInt8 = 1,
                team: String = "ABCDE12345") -> UpdateMonitorCapture.SignedVersion {
        .init(identifier:identity,team:team,version:version,build:build,
              codeDirectory:Data([code]),codeHashes:[Data([code])])
    }
    func subject(_ url: URL) throws -> BundleDownloadProvenance.Subject {
        try XCTUnwrap(.installed(url,report:url,analysis:url,downloaded:false,inspectionDate:Date()))
    }
    func approve(_ url: URL) throws -> UpdateMonitorCapture.Approval {
        let subject = try subject(url)
        let version = signed()
        return try XCTUnwrap(UpdateMonitorCapture.approve(subject:subject,
            reviewedVersion:version.version,reviewedBuild:version.build,
            reviewedSignature:version.summary(at:Date()),explicitlyApproved:true,
            verify:{ _ in .valid(version) }))
    }
    func testFreshUpdateAcrossObservationsButNotWithinObservation() async throws {
        let fixture=try BundleFixture(name:"UpdateFixture.app")
        defer{fixture.remove()}
        try make(fixture)
        let url=fixture.root.standardizedFileURL.resolvingSymlinksInPath()
        let approval=try approve(url)
        guard case .accepted(let before)=await UpdateMonitorCapture.capture(approval,stillApproved:{true},
            verify:{_ in .valid(self.signed())}) else { return XCTFail("first capture") }
        try make(fixture,version:"2.5",build:"25",microphone:true)
        try fixture.file("Contents/MacOS/Worker",contents:Data([0]),executable:true)
        guard case .accepted(let after)=await UpdateMonitorCapture.capture(approval,stillApproved:{true},
            verify:{_ in .valid(self.signed("2.5","25",code:2))}) else { return XCTFail("second capture") }
        let diff=try XCTUnwrap(UpdateMonitorEvidence.compare(before,after))
        XCTAssertTrue(diff.versionChanged)
        XCTAssertEqual(diff.declarations,.compared(added:[.init(component:".",category:"Microphone",key:"NSMicrophoneUsageDescription")],removed:[]))
        XCTAssertEqual(after.actualPermissions,.unavailable)
        XCTAssertEqual(after.observedNetworkEndpoints,.unavailable)
        var calls=0
        let changed=await UpdateMonitorCapture.capture(approval,stillApproved:{true},verify:{_ in
            calls += 1
            return .valid(self.signed("2.5","25",code:UInt8(calls)))
        })
        XCTAssertEqual(changed,.changed)
        XCTAssertEqual(calls,2)
    }
    func testReviewAndInvalidSignatureAndRevocationFailClosed() async throws {
        let fixture=try BundleFixture(name:"UpdateFixture.app")
        defer{fixture.remove()}
        try make(fixture)
        let url=fixture.root.standardizedFileURL.resolvingSymlinksInPath()
        let selected=try subject(url)
        let version=signed()
        XCTAssertNil(UpdateMonitorCapture.approve(subject:selected,reviewedVersion:"old",reviewedBuild:"24",
            reviewedSignature:version.summary(at:Date()),explicitlyApproved:true,verify:{_ in .valid(version)}))
        XCTAssertNil(UpdateMonitorCapture.approve(subject:selected,reviewedVersion:"2.4",reviewedBuild:"24",
            reviewedSignature:version.summary(at:Date()),explicitlyApproved:false,verify:{_ in XCTFail("not approved"); return .valid(version)}))
        let approval=try approve(url)
        let invalid=await UpdateMonitorCapture.capture(approval,stillApproved:{true},verify:{_ in .invalid})
        XCTAssertEqual(invalid,.invalidSignature)
        let unavailable=await UpdateMonitorCapture.capture(approval,stillApproved:{true},verify:{_ in .unavailable})
        XCTAssertEqual(unavailable,.unavailable)
        let other=await UpdateMonitorCapture.capture(approval,stillApproved:{true},verify:{_ in .valid(self.signed(team:"OTHER12345"))})
        XCTAssertEqual(other,.signingIdentityChanged)
        var allowed=true
        let revoked=await UpdateMonitorCapture.capture(approval,stillApproved:{allowed},verify:{_ in
            allowed=false; return .valid(version)
        })
        XCTAssertEqual(revoked,.notApproved)
        // The real offline verifier must never accept this unsigned fixture.
        if case .valid=UpdateMonitorCapture.verifyOffline(url){ XCTFail("unsigned fixture accepted") }
    }
    func testPhysicalRootReplacementDuringCaptureIsRefused() async throws {
        let fixture=try BundleFixture(name:"UpdateFixture.app")
        defer{fixture.remove()}
        try make(fixture)
        let url=fixture.root.standardizedFileURL.resolvingSymlinksInPath()
        let approval=try approve(url)
        let moved=url.deletingLastPathComponent().appendingPathComponent("Moved.app")
        defer{try? FileManager.default.removeItem(at:moved)}
        let result=await UpdateMonitorCapture.capture(approval,stillApproved:{true},verify:{_ in
            do {
                try FileManager.default.moveItem(at:url,to:moved)
                try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
            } catch { XCTFail("fixture replacement failed: \(error)") }
            return .valid(self.signed())
        })
        XCTAssertEqual(result,.changed)
    }
    func testPreviouslySignedPublicArtifactAndTamperedPrivateCopy() async throws {
        guard let path=ProcessInfo.processInfo.environment["APP_ANATOMY_UPDATE_MONITOR_FIXTURE"],
              path.hasPrefix("/"), path.hasSuffix(".app") else {
            throw XCTSkip("Set APP_ANATOMY_UPDATE_MONITOR_FIXTURE to the already verified public artifact.")
        }
        let url=URL(fileURLWithPath:path).standardizedFileURL.resolvingSymlinksInPath()
        guard case .valid(let original)=UpdateMonitorCapture.verifyOffline(url),
              original.identifier=="com.laszlo-farkas.appanatomy", original.team=="CNC5873L5X", original.version=="0.1.3" else {
            return XCTFail("Previously notarized release failed the local verifier")
        }
        XCTAssertEqual(original.identifier,"com.laszlo-farkas.appanatomy")
        XCTAssertEqual(original.version,"0.1.3")
        let selection=try subject(url)
        let approved=try XCTUnwrap(UpdateMonitorCapture.approve(subject:selection,
            reviewedVersion:original.version,reviewedBuild:original.build,
            reviewedSignature:original.summary(at:Date()),explicitlyApproved:true))
        guard case .accepted(let evidence)=await UpdateMonitorCapture.capture(approved,stillApproved:{true}) else {
            return XCTFail("Public signed capture refused")
        }
        XCTAssertEqual(evidence.version,"0.1.3")
        XCTAssertEqual(evidence.localSignature,.valid)
        XCTAssertEqual(evidence.rootCapabilities,original.rootCapabilities)
        XCTAssertEqual(evidence.actualPermissions,.unavailable)
        XCTAssertEqual(evidence.observedNetworkEndpoints,.unavailable)
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("aa-update-monitor-copy-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? FileManager.default.removeItem(at:directory)}
        let copy=directory.appendingPathComponent("App Anatomy.app").standardizedFileURL.resolvingSymlinksInPath()
        try FileManager.default.copyItem(at:url,to:copy)
        XCTAssertEqual(UpdateMonitorCapture.verifyOffline(copy),.valid(original))
        let copyApproved=try XCTUnwrap(UpdateMonitorCapture.approve(subject:try subject(copy),
            reviewedVersion:original.version,reviewedBuild:original.build,
            reviewedSignature:original.summary(at:Date()),explicitlyApproved:true))
        let plist=copy.appendingPathComponent("Contents/Info.plist")
        var data=try XCTUnwrap(PropertyListSerialization.propertyList(from:Data(contentsOf:plist),format:nil) as? [String:Any])
        data["CFBundleShortVersionString"]="999.0"
        try PropertyListSerialization.data(fromPropertyList:data,format:.xml,options:0).write(to:plist)
        let rejected=await UpdateMonitorCapture.capture(copyApproved,stillApproved:{true})
        XCTAssertEqual(rejected,.invalidSignature)
        XCTAssertEqual(UpdateMonitorCapture.verifyOffline(url),.valid(original))
        print("Previously signed 0.1.3: offline capture accepted; tampered private copy refused, original unchanged.")
    }

}
