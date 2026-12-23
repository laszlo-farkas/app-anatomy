import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class UpdateMonitorEnrollmentTests: XCTestCase {
    final class Gate: @unchecked Sendable {
        private let lock=NSLock()
        private var value=true
        func active()->Bool { lock.lock(); defer{lock.unlock()}; return value }
        func revoke(){ lock.lock(); value=false; lock.unlock() }
    }

    private func signed(team:String="ABCDE12345",version:String="2.4")->UpdateMonitorCapture.SignedVersion {
        .init(identifier:"com.example.Enrollment",team:team,version:version,build:"24",
              codeDirectory:Data([1]),codeHashes:[Data([1])])
    }
    private func approval(_ url:URL,_ signed:UpdateMonitorCapture.SignedVersion,
                          real:Bool=false)throws->UpdateMonitorCapture.Approval {
        let subject=try XCTUnwrap(BundleDownloadProvenance.Subject.installed(url,report:url,analysis:url,
                                  downloaded:false,inspectionDate:Date()))
        return try XCTUnwrap(UpdateMonitorCapture.approve(subject:subject,reviewedVersion:signed.version,
              reviewedBuild:signed.build,reviewedSignature:signed.summary(at:Date()),explicitlyApproved:true,
              verify:{ real ? UpdateMonitorCapture.verifyOffline($0) : .valid(signed) }))
    }
    private func parent()throws->URL {
        let root=URL(fileURLWithPath:"/private/tmp/monitor-enrollment-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        return root
    }
    private func fixtureURL(_ fixture:BundleFixture)->URL { fixture.root.standardizedFileURL.resolvingSymlinksInPath() }

    func testExplicitRegistryAndStrictCodec()throws {
        let fixture=try BundleFixture(name:"Enrollment.app"); defer{fixture.remove()}
        let url=fixtureURL(fixture), a=try approval(url,signed())
        var registry=UpdateMonitorEnrollment()
        let date=Date(timeIntervalSinceReferenceDate:800_000_000)
        XCTAssertEqual(registry.enroll(a,explicitlyApproved:false,at:date),.notApproved)
        XCTAssertEqual(registry.enroll(nil,explicitlyApproved:true,at:date),.notApproved)
        guard case .enrolled(let first)=registry.enroll(a,explicitlyApproved:true,at:date) else {return XCTFail("enroll")}
        XCTAssertEqual(registry.enroll(a,explicitlyApproved:true,at:date),.alreadyEnrolled)
        XCTAssertEqual(registry.enroll(try approval(url,signed(team:"OTHER12345")),explicitlyApproved:true,at:date),.conflictingPath)
        let bytes=try registry.encoded()
        XCTAssertEqual(try UpdateMonitorEnrollment.decoded(bytes),registry)
        let json=try XCTUnwrap(String(data:bytes,encoding:.utf8))
        XCTAssertFalse(json.contains("com.example.Enrollment"))
        XCTAssertFalse(json.contains("ABCDE12345"))
        XCTAssertThrowsError(try UpdateMonitorEnrollment.decoded(Data(json.replacingOccurrences(of:"\"version\":2",with:"\"unexpected\":true,\"version\":2").utf8)))
        XCTAssertThrowsError(try UpdateMonitorEnrollment.decoded(Data(json.replacingOccurrences(of:first.scopeDigest,with:"not-a-digest").utf8)))
        XCTAssertThrowsError(try UpdateMonitorEnrollment.decoded(Data(json.replacingOccurrences(of:first.path,with:"/private/tmp/../Enrollment.app").utf8)))
        XCTAssertThrowsError(try UpdateMonitorEnrollment.decoded(Data(json.replacingOccurrences(of:"\"version\":2",with:"\"version\":1").utf8)))
        XCTAssertTrue(first.isDue(at:date,lastAttempt:nil))
        XCTAssertFalse(first.isDue(at:date.addingTimeInterval(-1),lastAttempt:nil))
        XCTAssertFalse(first.isDue(at:date.addingTimeInterval(3599),lastAttempt:date))
        XCTAssertTrue(first.isDue(at:date.addingTimeInterval(3600),lastAttempt:date))
        XCTAssertFalse(first.isDue(at:date,lastAttempt:date.addingTimeInterval(1)))
        XCTAssertFalse(registry.revoke(first,explicitlyApproved:false))
        XCTAssertTrue(registry.revoke(first,explicitlyApproved:true))
        guard case .enrolled(let second)=registry.enroll(a,explicitlyApproved:true,at:date) else {return XCTFail("re-enroll")}
        XCTAssertNotEqual(first.id,second.id)
        XCTAssertFalse(registry.revoke(first,explicitlyApproved:true))
        XCTAssertTrue(registry.contains(second))
    }

    func testPrivateReopenResumeAndRevocation()async throws {
        let root=try parent(); defer {try? FileManager.default.removeItem(at:root)}
        let directory=root.appendingPathComponent("registry",isDirectory:true)
        let store=UpdateMonitorEnrollmentStore(directory:directory)
        let fixture=try BundleFixture(name:"Enrollment.app"); defer{fixture.remove()}
        let url=fixtureURL(fixture), a=try approval(url,signed())
        XCTAssertTrue(try store.load().entries.isEmpty)
        XCTAssertEqual(try store.enroll(a,explicitlyApproved:false,stillApproved:{true}),.notApproved)
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.path))
        guard case .enrolled(let entry)=try store.enroll(a,explicitlyApproved:true,stillApproved:{true}) else{return XCTFail("enroll")}
        let reopened=UpdateMonitorEnrollmentStore(directory:directory)
        XCTAssertTrue(reopened.isCurrent(entry))
        let file=directory.appendingPathComponent("observations.json")
        let bytes=try Data(contentsOf:file)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath:file.path)[.posixPermissions] as? NSNumber)?.intValue,0o600)
        XCTAssertNil(reopened.resume(entry,stillAllowed:{false},verify:{_ in XCTFail("not allowed"); return .invalid}))
        XCTAssertNil(reopened.resume(entry,stillAllowed:{true},verify:{_ in .valid(self.signed(team:"OTHER12345"))}))
        XCTAssertNil(reopened.resume(entry,stillAllowed:{true},verify:{_ in .invalid}))
        let resumed=try XCTUnwrap(reopened.resume(entry,stillAllowed:{true},verify:{_ in .valid(self.signed(version:"2.5"))}))
        XCTAssertEqual(resumed.scope,a.scope)
        XCTAssertNotEqual(resumed,a)
        XCTAssertFalse(try reopened.revoke(entry,explicitlyApproved:false))
        XCTAssertEqual(try Data(contentsOf:file),bytes)
        let gate=Gate()
        let interrupted=UpdateMonitorEnrollmentStore(directory:directory,beforeCommit:{gate.revoke()})
        let other=try BundleFixture(name:"Other.app"); defer{other.remove()}
        XCTAssertEqual(try interrupted.enroll(try approval(fixtureURL(other),signed()),explicitlyApproved:true,
                                            stillApproved:{gate.active()}),.notApproved)
        XCTAssertEqual(try Data(contentsOf:file),bytes)
        XCTAssertTrue(try reopened.revoke(entry,explicitlyApproved:true))
        XCTAssertNil(reopened.resume(entry,stillAllowed:{true},verify:{_ in XCTFail("revoked"); return .invalid}))
        guard case .enrolled(let next)=try reopened.enroll(a,explicitlyApproved:true,stillApproved:{true}) else{return XCTFail("re-enroll")}
        XCTAssertFalse(try reopened.revoke(entry,explicitlyApproved:true))
        XCTAssertTrue(reopened.isCurrent(next))
        let shifted=url.deletingLastPathComponent().appendingPathComponent("Shifted.app")
        defer{try? FileManager.default.removeItem(at:shifted)}
        try FileManager.default.moveItem(at:url,to:shifted)
        try FileManager.default.createSymbolicLink(at:url,withDestinationURL:shifted)
        XCTAssertNil(reopened.resume(next,stillAllowed:{true},verify:{ _ in XCTFail("alias must fail before verification"); return .invalid }))
        try FileManager.default.removeItem(at:url)
        try FileManager.default.moveItem(at:shifted,to:url)
        XCTAssertNotNil(reopened.resume(next,stillAllowed:{true},verify:{ _ in .valid(self.signed()) }))
        // A corrupt store refuses reuse and cannot be silently overwritten.
        let corrupt=Data("{}".utf8)
        try corrupt.write(to:file)
        XCTAssertFalse(reopened.isCurrent(next))
        XCTAssertThrowsError(try reopened.enroll(a,explicitlyApproved:true,stillApproved:{true}))
        XCTAssertEqual(try Data(contentsOf:file),corrupt)
    }

    func testRealSignedReleaseRestoredWithoutStartingApp()throws {
        guard let path=ProcessInfo.processInfo.environment["APP_ANATOMY_UPDATE_MONITOR_FIXTURE"],
              path.hasPrefix("/"), path.hasSuffix(".app") else{
            throw XCTSkip("Set APP_ANATOMY_UPDATE_MONITOR_FIXTURE to already verified public artifact")
        }
        let url=URL(fileURLWithPath:path).standardizedFileURL.resolvingSymlinksInPath()
        guard case .valid(let original)=UpdateMonitorCapture.verifyOffline(url),
              original.identifier=="com.laszlo-farkas.appanatomy", original.team=="CNC5873L5X", original.version=="0.1.3" else{return XCTFail("signed fixture")}
        XCTAssertEqual(original.identifier,"com.laszlo-farkas.appanatomy")
        let root=try parent(); defer {try? FileManager.default.removeItem(at:root)}
        let directory=root.appendingPathComponent("registry",isDirectory:true)
        let store=UpdateMonitorEnrollmentStore(directory:directory)
        let a=try approval(url,original,real:true)
        guard case .enrolled(let entry)=try store.enroll(a,explicitlyApproved:true,stillApproved:{true}) else{return XCTFail("enroll")}
        let reopened=UpdateMonitorEnrollmentStore(directory:directory)
        XCTAssertEqual(try XCTUnwrap(reopened.resume(entry,stillAllowed:{true})).scope,a.scope)
        XCTAssertTrue(try reopened.revoke(entry,explicitlyApproved:true))
        XCTAssertNil(reopened.resume(entry,stillAllowed:{true}))
        XCTAssertEqual(UpdateMonitorCapture.verifyOffline(url),.valid(original))
    }
}
