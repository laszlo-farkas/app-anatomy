import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

@MainActor final class UpdateMonitorSessionTests: XCTestCase {
    final class Verifier: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UpdateMonitorCapture.Verification
        init(_ value: UpdateMonitorCapture.Verification) { self.value=value }
        func read(_ url: URL) -> UpdateMonitorCapture.Verification { lock.lock(); defer{lock.unlock()}; return value }
        func replace(_ value: UpdateMonitorCapture.Verification) {lock.lock(); self.value=value; lock.unlock()}
    }

    private func signed(_ version:String="2.4", _ build:String="24", team:String="TEAM123456") -> UpdateMonitorCapture.SignedVersion {
        .init(identifier:"com.example.MonitorSessionFixture",team:team,version:version,build:build,
              codeDirectory:Data([1]),codeHashes:[Data([1])])
    }
    private func setup(_ fixture: BundleFixture, _ version:String="2.4", _ build:String="24", mic:Bool=false) throws -> URL {
        var info:[String:Any]=["CFBundleIdentifier":"com.example.MonitorSessionFixture","CFBundleName":"Fixture",
            "CFBundleExecutable":"Main","CFBundlePackageType":"APPL",
            "CFBundleShortVersionString":version,"CFBundleVersion":build]
        if mic {info["NSMicrophoneUsageDescription"]="Fixture only"}
        try fixture.infoPlist(info)
        try fixture.file("Contents/MacOS/Main",contents:Data([0]),executable:true)
        return fixture.root.standardizedFileURL.resolvingSymlinksInPath()
    }
    private func selection(_ url:URL,_ signed:UpdateMonitorCapture.SignedVersion) throws -> UpdateMonitorSession.Selection {
        let subject=try XCTUnwrap(BundleDownloadProvenance.Subject.installed(url,report:url,analysis:url,
            downloaded:false,inspectionDate:Date()))
        return .init(subject:subject,declaredID:signed.identifier,version:signed.version,build:signed.build,
                     signature:signed.summary(at:Date()))
    }
    private func parent() throws -> URL {
        let url=URL(fileURLWithPath:"/private/tmp/aa-session-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        return url
    }

    func testExplicitReviewAndChangeAndIdentityRefusalAndClear() async throws {
        let parent=try parent(); defer{try? FileManager.default.removeItem(at:parent)}
        let directory=parent.appendingPathComponent("private",isDirectory:true)
        let store=UpdateMonitorHistoryStore(directory:directory)
        let fixture=try BundleFixture(name:"MonitorSession.app"); defer{fixture.remove()}
        let url=try setup(fixture), original=signed()
        let verifier=Verifier(.valid(original))
        let session=UpdateMonitorSession(selection:try selection(url,original),store:store,verify:{verifier.read($0)})
        session.reload(); await session.waitForCurrentAction()
        session.checkNow()
        session.enableAndCheck(explicitlyApproved:false)
        await session.waitForCurrentAction()
        XCTAssertFalse(session.enabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.path))
        session.enableAndCheck(explicitlyApproved:true); await session.waitForCurrentAction()
        XCTAssertTrue(session.enabled)
        XCTAssertEqual(session.status,.recorded)
        XCTAssertEqual(session.snapshots.count,1)
        _=try setup(fixture,"2.5","25",mic:true)
        verifier.replace(.valid(signed("2.5","25")))
        session.checkNow(); await session.waitForCurrentAction()
        XCTAssertEqual(session.status,.recorded)
        XCTAssertEqual(session.change?.declarations,.compared(added:[.init(component:".",category:"Microphone",key:"NSMicrophoneUsageDescription")],removed:[]))
        verifier.replace(.valid(signed("2.5","25",team:"OTHER12345")))
        session.checkNow(); await session.waitForCurrentAction()
        XCTAssertEqual(session.latestAttempt?.status,.signingIdentityChanged)
        XCTAssertEqual(session.snapshots.count,2)
        XCTAssertFalse(session.enabled)
        session.clear(explicitlyApproved:false); XCTAssertEqual(session.snapshots.count,2)
        session.clear(explicitlyApproved:true); await session.waitForCurrentAction()
        XCTAssertEqual(session.status,.cleared)
        XCTAssertFalse(session.enabled)
        XCTAssertTrue(session.snapshots.isEmpty)
        XCTAssertNil(session.latestAttempt)
    }

    func testDisableDuringFsyncPreventsSaveAndReopenRequiresApproval() async throws {
        let parent=try parent(); defer{try? FileManager.default.removeItem(at:parent)}
        let directory=parent.appendingPathComponent("private",isDirectory:true)
        let reached=DispatchSemaphore(value:0), release=DispatchSemaphore(value:0)
        let store=UpdateMonitorHistoryStore(directory:directory,beforeCommit:{
            reached.signal(); _=release.wait(timeout:.now()+5)
        })
        let fixture=try BundleFixture(name:"MonitorSession.app"); defer{fixture.remove()}
        let url=try setup(fixture), original=signed()
        let selected=try selection(url,original)
        let session=UpdateMonitorSession(selection:selected,store:store,verify:{_ in .valid(original)})
        session.enableAndCheck(explicitlyApproved:true)
        let inCommit=await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: reached.wait(timeout:.now()+4) == .success) }
        }
        XCTAssertTrue(inCommit)
        session.disable()
        release.signal()
        await session.waitForCurrentAction()
        XCTAssertFalse(session.enabled)
        XCTAssertEqual(session.status,.disabled)
        XCTAssertTrue(session.snapshots.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.appendingPathComponent("observations.json").path))
        let reopened=UpdateMonitorSession(selection:selected,store:store,verify:{_ in .valid(original)})
        reopened.reload(); await reopened.waitForCurrentAction(); reopened.checkNow()
        XCTAssertFalse(reopened.enabled)
        XCTAssertTrue(reopened.snapshots.isEmpty)
    }

    func testClearDuringPendingCheckRevokesBeforeWaitingAndRemovesHistory() async throws {
        final class CommitCounter: @unchecked Sendable {
            private let lock=NSLock()
            private var count=0
            let reached=DispatchSemaphore(value:0), release=DispatchSemaphore(value:0)
            func check() {
                lock.lock(); count += 1; let n=count; lock.unlock()
                if n==2 { reached.signal(); _=release.wait(timeout:.now()+5) }
            }
        }
        let parent=try parent(); defer{try? FileManager.default.removeItem(at:parent)}
        let directory=parent.appendingPathComponent("private",isDirectory:true)
        let counter=CommitCounter()
        let store=UpdateMonitorHistoryStore(directory:directory,beforeCommit:{counter.check()})
        let fixture=try BundleFixture(name:"MonitorSession.app"); defer{fixture.remove()}
        let url=try setup(fixture), original=signed()
        let session=UpdateMonitorSession(selection:try selection(url,original),store:store,verify:{_ in .valid(original)})
        session.enableAndCheck(explicitlyApproved:true); await session.waitForCurrentAction()
        XCTAssertEqual(session.snapshots.count,1)
        session.checkNow()
        let inCommit=await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: counter.reached.wait(timeout:.now()+4) == .success) }
        }
        XCTAssertTrue(inCommit)
        session.clear(explicitlyApproved:true); counter.release.signal()
        await session.waitForCurrentAction()
        XCTAssertEqual(session.status,.cleared); XCTAssertFalse(session.enabled)
        XCTAssertTrue(session.snapshots.isEmpty); XCTAssertNil(session.latestAttempt)
        XCTAssertTrue(try store.load().snapshots(for:XCTUnwrap(session.scope)).isEmpty)
    }

    func testRealSignedReleaseManualReviewNotEnabledOnReopen() async throws {
        guard let path=ProcessInfo.processInfo.environment["APP_ANATOMY_UPDATE_MONITOR_FIXTURE"],
          path.hasPrefix("/"), path.hasSuffix(".app") else{
            throw XCTSkip("Set APP_ANATOMY_UPDATE_MONITOR_FIXTURE to already verified public artifact")
        }
        let url=URL(fileURLWithPath:path).standardizedFileURL.resolvingSymlinksInPath()
        guard case .valid(let verified)=UpdateMonitorCapture.verifyOffline(url),
              verified.identifier=="com.laszlo-farkas.appanatomy", verified.team=="CNC5873L5X", verified.version=="0.1.3" else{return XCTFail("real release")}
        let parent=try parent(); defer{try? FileManager.default.removeItem(at:parent)}
        let store=UpdateMonitorHistoryStore(directory:parent.appendingPathComponent("private",isDirectory:true))
        let selected=try selection(url,verified)
        let session=UpdateMonitorSession(selection:selected,store:store)
        session.reload(); await session.waitForCurrentAction()
        XCTAssertFalse(session.enabled)
        session.enableAndCheck(explicitlyApproved:true); await session.waitForCurrentAction()
        XCTAssertTrue(session.enabled); XCTAssertEqual(session.status,.recorded)
        XCTAssertEqual(session.snapshots.last?.version,"0.1.3")
        session.close()
        XCTAssertFalse(session.enabled)
        let reopened=UpdateMonitorSession(selection:selected,store:store)
        reopened.reload(); await reopened.waitForCurrentAction()
        XCTAssertFalse(reopened.enabled); XCTAssertEqual(reopened.snapshots,session.snapshots)
        reopened.clear(explicitlyApproved:true); await reopened.waitForCurrentAction()
        XCTAssertTrue(reopened.snapshots.isEmpty)
        XCTAssertEqual(UpdateMonitorCapture.verifyOffline(url),.valid(verified))
        print("Real 0.1.3 manual session saved, reopened disabled, scoped clear succeeded.")
    }
}
