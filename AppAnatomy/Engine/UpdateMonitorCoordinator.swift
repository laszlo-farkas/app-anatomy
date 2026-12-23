import Foundation

/// App-owned scheduling core. No timer is installed by constructing it;
/// app lifecycle calls tick while open only after opt-in entries exist.
/// At most one private worker, one claimed attempt per wake. Never enumerate
/// host applications or auto-enroll. No notification or external request.
actor UpdateMonitorCoordinator {
    typealias Entry = UpdateMonitorEnrollment.Entry
    typealias Claim = UpdateMonitorEnrollment.ScheduleAttempt
    typealias Status = UpdateMonitorEnrollment.ScheduleStatus

    enum Outcome: Equatable, Sendable {
        case idle, busy, stopped, unavailable, checked(UUID,Status)
    }

    private final class Gate: @unchecked Sendable {
        private let lock=NSLock()
        private var valid=true
        func active()->Bool {lock.lock(); defer{lock.unlock()}; return valid}
        func revoke(){lock.lock();valid=false;lock.unlock()}
    }
    private struct Work: Sendable {
        let id:UUID
        let entryID:UUID
        let gate:Gate
        let task:Task<Outcome,Never>
    }

    private let registry:UpdateMonitorEnrollmentStore
    private let history:UpdateMonitorHistoryStore
    private let verify:@Sendable (URL)->UpdateMonitorCapture.Verification
    private var work:Work?
    private var stopped=false
    private var changing=false

    init(registry:UpdateMonitorEnrollmentStore,history:UpdateMonitorHistoryStore,
         verify:@escaping @Sendable (URL)->UpdateMonitorCapture.Verification = UpdateMonitorCapture.verifyOffline) {
        self.registry=registry;self.history=history;self.verify=verify
    }

    var isDraining:Bool { stopped || changing }

    /// The caller can observe exact attempt state in the registry. A
    /// simultaneous wake returns busy, rather than launching a second work
    /// item. Persist the claim before starting the expensive signature pass.
    func tick(at now:Date=Date()) async -> Outcome {
        guard !stopped else {return .stopped}
        guard work==nil,!changing else {return .busy}
        guard !Task.isCancelled else {return .stopped}
        let entry:Entry, claim:Claim
        let gate=Gate()
        do {
            let enrollment=try registry.load()
            // Fair order: never-checked first; then least recent check.
            let eligible=enrollment.entries.filter{enrollment.due($0,at:now)}.sorted{
                let a=enrollment.attempt(for:$0)?.startedAt ?? -.infinity
                let b=enrollment.attempt(for:$1)?.startedAt ?? -.infinity
                return a==b ? $0.id.uuidString<$1.id.uuidString : a<b
            }
            guard let next=eligible.first else {return .idle}
            guard let reserved=try registry.claimDue(next,at:now,stillAllowed:{gate.active()}) else {return .idle}
            entry=next;claim=reserved
        } catch {return .unavailable}
        let id=UUID(), registry=self.registry,history=self.history,verify=self.verify
        let task=Task.detached(priority:.utility) {
            await Self.run(entry,claim:claim,gate:gate,registry:registry,history:history,verify:verify)
        }
        work=Work(id:id,entryID:entry.id,gate:gate,task:task)
        let result=await withTaskCancellationHandler{await task.value} onCancel:{gate.revoke();task.cancel()}
        if work?.id==id {work=nil}
        return result
    }

    private static func run(_ entry:Entry,claim:Claim,gate:Gate,
                            registry:UpdateMonitorEnrollmentStore,history:UpdateMonitorHistoryStore,
                            verify:@Sendable (URL)->UpdateMonitorCapture.Verification) async -> Outcome {
        func allowed()->Bool {gate.active() && !Task.isCancelled && registry.owns(entry,claim)}
        func finish(_ status:Status)->Outcome {
            guard allowed() else{return .stopped}
            do {
                guard try registry.finish(entry,claim,status:status) else{return .stopped}
                return .checked(entry.id,status)
            } catch {return .unavailable}
        }
        switch UpdateMonitorCapture.resumeOutcome(entry,stillApproved:allowed,verify:verify) {
        case .notApproved:return .stopped
        case .unavailable:return finish(.unavailable)
        case .reviewRequired:return finish(.reviewRequired)
        case .approved(let approval):
            guard let attempt=await UpdateMonitorCapture.captureAttempt(approval,stillApproved:allowed,verify:verify)
            else {return .stopped}
            do {
                let result=try history.record(attempt,approval:approval,stillApproved:allowed)
                guard allowed() else{return .stopped}
                switch attempt.outcome {
                case .invalidSignature,.signingIdentityChanged:return finish(.reviewRequired)
                default:break
                }
                switch result {
                case .recorded,.unchanged:return finish(.completed)
                case .failedAttemptRecorded:return finish(.unavailable)
                case .notApproved:return .stopped
                default:return finish(.notSaved)
                }
            } catch {return finish(.notSaved)}
        }
    }

    /// Stop/drain before mutating registry/history. The exact generation is
    /// removed, never a later opt-in with the same path. A failed revoke
    /// remains visible to the caller. Other entries are not removed.
    func revoke(_ entry:Entry,clearHistory:Bool,explicitlyApproved:Bool) async throws -> Bool {
        guard explicitlyApproved,!changing,try registry.load().contains(entry) else{return false}
        changing=true
        defer{changing=false}
        let old=work
        if old?.entryID==entry.id {old?.gate.revoke();old?.task.cancel()}
        _ = await old?.task.value
        if let old,work?.id==old.id {work=nil}
        guard try registry.revoke(entry,explicitlyApproved:true) else{return false}
        // No coordinator task remains to repopulate this scope. Cross-process
        // writers are not supported; the app must use one owner.
        if clearHistory {try history.forget(entry.scope,explicitlyApproved:true)}
        return true
    }

    /// App shutdown stops work without deleting persistent opt-ins. The
    /// next process respects the last claimed time; no immediate retry.
    func stop() async {
        stopped=true
        let old=work
        old?.gate.revoke();old?.task.cancel()
        _ = await old?.task.value
        if let old,work?.id==old.id {work=nil}
    }
}
