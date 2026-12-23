import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class UpdateMonitorCoordinatorTests:XCTestCase {
    final class Counter:@unchecked Sendable {
        private let lock=NSLock()
        private var value=0
        func increment(){lock.lock();value+=1;lock.unlock()}
        var count:Int {lock.lock();defer{lock.unlock()};return value}
    }
    private func signed(team:String="ABCDE12345")->UpdateMonitorCapture.SignedVersion {
        .init(identifier:"com.example.Coordinator",team:team,version:"2.4",build:"24",
            codeDirectory:Data([1]),codeHashes:[Data([1])])
    }
    private func make(_ fixture:BundleFixture)throws->URL {
        try fixture.infoPlist(["CFBundleIdentifier":"com.example.Coordinator","CFBundleName":"Fixture",
            "CFBundleExecutable":"Main","CFBundlePackageType":"APPL",
            "CFBundleShortVersionString":"2.4","CFBundleVersion":"24"])
        try fixture.file("Contents/MacOS/Main",contents:Data([0]),executable:true)
        return fixture.root.standardizedFileURL.resolvingSymlinksInPath()
    }
    private func parent()throws->URL {
        let root=URL(fileURLWithPath:"/private/tmp/monitor-coordinator-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        return root
    }
    private func enrollment(_ url:URL,_ signed:UpdateMonitorCapture.SignedVersion,
        registry:UpdateMonitorEnrollmentStore,date:Date,real:Bool=false)throws->UpdateMonitorEnrollment.Entry {
        let subject=try XCTUnwrap(BundleDownloadProvenance.Subject.installed(url,report:url,analysis:url,
                                  downloaded:false,inspectionDate:Date()))
        let approval=try XCTUnwrap(UpdateMonitorCapture.approve(subject:subject,reviewedVersion:signed.version,
              reviewedBuild:signed.build,reviewedSignature:signed.summary(at:Date()),explicitlyApproved:true,
              verify:{real ? UpdateMonitorCapture.verifyOffline($0) : .valid(signed)}))
        guard case .enrolled(let entry)=try registry.enroll(approval,explicitlyApproved:true,at:date,stillApproved:{true})
        else {throw CocoaError(.userCancelled)}
        return entry
    }

    func testPersistentClaimAndFailureBackoff()async throws {
        let root=try parent();defer{try? FileManager.default.removeItem(at:root)}
        let location=root.appendingPathComponent("registry")
        let registry=UpdateMonitorEnrollmentStore(directory:location)
        let history=UpdateMonitorHistoryStore(directory:root.appendingPathComponent("history"))
        let fixture=try BundleFixture(name:"Coordinator.app");defer{fixture.remove()}
        let url=try make(fixture),signed=signed(), count=Counter()
        let date=Date()
        let coordinator=UpdateMonitorCoordinator(registry:registry,history:history,verify:{_ in count.increment();return .unavailable})
        let empty=await coordinator.tick(at:date)
        XCTAssertEqual(empty,.idle); XCTAssertEqual(count.count,0)
        XCTAssertFalse(FileManager.default.fileExists(atPath:location.path))
        let entry=try enrollment(url,signed,registry:registry,date:date)
        let first=try XCTUnwrap(registry.claimDue(entry,at:date,stillAllowed:{true}))
        XCTAssertTrue(registry.owns(entry,first))
        // Simulate process loss immediately after claim, before scan or finish.
        let reopened=UpdateMonitorEnrollmentStore(directory:location)
        let restart=UpdateMonitorCoordinator(registry:reopened,history:history,verify:{_ in count.increment();return .unavailable})
        let early=await restart.tick(at:date.addingTimeInterval(3599))
        XCTAssertEqual(early,.idle);XCTAssertEqual(count.count,0)
        let resumed=await restart.tick(at:date.addingTimeInterval(3600))
        XCTAssertEqual(resumed,.checked(entry.id,.unavailable))
        XCTAssertEqual(count.count,1)
        XCTAssertFalse(try reopened.finish(entry,first,status:.completed))
        XCTAssertEqual(try reopened.load().attempt(for:entry)?.status,.unavailable)
        let repeated=await restart.tick(at:date.addingTimeInterval(3601))
        XCTAssertEqual(repeated,.idle);XCTAssertEqual(count.count,1)
        XCTAssertTrue(try history.load().snapshots(for:entry.scope).isEmpty)
    }

    func testInvalidSignerRequiresNewReviewAndDoesNotEvictOtherEntry()async throws {
        let root=try parent();defer{try? FileManager.default.removeItem(at:root)}
        let registry=UpdateMonitorEnrollmentStore(directory:root.appendingPathComponent("registry"))
        let history=UpdateMonitorHistoryStore(directory:root.appendingPathComponent("history"))
        let fixture=try BundleFixture(name:"Coordinator.app");defer{fixture.remove()}
        let other=try BundleFixture(name:"Other.app");defer{other.remove()}
        let url=try make(fixture),otherURL=try make(other)
        let date=Date(),s=signed(),wrong=signed(team:"OTHER12345"), count=Counter()
        let entry=try enrollment(url,s,registry:registry,date:date)
        let second=try enrollment(otherURL,s,registry:registry,date:date)
        let owner=UpdateMonitorCoordinator(registry:registry,history:history,verify:{_ in count.increment();return .valid(wrong)})
        // Two separate wakes, each processes exactly one entry.
        let a=await owner.tick(at:date), b=await owner.tick(at:date)
        XCTAssertEqual(Set([a,b].compactMap{if case .checked(let id,.reviewRequired)=$0{return id};return nil}),[entry.id,second.id])
        XCTAssertEqual(count.count,2)
        let noResume=await owner.tick(at:date.addingTimeInterval(7200))
        XCTAssertEqual(noResume,.idle);XCTAssertEqual(count.count,2)
        XCTAssertNil(registry.resume(entry,stillAllowed:{true},verify:{_ in count.increment();return .valid(s)}))
        XCTAssertEqual(count.count,2)
        let removed=try await owner.revoke(entry,clearHistory:false,explicitlyApproved:true)
        XCTAssertTrue(removed);XCTAssertTrue(registry.isCurrent(second))
        let next=try enrollment(url,s,registry:registry,date:date.addingTimeInterval(7200))
        XCTAssertNotEqual(next.id,entry.id)
        let stale=try await owner.revoke(entry,clearHistory:true,explicitlyApproved:true)
        XCTAssertFalse(stale);XCTAssertTrue(registry.isCurrent(next))
    }

    func testRevocationDrainsInFlightCommit()async throws {
        let root=try parent();defer{try? FileManager.default.removeItem(at:root)}
        let registry=UpdateMonitorEnrollmentStore(directory:root.appendingPathComponent("registry"))
        let entered=DispatchSemaphore(value:0),release=DispatchSemaphore(value:0)
        let history=UpdateMonitorHistoryStore(directory:root.appendingPathComponent("history"),beforeCommit:{
            entered.signal();_ = release.wait(timeout:.now()+10)
        })
        let fixture=try BundleFixture(name:"Coordinator.app");defer{fixture.remove()}
        let url=try make(fixture),s=signed(),date=Date()
        let entry=try enrollment(url,s,registry:registry,date:date)
        let owner=UpdateMonitorCoordinator(registry:registry,history:history,verify:{_ in .valid(s)})
        let work=Task{await owner.tick(at:date)}
        let ready=await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning:entered.wait(timeout:.now()+5) == .success) }
        }
        guard ready else {release.signal();_ = await work.value;return XCTFail("commit not reached")}
        let busy=await owner.tick(at:date)
        XCTAssertEqual(busy,.busy)
        let revoke=Task{try await owner.revoke(entry,clearHistory:true,explicitlyApproved:true)}
        var draining=false
        for _ in 0..<100 {
            if await owner.isDraining {draining=true;break}
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTAssertTrue(draining)
        release.signal()
        let result=try await revoke.value
        XCTAssertTrue(result)
        let terminal=await work.value
        XCTAssertEqual(terminal,.stopped)
        XCTAssertFalse(registry.isCurrent(entry))
        XCTAssertTrue(try history.load().snapshots(for:entry.scope).isEmpty)
        let next=await owner.tick(at:date.addingTimeInterval(3600))
        XCTAssertEqual(next,.idle)
    }

    func testUnrelatedOrStaleRevocationDoesNotCancelActiveApp()async throws {
        let root=try parent();defer{try? FileManager.default.removeItem(at:root)}
        let registry=UpdateMonitorEnrollmentStore(directory:root.appendingPathComponent("registry"))
        let entered=DispatchSemaphore(value:0),release=DispatchSemaphore(value:0)
        let history=UpdateMonitorHistoryStore(directory:root.appendingPathComponent("history"),beforeCommit:{
            entered.signal();_ = release.wait(timeout:.now()+10)
        })
        let firstFixture=try BundleFixture(name:"First.app");defer{firstFixture.remove()}
        let secondFixture=try BundleFixture(name:"Second.app");defer{secondFixture.remove()}
        let firstURL=try make(firstFixture),secondURL=try make(secondFixture),s=signed(),date=Date()
        let stale=try enrollment(firstURL,s,registry:registry,date:date)
        XCTAssertTrue(try registry.revoke(stale,explicitlyApproved:true))
        let first=try enrollment(firstURL,s,registry:registry,date:date)
        let other=try enrollment(secondURL,s,registry:registry,date:date.addingTimeInterval(100))
        let owner=UpdateMonitorCoordinator(registry:registry,history:history,verify:{_ in .valid(s)})
        let work=Task{await owner.tick(at:date)}
        let ready=await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning:entered.wait(timeout:.now()+5) == .success) }
        }
        guard ready else {release.signal();_ = await work.value;return XCTFail("commit not reached")}
        let staleResult=try await owner.revoke(stale,clearHistory:true,explicitlyApproved:true)
        XCTAssertFalse(staleResult)
        let revoke=Task{try await owner.revoke(other,clearHistory:true,explicitlyApproved:true)}
        var draining=false
        for _ in 0..<100 {
            if await owner.isDraining {draining=true;break}
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTAssertTrue(draining)
        release.signal()
        let terminal=await work.value
        XCTAssertEqual(terminal,.checked(first.id,.completed))
        let removed=try await revoke.value
        XCTAssertTrue(removed);XCTAssertTrue(registry.isCurrent(first));XCTAssertFalse(registry.isCurrent(other))
        XCTAssertEqual(try history.load().snapshots(for:first.scope).count,1)
    }

    func testActualSignedRestoredAcrossAppLifecycle()async throws {
        guard let path=ProcessInfo.processInfo.environment["APP_ANATOMY_UPDATE_MONITOR_FIXTURE"],
              path.hasPrefix("/"), path.hasSuffix(".app") else{
            throw XCTSkip("Set already verified public signed artifact")
        }
        let url=URL(fileURLWithPath:path).standardizedFileURL.resolvingSymlinksInPath()
        guard case .valid(let original)=UpdateMonitorCapture.verifyOffline(url),
              original.identifier=="com.laszlo-farkas.appanatomy", original.team=="CNC5873L5X", original.version=="0.1.3" else{return XCTFail("signed fixture")}
        let root=try parent();defer{try? FileManager.default.removeItem(at:root)}
        let registry=UpdateMonitorEnrollmentStore(directory:root.appendingPathComponent("registry"))
        let history=UpdateMonitorHistoryStore(directory:root.appendingPathComponent("history"))
        let date=Date(),entry=try enrollment(url,original,registry:registry,date:date,real:true)
        let owner=UpdateMonitorCoordinator(registry:registry,history:history)
        let checked=await owner.tick(at:date)
        XCTAssertEqual(checked,.checked(entry.id,.completed))
        XCTAssertEqual(try history.load().snapshots(for:entry.scope).map(\.version),["0.1.3"])
        await owner.stop()
        let stopped=await owner.tick(at:date.addingTimeInterval(3600))
        XCTAssertEqual(stopped,.stopped)
        let restart=UpdateMonitorCoordinator(registry:registry,history:history)
        let early=await restart.tick(at:date.addingTimeInterval(1))
        XCTAssertEqual(early,.idle)
        let removed=try await restart.revoke(entry,clearHistory:true,explicitlyApproved:true)
        XCTAssertTrue(removed)
        XCTAssertTrue(try history.load().snapshots(for:entry.scope).isEmpty)
        XCTAssertEqual(UpdateMonitorCapture.verifyOffline(url),.valid(original))
    }

    func testActualSignedWindowLifecycleWithIsolatedEnrollment() async throws {
        guard let path=ProcessInfo.processInfo.environment["APP_ANATOMY_UPDATE_MONITOR_FIXTURE"],
              path.hasPrefix("/"), path.hasSuffix(".app") else{
            throw XCTSkip("Set already verified public signed artifact")
        }
        let url=URL(fileURLWithPath:path).standardizedFileURL.resolvingSymlinksInPath()
        guard case .valid(let original)=UpdateMonitorCapture.verifyOffline(url),
              original.identifier=="com.laszlo-farkas.appanatomy", original.team=="CNC5873L5X", original.version=="0.1.3" else{return XCTFail("signed fixture")}
        let root=try parent(); defer { try? FileManager.default.removeItem(at:root) }
        let registry=UpdateMonitorEnrollmentStore(directory:root.appendingPathComponent("registry"))
        let history=UpdateMonitorHistoryStore(directory:root.appendingPathComponent("history"))
        let selected=try selection(url,original)
        let owner=UpdateMonitorLifecycle(registry:registry,history:history,interval:.milliseconds(50))
        let denied=await owner.openWindow(acceptedRevision:TermsAcceptance.revision+1)
        XCTAssertNil(denied)
        XCTAssertTrue(try registry.load().entries.isEmpty)
        let lease=try await owner.openWindow(acceptedRevision:TermsAcceptance.revision).unwrapLifecycle()
        let result=await owner.enroll(selected,explicitlyApproved:true,stillApproved:{true})
        XCTAssertEqual(result,.enrolled)
        let initial=await owner.display(selected),entry=try XCTUnwrap(initial.entry)
        let window=Task {await owner.runWindow(acceptedRevision:TermsAcceptance.revision)}
        for _ in 0..<400 {
            if try registry.load().attempt(for:entry)?.status == .completed { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        window.cancel(); await window.value
        XCTAssertEqual(try registry.load().attempt(for:entry)?.status,.completed)
        XCTAssertEqual(try history.load().snapshots(for:entry.scope).map(\.version),["0.1.3"])
        let revoked=try await owner.disable(entry,selection:selected,clearHistory:true,explicitlyApproved:true)
        XCTAssertTrue(revoked)
        await owner.closeWindow(lease)
        XCTAssertTrue(try history.load().snapshots(for:entry.scope).isEmpty)
        XCTAssertEqual(UpdateMonitorCapture.verifyOffline(url),.valid(original))
    }

    func testScheduledRealSignedUpgradeAtSamePrivatePath() async throws {
        guard let path=ProcessInfo.processInfo.environment["APP_ANATOMY_UPDATE_MONITOR_FIXTURE"],
              path.hasPrefix("/"), path.hasSuffix(".app") else{
            throw XCTSkip("Set already verified public signed artifact")
        }
        let new=URL(fileURLWithPath:path).resolvingSymlinksInPath()
        guard let previous=ProcessInfo.processInfo.environment["APP_ANATOMY_UPDATE_MONITOR_PREVIOUS_FIXTURE"],
              previous.hasPrefix("/"),previous.hasSuffix(".app") else {
            throw XCTSkip("Set APP_ANATOMY_UPDATE_MONITOR_PREVIOUS_FIXTURE to verified 0.1.2")
        }
        let old=URL(fileURLWithPath:previous).resolvingSymlinksInPath()
        guard case .valid(let before)=UpdateMonitorCapture.verifyOffline(old),before.version=="0.1.2",
              case .valid(let after)=UpdateMonitorCapture.verifyOffline(new),after.version=="0.1.3",
              before.identifier==after.identifier,before.team==after.team,
              after.identifier=="com.laszlo-farkas.appanatomy",after.team=="CNC5873L5X",
              before.fingerprint != after.fingerprint else{return XCTFail("Genuine release witnesses unavailable")}
        let root=try parent();defer{try? FileManager.default.removeItem(at:root)}
        let target=root.appendingPathComponent("App Anatomy.app"), next=root.appendingPathComponent("Next.app")
        func copy(_ source:URL,_ dest:URL)throws {
            let proc=Process()
            proc.executableURL=URL(fileURLWithPath:"/usr/bin/ditto")
            proc.arguments=[source.path,dest.path];try proc.run();proc.waitUntilExit()
            guard proc.terminationStatus==0 else{throw CocoaError(.fileWriteUnknown)}
        }
        try copy(old,target);try copy(new,next)
        let url=target.resolvingSymlinksInPath()
        XCTAssertEqual(UpdateMonitorCapture.verifyOffline(url),.valid(before))
        XCTAssertEqual(UpdateMonitorCapture.verifyOffline(next.resolvingSymlinksInPath()),.valid(after))
        let registry=UpdateMonitorEnrollmentStore(directory:root.appendingPathComponent("registry"))
        let history=UpdateMonitorHistoryStore(directory:root.appendingPathComponent("history"))
        let firstDate=Date(),selected=try selection(url,before)
        let first=UpdateMonitorLifecycle(registry:registry,history:history,interval:.milliseconds(40),now:{firstDate})
        let lease=try await first.openWindow(acceptedRevision:TermsAcceptance.revision).unwrapLifecycle()
        let enrollment=await first.enroll(selected,explicitlyApproved:true,stillApproved:{true})
        XCTAssertEqual(enrollment,.enrolled)
        let initial=await first.display(selected),entry=try XCTUnwrap(initial.entry)
        for _ in 0..<400 {
            if try registry.load().attempt(for:entry)?.status == .completed { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        await first.closeWindow(lease)
        let baseline=try XCTUnwrap(history.load().snapshots(for:entry.scope).first)
        XCTAssertEqual(baseline.version,"0.1.2")
        XCTAssertEqual(baseline.rootCodeFingerprint,before.fingerprint)
        try FileManager.default.moveItem(at:target,to:root.appendingPathComponent("Previous.app"))
        try FileManager.default.moveItem(at:next,to:target)
        // New owner, same enrollment and private path; only simulated
        // schedule clock advances, signature and filesystem reads are real.
        let second=UpdateMonitorLifecycle(registry:registry,history:history,interval:.milliseconds(40),
            now:{firstDate.addingTimeInterval(3601)})
        let secondLease=try await second.openWindow(acceptedRevision:TermsAcceptance.revision).unwrapLifecycle()
        let reviewed=try selection(url,after)
        for _ in 0..<400 {
            if try history.load().snapshots(for:entry.scope).count==2,
               try registry.load().attempt(for:entry)?.status == .completed {break}
            try await Task.sleep(for:.milliseconds(50))
        }
        let display=await second.display(reviewed)
        XCTAssertEqual(display.snapshots.map(\.version),["0.1.2","0.1.3"])
        XCTAssertEqual(display.snapshots.last?.rootCodeFingerprint,after.fingerprint)
        let change=try XCTUnwrap(display.change)
        XCTAssertEqual(change.rootCodeFingerprint,.changed)
        XCTAssertTrue(change.versionChanged)
        guard case .compared(let added,let removed)=change.components else{return XCTFail("Complete real component comparison expected")}
        XCTAssertEqual(added.map(\.path),["Contents/PlugIns/AppAnatomyPreview.appex"])
        XCTAssertTrue(removed.isEmpty)
        let cleared=try await second.disable(entry,selection:reviewed,clearHistory:true,explicitlyApproved:true)
        XCTAssertTrue(cleared);await second.closeWindow(secondLease)
        XCTAssertTrue(try history.load().snapshots(for:entry.scope).isEmpty)
        XCTAssertEqual(UpdateMonitorCapture.verifyOffline(old),.valid(before))
        XCTAssertEqual(UpdateMonitorCapture.verifyOffline(new),.valid(after))
    }

    private func selection(_ url:URL,_ signed:UpdateMonitorCapture.SignedVersion)throws->UpdateMonitorSession.Selection {
        let date=Date()
        let subject=try XCTUnwrap(BundleDownloadProvenance.Subject.installed(url,report:url,analysis:url,
            downloaded:false,inspectionDate:date))
        return .init(subject:subject,declaredID:signed.identifier,version:signed.version,build:signed.build,
                     signature:signed.summary(at:date))
    }

    func testSelectedOptInAndExactDisable() async throws {
        let root=try parent();defer{try? FileManager.default.removeItem(at:root)}
        let registry=UpdateMonitorEnrollmentStore(directory:root.appendingPathComponent("registry"))
        let history=UpdateMonitorHistoryStore(directory:root.appendingPathComponent("history"))
        let fixture=try BundleFixture(name:"Lifecycle.app");defer{fixture.remove()}
        let other=try BundleFixture(name:"Other.app");defer{other.remove()}
        let s=signed(),url=try make(fixture),selected=try selection(url,s)
        let foreign=try selection(make(other),s),count=Counter()
        let owner=UpdateMonitorLifecycle(registry:registry,history:history,interval:.milliseconds(20),
            verify:{_ in count.increment();return .valid(s)})
        let noWindow=await owner.enroll(selected,explicitlyApproved:true,stillApproved:{true})
        XCTAssertEqual(noWindow,.notApproved)
        let window=try await owner.openWindow(acceptedRevision:TermsAcceptance.revision).unwrapLifecycle()
        let denied=await owner.enroll(selected,explicitlyApproved:false,stillApproved:{true})
        XCTAssertEqual(denied,.notApproved);XCTAssertEqual(count.count,0)
        let enabled=await owner.enroll(selected,explicitlyApproved:true,stillApproved:{true})
        XCTAssertEqual(enabled,.enrolled)
        let shown=await owner.display(selected),entry=try XCTUnwrap(shown.entry)
        XCTAssertTrue(shown.selectionMatches)
        let excluded=await owner.display(foreign)
        XCTAssertNil(excluded.entry)
        let cross=try await owner.disable(entry,selection:foreign,clearHistory:false,explicitlyApproved:true)
        XCTAssertFalse(cross)
        let refused=try await owner.clearInactive(selected,explicitlyApproved:true)
        XCTAssertFalse(refused)
        for _ in 0..<200 {
            if try registry.load().attempt(for:entry)?.status == .completed { break }
            try await Task.sleep(for:.milliseconds(20))
        }
        let completed=await owner.display(selected)
        XCTAssertEqual(completed.snapshots.count,1)
        XCTAssertEqual(completed.attempt?.status,.completed)
        let changed=try selection(url,signed(team:"OTHER12345"))
        let stale=await owner.display(changed)
        XCTAssertEqual(stale.entry,entry);XCTAssertFalse(stale.selectionMatches)
        XCTAssertTrue(stale.snapshots.isEmpty);XCTAssertNil(stale.lastCheck)
        let notClear=try await owner.disable(entry,selection:changed,clearHistory:true,explicitlyApproved:true)
        XCTAssertFalse(notClear)
        let disabled=try await owner.disable(entry,selection:changed,clearHistory:false,explicitlyApproved:true)
        XCTAssertTrue(disabled)
        let retained=await owner.display(selected)
        XCTAssertNil(retained.entry);XCTAssertEqual(retained.snapshots.count,1)
        let new=await owner.enroll(selected,explicitlyApproved:true,stillApproved:{true})
        XCTAssertEqual(new,.enrolled)
        let staleDisable=try await owner.disable(entry,selection:selected,clearHistory:false,explicitlyApproved:true)
        XCTAssertFalse(staleDisable)
        let next=await owner.display(selected),newEntry=try XCTUnwrap(next.entry)
        XCTAssertNotEqual(newEntry.id,entry.id)
        let cleared=try await owner.disable(newEntry,selection:selected,clearHistory:true,explicitlyApproved:true)
        XCTAssertTrue(cleared)
        let final=await owner.display(selected)
        XCTAssertNil(final.entry);XCTAssertTrue(final.snapshots.isEmpty)
        await owner.closeWindow(window)
    }

    func testCorruptHistoryStillAllowsExactDisable() async throws {
        let root=try parent();defer{try? FileManager.default.removeItem(at:root)}
        let registry=UpdateMonitorEnrollmentStore(directory:root.appendingPathComponent("registry"))
        let historyDir=root.appendingPathComponent("history")
        let history=UpdateMonitorHistoryStore(directory:historyDir)
        let fixture=try BundleFixture(name:"Lifecycle.app");defer{fixture.remove()}
        let s=signed(),url=try make(fixture),selected=try selection(url,s)
        let entry=try enrollment(url,s,registry:registry,date:Date().addingTimeInterval(-1))
        try FileManager.default.createDirectory(at:historyDir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let data=historyDir.appendingPathComponent("observations.json"), bytes=Data("corrupt".utf8)
        XCTAssertTrue(FileManager.default.createFile(atPath:data.path,contents:bytes,attributes:[.posixPermissions:0o600]))
        let owner=UpdateMonitorLifecycle(registry:registry,history:history,verify:{_ in .unavailable})
        let lease=try await owner.openWindow(acceptedRevision:TermsAcceptance.revision).unwrapLifecycle()
        let shown=await owner.display(selected)
        XCTAssertTrue(shown.available);XCTAssertFalse(shown.historyAvailable);XCTAssertEqual(shown.entry,entry)
        let removed=try await owner.disable(entry,selection:selected,clearHistory:false,explicitlyApproved:true)
        XCTAssertTrue(removed);XCTAssertFalse(registry.isCurrent(entry))
        let refused=await owner.enroll(selected,explicitlyApproved:true,stillApproved:{true})
        XCTAssertEqual(refused,.unavailable);XCTAssertEqual(try Data(contentsOf:data),bytes)
        await owner.closeWindow(lease)
    }

    func testClosingLastWindowInvalidatesPendingPersistentConsent() async throws {
        let root=try parent();defer{try? FileManager.default.removeItem(at:root)}
        let registry=UpdateMonitorEnrollmentStore(directory:root.appendingPathComponent("registry"))
        let history=UpdateMonitorHistoryStore(directory:root.appendingPathComponent("history"))
        let fixture=try BundleFixture(name:"Lifecycle.app");defer{fixture.remove()}
        let s=signed(),url=try make(fixture),selected=try selection(url,s)
        let entered=DispatchSemaphore(value:0),release=DispatchSemaphore(value:0)
        let owner=UpdateMonitorLifecycle(registry:registry,history:history,verify:{_ in
            entered.signal();_ = release.wait(timeout:.now()+10);return .valid(s)})
        let first=try await owner.openWindow(acceptedRevision:TermsAcceptance.revision).unwrapLifecycle()
        let pending=Task{await owner.enroll(selected,explicitlyApproved:true,stillApproved:{true})}
        let ready=await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning:entered.wait(timeout:.now()+5) == .success) }
        }
        guard ready else {release.signal();await owner.closeWindow(first);_ = await pending.value;return XCTFail("verify not reached")}
        await owner.closeWindow(first)
        let second=try await owner.openWindow(acceptedRevision:TermsAcceptance.revision).unwrapLifecycle()
        release.signal()
        let late=await pending.value
        XCTAssertEqual(late,.notApproved);XCTAssertTrue(try registry.load().entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("registry").path))
        await owner.closeWindow(second)
    }

    func testWindowLifecycleRequiresTermsAndSharesOneWorker() async throws {
        let root=try parent(); defer { try? FileManager.default.removeItem(at:root) }
        let registry=UpdateMonitorEnrollmentStore(directory:root.appendingPathComponent("registry"))
        let history=UpdateMonitorHistoryStore(directory:root.appendingPathComponent("history"))
        let fixture=try BundleFixture(name:"Lifecycle.app"); defer { fixture.remove() }
        let url=try make(fixture), s=signed(), date=Date(), count=Counter()
        let owner=UpdateMonitorLifecycle(registry:registry,history:history,interval:.milliseconds(20),
            now:{date},verify:{_ in count.increment(); return .valid(s)})
        let denied=await owner.openWindow(acceptedRevision:0)
        XCTAssertNil(denied)
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("registry").path))
        let first=try await owner.openWindow(acceptedRevision:TermsAcceptance.revision).unwrapLifecycle()
        let second=try await owner.openWindow(acceptedRevision:TermsAcceptance.revision).unwrapLifecycle()
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertEqual(count.count,0)
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("history").path))
        let entry=try enrollment(url,s,registry:registry,date:date)
        await owner.closeWindow(first)
        let remaining=await owner.windowCount; XCTAssertEqual(remaining,1)
        for _ in 0..<200 {
            if try registry.load().attempt(for:entry)?.status == .completed { break }
            try await Task.sleep(for:.milliseconds(20))
        }
        XCTAssertEqual(try registry.load().attempt(for:entry)?.status,.completed)
        XCTAssertEqual(try history.load().snapshots(for:entry.scope).count,1)
        let checked=count.count; XCTAssertGreaterThan(checked,0)
        await owner.closeWindow(second)
        await owner.closeWindow(second)
        let closed=await owner.windowCount; XCTAssertEqual(closed,0)
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertEqual(count.count,checked)
        let reopened=try await owner.openWindow(acceptedRevision:TermsAcceptance.revision).unwrapLifecycle()
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertEqual(count.count,checked,"persisted claim prevents another immediate scan")
        await owner.closeWindow(reopened)
    }

    func testWindowLifecycleCancellationDrainsBeforeRapidReopen() async throws {
        let root=try parent(); defer { try? FileManager.default.removeItem(at:root) }
        let registry=UpdateMonitorEnrollmentStore(directory:root.appendingPathComponent("registry"))
        let entered=DispatchSemaphore(value:0),release=DispatchSemaphore(value:0)
        let history=UpdateMonitorHistoryStore(directory:root.appendingPathComponent("history"),
            beforeCommit:{entered.signal(); _ = release.wait(timeout:.now()+10)})
        let fixture=try BundleFixture(name:"Lifecycle.app"); defer{fixture.remove()}
        let url=try make(fixture), s=signed(), date=Date(), count=Counter()
        let entry=try enrollment(url,s,registry:registry,date:date)
        let owner=UpdateMonitorLifecycle(registry:registry,history:history,interval:.milliseconds(20),
            now:{date},verify:{_ in count.increment();return .valid(s)})
        let mainWindow=Task {await owner.runWindow(acceptedRevision:TermsAcceptance.revision)}
        let ready=await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning:entered.wait(timeout:.now()+5) == .success) }
        }
        guard ready else {release.signal();mainWindow.cancel();await mainWindow.value;return XCTFail("commit not reached")}
        mainWindow.cancel()
        for _ in 0..<200 {
            if await owner.windowCount==0 {break}
            try await Task.sleep(for:.milliseconds(10))
        }
        let closing=await owner.windowCount; XCTAssertEqual(closing,0)
        let countBefore=count.count
        let reopened=try await owner.openWindow(acceptedRevision:TermsAcceptance.revision).unwrapLifecycle()
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertEqual(count.count,countBefore)
        release.signal()
        await mainWindow.value
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertEqual(count.count,countBefore)
        XCTAssertEqual(try registry.load().attempt(for:entry)?.status,.claimed)
        XCTAssertTrue(try history.load().snapshots(for:entry.scope).isEmpty)
        await owner.closeWindow(reopened)
    }
}

private extension Optional where Wrapped==UUID {
    func unwrapLifecycle() throws -> UUID { try XCTUnwrap(self) }
}
