import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class UpdateMonitorHistoryStoreTests: XCTestCase {
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var value = true
        func active() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
        func revoke() { lock.lock(); value = false; lock.unlock() }
    }

    private func parent() throws -> URL {
        let directory = URL(fileURLWithPath:"/private/tmp/monitor-store-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        return directory
    }

    private func synthetic(_ fixture: BundleFixture) throws -> (URL,UpdateMonitorCapture.SignedVersion) {
        let identifier = "com.example.MonitorStoreFixture"
        try fixture.infoPlist(["CFBundleIdentifier":identifier,"CFBundleName":"Fixture",
          "CFBundleExecutable":"Main","CFBundlePackageType":"APPL",
          "CFBundleShortVersionString":"2.4","CFBundleVersion":"24"])
        try fixture.file("Contents/MacOS/Main",contents:Data([0]),executable:true)
        return (fixture.root.standardizedFileURL.resolvingSymlinksInPath(),
            .init(identifier:identifier,team:"ABCDE12345",version:"2.4",build:"24",
                  codeDirectory:Data([1]),codeHashes:[Data([1])]))
    }

    private func approval(_ url: URL,_ signed: UpdateMonitorCapture.SignedVersion) throws -> UpdateMonitorCapture.Approval {
        let subject=try XCTUnwrap(BundleDownloadProvenance.Subject.installed(url,report:url,analysis:url,
            downloaded:false,inspectionDate:Date()))
        return try XCTUnwrap(UpdateMonitorCapture.approve(subject:subject,reviewedVersion:signed.version,
              reviewedBuild:signed.build,reviewedSignature:signed.summary(at:Date()),explicitlyApproved:true,
              verify:{_ in .valid(signed)}))
    }

    func testReadDeniedGenerationAndScopedRoundTrip() async throws {
        let parent=try parent(); defer {try? FileManager.default.removeItem(at:parent)}
        let directory=parent.appendingPathComponent("private",isDirectory:true)
        let store=UpdateMonitorHistoryStore(directory:directory)
        let fixture=try BundleFixture(name:"MonitorStore.app"); defer{fixture.remove()}
        let (url,signed)=try synthetic(fixture)
        let a=try approval(url,signed), later=try approval(url,signed)
        XCTAssertEqual(a.scope,later.scope)
        XCTAssertNotEqual(a,later)
        let result=await UpdateMonitorCapture.captureAttempt(a,stillApproved:{true},verify:{_ in .valid(signed)})
        let attempt=try XCTUnwrap(result)
        XCTAssertTrue(try store.load().snapshots(for:a.scope).isEmpty)
        XCTAssertEqual(try store.record(attempt,approval:nil,stillApproved:{true}),.notApproved)
        XCTAssertEqual(try store.record(attempt,approval:later,stillApproved:{true}),.notApproved)
        XCTAssertEqual(try store.record(attempt,approval:a,stillApproved:{false}),.notApproved)
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.path))
        XCTAssertEqual(try store.record(attempt,approval:a,stillApproved:{true}),.recorded)
        let other=UpdateMonitorHistoryStore(directory:directory)
        let before=try other.load()
        XCTAssertEqual(before.snapshots(for:a.scope).count,1)
        XCTAssertEqual(try store.record(attempt,approval:a,stillApproved:{true}),.stale)
        let failedResult=await UpdateMonitorCapture.captureAttempt(a,stillApproved:{true},verify:{_ in .invalid})
        let failed=try XCTUnwrap(failedResult)
        XCTAssertEqual(try store.record(failed,approval:a,stillApproved:{true}),.failedAttemptRecorded)
        XCTAssertEqual(try other.load().latestAttempt(for:a.scope)?.status,.invalidSignature)
        XCTAssertEqual(try other.load().snapshots(for:a.scope),before.snapshots(for:a.scope))
        let second=try BundleFixture(name:"MonitorStoreOther.app"); defer{second.remove()}
        let (url2,signed2)=try synthetic(second), b=try approval(url2,signed2)
        let outcome2=await UpdateMonitorCapture.captureAttempt(b,stillApproved:{true},verify:{_ in .valid(signed2)})
        XCTAssertEqual(try store.record(XCTUnwrap(outcome2),approval:b,stillApproved:{true}),.recorded)
        for file in [directory,directory.appendingPathComponent("observations.json"),directory.appendingPathComponent("observations.lock")] {
            var st=stat(); XCTAssertEqual(lstat(file.path,&st),0)
            XCTAssertEqual(st.st_uid,geteuid()); XCTAssertEqual(st.st_mode & 0o077,0)
        }
        try store.forget(a.scope,explicitlyApproved:false)
        XCTAssertNotNil(try other.load().latestAttempt(for:a.scope))
        try store.forget(a.scope,explicitlyApproved:true)
        XCTAssertNil(try other.load().latestAttempt(for:a.scope))
        XCTAssertEqual(try other.load().snapshots(for:b.scope).count,1)
    }

    func testRevocationAtAtomicBoundaryAndLockCorruptionRefusal() async throws {
        let parent=try parent(); defer{try? FileManager.default.removeItem(at:parent)}
        let directory=parent.appendingPathComponent("private",isDirectory:true)
        let store=UpdateMonitorHistoryStore(directory:directory)
        let fixture=try BundleFixture(name:"MonitorStore.app"); defer{fixture.remove()}
        let (url,signed)=try synthetic(fixture), a=try approval(url,signed)
        let firstResult=await UpdateMonitorCapture.captureAttempt(a,stillApproved:{true},verify:{_ in .valid(signed)})
        XCTAssertEqual(try store.record(XCTUnwrap(firstResult),approval:a,stillApproved:{true}),.recorded)
        let data=directory.appendingPathComponent("observations.json")
        let original=try Data(contentsOf:data)
        let nextResult=await UpdateMonitorCapture.captureAttempt(a,stillApproved:{true},verify:{_ in .invalid})
        let next=try XCTUnwrap(nextResult)
        let gate=Gate()
        let revoked=UpdateMonitorHistoryStore(directory:directory,beforeCommit:{gate.revoke()})
        XCTAssertEqual(try revoked.record(next,approval:a,stillApproved:{gate.active()}),.notApproved)
        XCTAssertEqual(try Data(contentsOf:data),original)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath:directory.path)),["observations.json","observations.lock"])
        let cancelStore=UpdateMonitorHistoryStore(directory:directory,beforeCommit:{
            withUnsafeCurrentTask { $0?.cancel() }
        })
        let cancelled=await Task.detached {
            do {
                _=try cancelStore.record(next,approval:a,stillApproved:{true})
                return false
            } catch is CancellationError { return true }
            catch { return false }
        }.value
        XCTAssertTrue(cancelled)
        XCTAssertEqual(try Data(contentsOf:data),original)
        let lock=open(directory.appendingPathComponent("observations.lock").path,O_RDWR | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(lock,0)
        defer {close(lock)}
        XCTAssertEqual(flock(lock,LOCK_EX | LOCK_NB),0)
        XCTAssertThrowsError(try store.record(next,approval:a,stillApproved:{true})) { error in
            XCTAssertEqual(error as? LocalObservationStoreError,.busy)
        }
        XCTAssertEqual(flock(lock,LOCK_UN),0)
        let broken=Data("not canonical history".utf8)
        try broken.write(to:data)
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.record(next,approval:a,stillApproved:{true}))
        XCTAssertEqual(try Data(contentsOf:data),broken)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath:directory.path)),["observations.json","observations.lock"])
    }

    func testRealSignedReleasePrivateStoreReopen() async throws {
        guard let path=ProcessInfo.processInfo.environment["APP_ANATOMY_UPDATE_MONITOR_FIXTURE"],
          path.hasPrefix("/"), path.hasSuffix(".app") else{
            throw XCTSkip("Set APP_ANATOMY_UPDATE_MONITOR_FIXTURE to already verified public artifact")
        }
        let url=URL(fileURLWithPath:path).standardizedFileURL.resolvingSymlinksInPath()
        guard case .valid(let verified)=UpdateMonitorCapture.verifyOffline(url),
              verified.identifier=="com.laszlo-farkas.appanatomy", verified.team=="CNC5873L5X", verified.version=="0.1.3" else{return XCTFail("real release")}
        let subject=try XCTUnwrap(BundleDownloadProvenance.Subject.installed(url,report:url,analysis:url,downloaded:false,inspectionDate:Date()))
        let approved=try XCTUnwrap(UpdateMonitorCapture.approve(subject:subject,reviewedVersion:verified.version,
            reviewedBuild:verified.build,reviewedSignature:verified.summary(at:Date()),explicitlyApproved:true))
        let result=await UpdateMonitorCapture.captureAttempt(approved,stillApproved:{true})
        let attempt=try XCTUnwrap(result)
        let parent=try parent(); defer{try? FileManager.default.removeItem(at:parent)}
        let directory=parent.appendingPathComponent("private",isDirectory:true)
        let store=UpdateMonitorHistoryStore(directory:directory)
        XCTAssertEqual(try store.record(attempt,approval:approved,stillApproved:{true}),.recorded)
        let reopened=try UpdateMonitorHistoryStore(directory:directory).load()
        guard case .accepted(let evidence)=attempt.outcome else {return XCTFail("capture")}
        XCTAssertEqual(reopened.snapshots(for:approved.scope),[evidence])
        let content=try String(contentsOf:directory.appendingPathComponent("observations.json"),encoding:.utf8)
        XCTAssertFalse(content.contains(url.path)); XCTAssertFalse(content.contains(verified.team))
        XCTAssertEqual(UpdateMonitorCapture.verifyOffline(url),.valid(verified))
        try store.forget(approved.scope,explicitlyApproved:true)
        XCTAssertTrue(try store.load().snapshots(for:approved.scope).isEmpty)
        print("Real signed 0.1.3: approved isolated private store survives reopen and scoped clear.")
    }
}
