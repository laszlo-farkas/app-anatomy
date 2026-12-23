import CryptoKit
import Foundation

/// A history of explicitly captured local metadata observations, never a
/// reconstruction of a browser's download history or proof of installation.
/// No file/database/network access takes place here. The future local store
/// should record only on a user action or the explicitly enabled monitor.
struct BundleProvenanceHistory: Equatable, Sendable {
    struct Scope: Equatable, Hashable, Sendable {
        let digest: String

        /// No association by display name or bundle identifier alone. A
        /// different location or signing team is a different observation scope.
        /// Valid local signing evidence is required; this is not a trust verdict.
        static func installed(subject: BundleDownloadProvenance.Subject,
                              declaredID: String?, signature: CodeSignature?) -> Scope? {
            guard let declaredID, let signature,
                  signature.presence == .signed, signature.validation == .passed,
                  signature.identifier == declaredID,
                  let team = signature.teamID, !team.isEmpty,
                  !declaredID.isEmpty, declaredID.utf8.count <= 512,
                  team.utf8.count <= 128,
                  subject.url.isFileURL, subject.url.pathExtension.lowercased() == "app",
                  subject.url.path.utf8.count <= 4096 else { return nil }
            let parts = [subject.url.standardizedFileURL.path, declaredID, team]
            // Unambiguous length boundaries; no clear path or identity in the
            // persisted scope key. This is a local key, not encryption.
            var hash = SHA256()
            for item in parts {
                let bytes = Data(item.utf8)
                hash.update(data: Data(String(bytes.count).utf8))
                hash.update(data: Data([0]))
                hash.update(data: bytes)
            }
            return Scope(digest: hash.finalize().map { String(format: "%02x", $0) }.joined())
        }
    }

    struct Entry: Equatable, Sendable, Identifiable {
        let id: UUID
        let scope: Scope
        let observation: BundleDownloadProvenance
        let firstObserved: Date
        let lastObserved: Date
    }

    enum RecordResult: Equatable, Sendable { case recorded, unchanged, notApproved, unavailable, stale }
    private(set) var entries: [Entry] = []
    private let perScope: Int
    private let globalLimit: Int

    init(perScope: Int = 20, globalLimit: Int = 200) {
        self.perScope = min(20, max(1, perScope))
        self.globalLimit = min(200, max(1, globalLimit))
    }

    func history(for scope: Scope) -> [Entry] {
        entries.filter { $0.scope == scope }
    }

    /// The caller must pass the fresh selected subject's current observation,
    /// with independently validated scope. Failed reads do not replace known
    /// observations or imply a provenance change. No automatic write.
    @discardableResult
    mutating func record(scope: Scope, observation: BundleDownloadProvenance,
                         explicitlyApproved: Bool, observedAt: Date) -> RecordResult {
        guard explicitlyApproved else { return .notApproved }
        guard Self.validScope(scope), Self.validObservation(observation) else { return .unavailable }
        guard observedAt.timeIntervalSinceReferenceDate.isFinite else { return .stale }
        let lastIndex = entries.lastIndex { $0.scope == scope }
        if let lastIndex {
            let previous = entries[lastIndex]
            guard observedAt >= previous.lastObserved else { return .stale }
            if previous.observation == observation {
                entries.remove(at: lastIndex)
                entries.append(.init(id: previous.id, scope: scope, observation: observation,
                                     firstObserved: previous.firstObserved, lastObserved: observedAt))
                return .unchanged
            }
        }
        entries.append(.init(id: UUID(), scope: scope, observation: observation,
                             firstObserved: observedAt, lastObserved: observedAt))
        let scoped = history(for: scope)
        if scoped.count > perScope {
            let drop = Set(scoped.prefix(scoped.count - perScope).map(\.id))
            entries.removeAll { drop.contains($0.id) }
        }
        if entries.count > globalLimit { entries.removeFirst(entries.count - globalLimit) }
        return .recorded
    }

    /// Only the specified local scope is forgotten. The UI should invoke
    /// this after a clear-history action, never when inspection is absent.
    mutating func forget(_ scope: Scope) { entries.removeAll { $0.scope == scope } }
    // A strict, bounded local representation. No original path, signing
    // identity, raw quarantine identifier, URL or unredacted input is stored.
    // The store must not deserialize arbitrarily large or invalid files.
    static let maximumEncodedBytes = 2 * 1024 * 1024
    enum PersistenceError: Error, Equatable { case invalid }

    private struct Envelope: Codable {
        let version: Int
        let observations: [StoredEntry]
    }
    private struct StoredEntry: Codable {
        let id: UUID
        let scope: String
        let hosts: [String]
        let sourceRecorded: Bool
        let quarantineRecorded: Bool
        let quarantineDate: Double?
        let firstObserved: Double
        let lastObserved: Double
    }

    private static func validScope(_ scope: Scope) -> Bool {
        scope.digest.utf8.count == 64 &&
        scope.digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func validObservation(_ value: BundleDownloadProvenance) -> Bool {
        guard value.sourceStatus != .unavailable, value.quarantineStatus != .unavailable,
              value.hosts.count <= 32, Set(value.hosts).count == value.hosts.count,
              value.sourceStatus == .recorded || value.hosts.isEmpty,
              value.quarantineStatus == .recorded || value.recordedQuarantineDate == nil
        else { return false }
        if let date = value.recordedQuarantineDate {
            guard date.timeIntervalSince1970.isFinite,
                  (0...4_102_444_800).contains(date.timeIntervalSince1970) else { return false }
        }
        // Match the root-attribute reader's normalized, display-safe host
        // alphabet. A decoded history can never introduce paths or tokens.
        return value.hosts.allSatisfy { host in
            !host.isEmpty && host.utf8.count <= 253 && !host.hasPrefix(".") &&
            !host.contains("..") &&
            host.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 }
        }
    }

    func encoded() throws -> Data {
        guard entries.count <= globalLimit else { throw PersistenceError.invalid }
        let stored = try entries.map { entry -> StoredEntry in
            guard Self.validScope(entry.scope), Self.validObservation(entry.observation),
                  entry.firstObserved.timeIntervalSinceReferenceDate.isFinite,
                  entry.lastObserved.timeIntervalSinceReferenceDate.isFinite,
                  entry.firstObserved <= entry.lastObserved else { throw PersistenceError.invalid }
            return .init(id: entry.id, scope: entry.scope.digest, hosts: entry.observation.hosts,
                         sourceRecorded: entry.observation.sourceStatus == .recorded,
                         quarantineRecorded: entry.observation.quarantineStatus == .recorded,
                         quarantineDate: entry.observation.recordedQuarantineDate?.timeIntervalSince1970,
                         firstObserved: entry.firstObserved.timeIntervalSinceReferenceDate,
                         lastObserved: entry.lastObserved.timeIntervalSinceReferenceDate)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Envelope(version: 1, observations: stored))
        guard data.count <= Self.maximumEncodedBytes else { throw PersistenceError.invalid }
        return data
    }

    static func decoded(_ data: Data) throws -> Self {
        guard data.count <= maximumEncodedBytes,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.version == 1, envelope.observations.count <= 200
        else { throw PersistenceError.invalid }

        var history = Self()
        var ids = Set<UUID>()
        var count: [Scope: Int] = [:]
        var last: [Scope: Entry] = [:]
        for stored in envelope.observations {
            let scope = Scope(digest: stored.scope)
            let first = Date(timeIntervalSinceReferenceDate: stored.firstObserved)
            let end = Date(timeIntervalSinceReferenceDate: stored.lastObserved)
            let observation = BundleDownloadProvenance(
                sourceStatus: stored.sourceRecorded ? .recorded : .notRecorded,
                hosts: stored.hosts,
                quarantineStatus: stored.quarantineRecorded ? .recorded : .notRecorded,
                recordedQuarantineDate: stored.quarantineDate.map { Date(timeIntervalSince1970: $0) }
            )
            guard validScope(scope), validObservation(observation),
                  stored.firstObserved.isFinite, stored.lastObserved.isFinite,
                  first <= end, ids.insert(stored.id).inserted,
                  count[scope, default: 0] < 20 else { throw PersistenceError.invalid }
            if let previous = last[scope] {
                guard first >= previous.lastObserved, previous.observation != observation
                else { throw PersistenceError.invalid }
            }
            let entry = Entry(id: stored.id, scope: scope, observation: observation,
                              firstObserved: first, lastObserved: end)
            history.entries.append(entry)
            count[scope, default: 0] += 1
            last[scope] = entry
        }
        return history
    }

}
