import Foundation

/// Local, explicit download metadata history; unchanged private format
/// and file names, now sharing the atomic file primitive with Update Monitor.
struct BundleProvenanceHistoryStore: Sendable {
    typealias StoreError = LocalObservationStoreError
    private let file: LocalObservationSnapshotFile<BundleProvenanceHistory>

    init(directory: URL, beforeCommit: @escaping @Sendable () -> Void = {}) {
        file = .init(directory: directory, maximumEncodedBytes: BundleProvenanceHistory.maximumEncodedBytes,
                     empty: { .init() }, decode: { try BundleProvenanceHistory.decoded($0) },
                     encode: { try $0.encoded() }, beforeCommit: beforeCommit)
    }

    func load() throws -> BundleProvenanceHistory { try file.load() }

    @discardableResult
    func record(scope: BundleProvenanceHistory.Scope, observation: BundleDownloadProvenance,
                explicitlyApproved: Bool, observedAt: Date) throws -> BundleProvenanceHistory.RecordResult {
        guard explicitlyApproved else { return .notApproved }
        try Task.checkCancellation()
        var probe = BundleProvenanceHistory()
        let proposed = probe.record(scope: scope, observation: observation, explicitlyApproved: true, observedAt: observedAt)
        guard proposed == .recorded else { return proposed }
        guard let result = try file.transaction(create: true, { history in
            let result = history.record(scope: scope, observation: observation, explicitlyApproved: true, observedAt: observedAt)
            return (result, result == .recorded || result == .unchanged)
        }) else { throw StoreError.io }
        return result
    }

    func forget(_ scope: BundleProvenanceHistory.Scope, explicitlyApproved: Bool) throws {
        guard explicitlyApproved else { return }
        try Task.checkCancellation()
        let _: Bool? = try file.transaction(create: false) { history in
            guard !history.history(for: scope).isEmpty else { return (false, false) }
            history.forget(scope)
            return (true, true)
        }
    }
}
