import Foundation

/// Owner-only local history for explicitly approved observations. The caller
/// supplies a dedicated private directory distinct from download provenance.
/// No auto-enrollment, polling, filesystem creation on load, or background
/// notification. Approval is in-memory and generation-bound.
struct UpdateMonitorHistoryStore: Sendable {
    typealias StoreError = LocalObservationStoreError
    private let file: LocalObservationSnapshotFile<UpdateMonitorHistory>

    init(directory: URL, beforeCommit: @escaping @Sendable () -> Void = {}) {
        file = .init(directory: directory, maximumEncodedBytes: UpdateMonitorHistory.maximumEncodedBytes,
            empty: { .init() }, decode: { try UpdateMonitorHistory.decoded($0) },
            encode: { try $0.encoded() }, beforeCommit: beforeCommit)
    }

    func load() throws -> UpdateMonitorHistory { try file.load() }

    @discardableResult
    func record(_ attempt: UpdateMonitorCapture.CapturedAttempt,
                approval: UpdateMonitorCapture.Approval?,
                stillApproved: () -> Bool) throws -> UpdateMonitorHistory.RecordResult {
        guard let approval, attempt.matches(approval), stillApproved() else { return .notApproved }
        try Task.checkCancellation()
        func commits(_ result: UpdateMonitorHistory.RecordResult) -> Bool {
            result == .recorded || result == .unchanged || result == .failedAttemptRecorded
        }
        var prospective = UpdateMonitorHistory()
        let probe = prospective.record(attempt.outcome, approvedScope: approval.scope,
            attemptedAt: attempt.attemptedAt, explicitlyApproved: true)
        guard commits(probe) else { return probe }
        do {
            guard let result = try file.transaction(create: true, commitAllowed: stillApproved, { history in
                let result = history.record(attempt.outcome, approvedScope: approval.scope,
                    attemptedAt: attempt.attemptedAt, explicitlyApproved: true)
                return (result, commits(result))
            }) else { throw StoreError.io }
            return result
        } catch StoreError.revoked { return .notApproved }
    }

    /// Clear is a distinct, explicit user action, even after monitoring is
    /// disabled. A stale capture will be refused by the caller's live gate.
    func forget(_ scope: UpdateMonitorEvidence.Scope, explicitlyApproved: Bool) throws {
        guard explicitlyApproved else { return }
        try Task.checkCancellation()
        let _: Bool? = try file.transaction(create: false) { history in
            guard history.latestAttempt(for: scope) != nil else { return (false, false) }
            history.forget(scope, explicitlyApproved: true)
            return (true, true)
        }
    }
}
