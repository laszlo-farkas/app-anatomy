import Foundation
import Observation

/// An explicitly enabled, selected-app review session. A generation is never
/// persisted and no background scanning occurs. Changing the selection or
/// closing the pane revokes it; a new review cannot join an old task.
@MainActor @Observable final class UpdateMonitorSession {
    struct Selection: Sendable {
        let subject: BundleDownloadProvenance.Subject
        let declaredID: String?
        let version: String?
        let build: String?
        let signature: CodeSignature?
        var scope: UpdateMonitorEvidence.Scope? {
            .installed(subject: subject, declaredID: declaredID, signature: signature)
        }
    }

    /// The detached signature/scan/commit work checks this exact generation
    /// without reading the main actor or a mutable SwiftUI selection.
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var valid = true
        func active() -> Bool { lock.lock(); defer { lock.unlock() }; return valid }
        func revoke() { lock.lock(); valid = false; lock.unlock() }
    }

    enum Phase: Equatable, Sendable {
        case idle, loading, checking, clearing
    }
    enum Status: Equatable, Sendable {
        case none, reviewRequired, approvalFailed, recorded, unchanged, failedAttemptRecorded,
             notSaved, historyUnavailable, cleared, disabled
    }

    let selection: Selection
    private let store: UpdateMonitorHistoryStore?
    private let verify: @Sendable (URL) -> UpdateMonitorCapture.Verification
    private var gate = Gate()
    private var approval: UpdateMonitorCapture.Approval?
    @ObservationIgnored private var action: Task<Void, Never>?
    @ObservationIgnored private var draining: Task<Void, Never>?
    private(set) var phase: Phase = .idle
    private(set) var status: Status = .none
    private(set) var snapshots: [UpdateMonitorEvidence] = []
    private(set) var latestAttempt: UpdateMonitorHistory.Attempt?
    private(set) var historyAvailable = true
    var scope: UpdateMonitorEvidence.Scope? { selection.scope }
    var eligible: Bool { scope != nil && store != nil && historyAvailable }
    var enabled: Bool { approval != nil && gate.active() }
    var busy: Bool { phase != .idle }
    var change: UpdateMonitorEvidence.Change? {
        guard snapshots.count >= 2 else { return nil }
        return UpdateMonitorEvidence.compare(snapshots[snapshots.count-2], snapshots[snapshots.count-1])
    }

    init(selection: Selection, store: UpdateMonitorHistoryStore?,
         verify: @escaping @Sendable (URL) -> UpdateMonitorCapture.Verification = UpdateMonitorCapture.verifyOffline) {
        self.selection = selection; self.store = store; self.verify = verify
    }

    private struct Display: Sendable {
        let snapshots: [UpdateMonitorEvidence]
        let attempt: UpdateMonitorHistory.Attempt?
        static func load(_ store: UpdateMonitorHistoryStore, _ scope: UpdateMonitorEvidence.Scope) throws -> Self {
            let history = try store.load()
            return .init(snapshots: history.snapshots(for: scope), attempt: history.latestAttempt(for: scope))
        }
    }

    private func publish(_ display: Display?) {
        guard let display else { historyAvailable = false; status = .historyUnavailable; return }
        historyAvailable = true; snapshots = display.snapshots; latestAttempt = display.attempt
    }

    /// No approval can survive invalidation, including during an fsync.
    /// Return the old task so clear/disable can await its commit boundary
    /// before touching the same store. Only the exact generation publishes.
    @discardableResult
    private func invalidate() -> Task<Void, Never>? {
        gate.revoke()
        approval = nil
        let previous = action ?? draining
        previous?.cancel()
        draining = previous
        action = nil
        gate = Gate()
        return previous
    }

    func close() {
        invalidate()
        phase = .idle
        status = .none
    }

    func reload() {
        let previous = invalidate()
        guard let scope, let store else {
            phase = .idle; status = .reviewRequired; return
        }
        let current = gate
        phase = .loading; status = .none
        action = Task { @MainActor in
            await previous?.value
            guard current.active(), !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) { try? Display.load(store, scope) }
            let display = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard current === gate, current.active(), !Task.isCancelled else { return }
            publish(display); phase = .idle; action = nil; draining = nil
        }
    }

    private struct Checked: Sendable {
        let approval: UpdateMonitorCapture.Approval?
        let display: Display?
        let status: Status
    }

    /// Called only after a separate explicit confirmation concerning the
    /// displayed app, scope and local evidence retention.
    func enableAndCheck(explicitlyApproved: Bool) {
        guard explicitlyApproved, eligible, !busy, !enabled else { return }
        check(enrolling: true)
    }

    func checkNow() {
        guard enabled, eligible, !busy else { return }
        check(enrolling: false)
    }

    private func check(enrolling: Bool) {
        guard let scope, let store else { return }
        let current = gate, selected = selection, verifier = verify, existing = approval, prior = draining
        phase = .checking; status = .none
        action = Task { @MainActor in
            await prior?.value
            guard current === gate, current.active(), !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) {
                guard current.active(), !Task.isCancelled else {
                    return Checked(approval: nil, display: nil, status: .notSaved)
                }
                let reviewed = enrolling ? UpdateMonitorCapture.approve(subject: selected.subject,
                    reviewedVersion: selected.version, reviewedBuild: selected.build,
                    reviewedSignature: selected.signature, explicitlyApproved: true, verify: verifier) : existing
                guard let reviewed, reviewed.scope == scope, current.active(), !Task.isCancelled else {
                    return Checked(approval: nil, display: try? Display.load(store,scope), status: .approvalFailed)
                }
                guard let attempt = await UpdateMonitorCapture.captureAttempt(reviewed,
                       stillApproved: { current.active() }, verify: verifier) else {
                    return Checked(approval: nil, display: try? Display.load(store,scope), status: .notSaved)
                }
                do {
                    let result = try store.record(attempt, approval: reviewed, stillApproved: { current.active() })
                    let status: Status
                    switch result {
                    case .recorded: status = .recorded
                    case .unchanged: status = .unchanged
                    case .failedAttemptRecorded: status = .failedAttemptRecorded
                    case .notApproved, .stale, .invalid, .capacity: status = .notSaved
                    }
                    // A changed identity needs a new review, not continued
                    // authorization. Invalid/unavailable readings remain
                    // visible without being accepted as a baseline.
                    let keep = attempt.outcome != .signingIdentityChanged && result != .notApproved
                    return Checked(approval: keep ? reviewed : nil, display: try Display.load(store,scope), status: status)
                } catch {
                    return Checked(approval: nil, display: nil, status: .historyUnavailable)
                }
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard current === gate, current.active(), !Task.isCancelled else { return }
            approval = result.approval; status = result.status
            publish(result.display); phase = .idle; action = nil; draining = nil
        }
    }

    func disable() {
        let previous = invalidate()
        let current = gate
        // Refresh after the previous commit (if it had already crossed the
        // atomic boundary) so the UI never falsely claims a save was undone.
        phase = .loading; status = .disabled
        action = Task { @MainActor in
            await previous?.value
            guard current === gate, current.active(), !Task.isCancelled else { return }
            if let scope, let store {
                let worker = Task.detached(priority: .utility) { try? Display.load(store,scope) }
                let display = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard current === gate, current.active(), !Task.isCancelled else { return }
                publish(display)
            }
            phase = .idle; action = nil; draining = nil
        }
    }

    /// Separate confirmed destructive local action: revoke outstanding
    /// capture before waiting and clearing, so it cannot repopulate history.
    func clear(explicitlyApproved: Bool) {
        guard explicitlyApproved, let scope, let store, historyAvailable else { return }
        let previous = invalidate(), current = gate
        phase = .clearing; status = .none
        action = Task { @MainActor in
            await previous?.value
            guard current === gate, current.active(), !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) { () -> Display? in
                do {
                    try Task.checkCancellation()
                    try store.forget(scope, explicitlyApproved:true)
                    return try Display.load(store,scope)
                } catch { return nil }
            }
            let display = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard current === gate, current.active(), !Task.isCancelled else { return }
            status = .cleared; publish(display); phase = .idle; action = nil; draining = nil
        }
    }

    /// Test and UI lifecycle witness; no timeout, polling or automatic action.
    func waitForCurrentAction() async { await action?.value }
}
