import Foundation

/// Explicit, local opt-in for future app-level checks. Unlike history, this
/// separate registry necessarily contains the selected absolute bundle path.
/// It must live in an owner-only file, never in exports or AI evidence.
/// The digest is an identity key, not encryption or authentication. A
/// restored entry is only a target for fresh offline signature validation.
struct UpdateMonitorEnrollment: Equatable, Sendable {
    typealias Scope = UpdateMonitorEvidence.Scope
    static let maximumEntries = 32
    static let maximumEncodedBytes = 256 * 1024
    static let minimumInterval: TimeInterval = 60 * 60

    struct Entry: Codable, Equatable, Sendable {
        let id: UUID
        let path: String
        let scopeDigest: String
        let approvedAt: Double
        var scope: Scope { .init(digest: scopeDigest) }

        fileprivate var valid: Bool {
            LaunchdDeclaration.validPath(path, absolute: true) &&
                URL(fileURLWithPath:path).pathExtension.lowercased() == "app" &&
                scopeDigest.utf8.count == 64 &&
                scopeDigest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
                approvedAt.isFinite && (0...3_124_137_600).contains(approvedAt)
        }

        /// Fixed cadence. Repeated wakes and backwards clocks never create
        /// catch-up bursts. A future coordinator must serialize actual work.
        func isDue(at now: Date, lastAttempt: Date?) -> Bool {
            let time = now.timeIntervalSinceReferenceDate
            guard time.isFinite, time >= approvedAt else { return false }
            guard let lastAttempt else { return true }
            let previous = lastAttempt.timeIntervalSinceReferenceDate
            return previous.isFinite && time >= previous &&
                time - previous >= UpdateMonitorEnrollment.minimumInterval
        }
    }

    enum Result: Equatable, Sendable { case enrolled(Entry), alreadyEnrolled, conflictingPath, notApproved, invalid, capacity }
    enum CodecError: Error { case invalid }
    enum ScheduleStatus: String, Codable, Equatable, Sendable {
        case claimed, completed, unavailable, reviewRequired, notSaved
    }
    struct ScheduleAttempt: Codable, Equatable, Sendable {
        let enrollmentID: UUID
        let attemptID: UUID
        let startedAt: Double
        var status: ScheduleStatus
        var date: Date { Date(timeIntervalSinceReferenceDate:startedAt) }
        fileprivate var valid: Bool { startedAt.isFinite && (0...3_124_137_600).contains(startedAt) }
    }
    private struct Envelope: Codable {
        let version: Int
        let entries: [Entry]
        let attempts: [ScheduleAttempt]
    }
    private(set) var entries: [Entry] = []
    private(set) var attempts: [ScheduleAttempt] = []

    func attempt(for entry: Entry) -> ScheduleAttempt? {
        guard contains(entry) else { return nil }
        return attempts.first{$0.enrollmentID==entry.id}
    }

    /// A persisted claim precedes expensive verification. A crash or sleep
    /// leaves an appropriate backoff rather than retrying the same wake.
    /// No catch-up queue and no automatic un-suspension after identity change.
    func due(_ entry: Entry, at now: Date) -> Bool {
        guard contains(entry), !Task.isCancelled,
              attempt(for:entry)?.status != .reviewRequired else { return false }
        return entry.isDue(at:now,lastAttempt:attempt(for:entry)?.date)
    }

    mutating func claim(_ entry: Entry, at now: Date) -> ScheduleAttempt? {
        guard due(entry,at:now) else { return nil }
        let attempt=ScheduleAttempt(enrollmentID:entry.id,attemptID:UUID(),
                                    startedAt:now.timeIntervalSinceReferenceDate,status:.claimed)
        guard attempt.valid else { return nil }
        attempts.removeAll{$0.enrollmentID==entry.id}
        attempts.append(attempt)
        attempts.sort{$0.enrollmentID.uuidString<$1.enrollmentID.uuidString}
        return attempt
    }

    func owns(_ entry: Entry,_ claim: ScheduleAttempt) -> Bool {
        claim.status == .claimed && attempt(for:entry)==claim
    }

    mutating func finish(_ entry: Entry,_ claim: ScheduleAttempt,status: ScheduleStatus)->Bool {
        guard owns(entry,claim), status != .claimed,
              let index=attempts.firstIndex(of:claim) else { return false }
        attempts[index].status=status
        return true
    }

    /// Only a live, freshly reviewed capture approval can request enrollment.
    /// The caller must separately present the persistent monitoring consent.
    mutating func enroll(_ approval: UpdateMonitorCapture.Approval?,
                         explicitlyApproved: Bool, at date: Date) -> Result {
        guard explicitlyApproved, !Task.isCancelled, let approval else { return .notApproved }
        let entry = Entry(id: UUID(), path: approval.reviewedPath, scopeDigest: approval.scope.digest,
                          approvedAt: date.timeIntervalSinceReferenceDate)
        guard entry.valid else { return .invalid }
        if let existing = entries.first(where: { $0.path == entry.path }) {
            return existing.scope == entry.scope ? .alreadyEnrolled : .conflictingPath
        }
        guard !entries.contains(where: { $0.scope == entry.scope }),
              entries.count < Self.maximumEntries else { return .capacity }
        entries.append(entry)
        entries.sort { $0.path < $1.path }
        guard (try? encoded()) != nil else { entries.removeAll { $0.id == entry.id }; return .capacity }
        return .enrolled(entry)
    }

    func contains(_ entry: Entry) -> Bool { entries.contains(entry) }

    /// Exact entry/generation only; a stale disable cannot revoke a later
    /// re-enrollment. Identity changes need manual review, never silent swap.
    @discardableResult
    mutating func revoke(_ entry: Entry, explicitlyApproved: Bool) -> Bool {
        guard explicitlyApproved, !Task.isCancelled, contains(entry) else { return false }
        entries.removeAll { $0 == entry }
        attempts.removeAll { $0.enrollmentID == entry.id }
        return true
    }

    func encoded() throws -> Data {
        guard entries.count <= Self.maximumEntries,
              entries.allSatisfy(\.valid),
              entries.map(\.path) == entries.map(\.path).sorted(),
              Set(entries.map(\.path)).count == entries.count,
              Set(entries.map(\.scopeDigest)).count == entries.count,
              Set(entries.map(\.id)).count == entries.count,
              attempts.count<=entries.count, Set(attempts.map(\.enrollmentID)).count==attempts.count,
              Set(attempts.map(\.attemptID)).count==attempts.count,
              attempts.map({$0.enrollmentID.uuidString})==attempts.map({$0.enrollmentID.uuidString}).sorted(),
              attempts.allSatisfy({ attempt in
                  attempt.valid && entries.contains{$0.id==attempt.enrollmentID && $0.approvedAt<=attempt.startedAt}
              }) else { throw CodecError.invalid }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(Envelope(version:2, entries:entries, attempts:attempts))
        guard bytes.count <= Self.maximumEncodedBytes else { throw CodecError.invalid }
        return bytes
    }

    static func decoded(_ bytes: Data) throws -> Self {
        guard bytes.count <= maximumEncodedBytes,
              let value = try? JSONDecoder().decode(Envelope.self,from:bytes),
              value.version == 2, value.entries.count <= maximumEntries else { throw CodecError.invalid }
        var registry = Self()
        registry.entries = value.entries
        registry.attempts = value.attempts
        guard try registry.encoded() == bytes else { throw CodecError.invalid }
        return registry
    }
}

/// Separate private directory from observation history. Loading does not
/// create a file. No timer, app discovery, network, or auto-enrollment here.
struct UpdateMonitorEnrollmentStore: Sendable {
    private let file: LocalObservationSnapshotFile<UpdateMonitorEnrollment>

    init(directory: URL, beforeCommit: @escaping @Sendable () -> Void = {}) {
        file = .init(directory:directory, maximumEncodedBytes:UpdateMonitorEnrollment.maximumEncodedBytes,
                     empty:{ .init() }, decode:{ try .decoded($0) }, encode:{ try $0.encoded() },
                     beforeCommit:beforeCommit)
    }

    func load() throws -> UpdateMonitorEnrollment { try file.load() }
    func isCurrent(_ entry: UpdateMonitorEnrollment.Entry) -> Bool {
        (try? load().contains(entry)) == true
    }

    func enroll(_ approval: UpdateMonitorCapture.Approval?, explicitlyApproved: Bool, at date: Date = Date(),
                stillApproved: () -> Bool) throws -> UpdateMonitorEnrollment.Result {
        guard explicitlyApproved, stillApproved(), !Task.isCancelled else { return .notApproved }
        var probe = UpdateMonitorEnrollment()
        let proposed = probe.enroll(approval,explicitlyApproved:true,at:date)
        guard case .enrolled = proposed else { return proposed }
        do {
            return try file.transaction(create:true,commitAllowed:stillApproved) { registry in
                let result = registry.enroll(approval,explicitlyApproved:true,at:date)
                if case .enrolled = result { return (result,true) }
                return (result,false)
            } ?? .invalid
        } catch LocalObservationStoreError.revoked { return .notApproved }
    }

    @discardableResult
    func revoke(_ entry: UpdateMonitorEnrollment.Entry, explicitlyApproved: Bool) throws -> Bool {
        guard explicitlyApproved else { return false }
        return try file.transaction(create:false) { registry in
            let removed=registry.revoke(entry,explicitlyApproved:true)
            return (removed,removed)
        } ?? false
    }

    func claimDue(_ entry: UpdateMonitorEnrollment.Entry, at now: Date,
                  stillAllowed: () -> Bool) throws -> UpdateMonitorEnrollment.ScheduleAttempt? {
        guard stillAllowed(), !Task.isCancelled else {return nil}
        do {
            return try file.transaction(create:false,commitAllowed:stillAllowed) { registry in
                let claim=registry.claim(entry,at:now)
                return (claim,claim != nil)
            } ?? nil
        } catch LocalObservationStoreError.revoked { return nil }
    }

    func owns(_ entry: UpdateMonitorEnrollment.Entry,_ claim: UpdateMonitorEnrollment.ScheduleAttempt)->Bool {
        (try? load().owns(entry,claim)) == true
    }

    @discardableResult
    func finish(_ entry: UpdateMonitorEnrollment.Entry,_ claim: UpdateMonitorEnrollment.ScheduleAttempt,
                status: UpdateMonitorEnrollment.ScheduleStatus) throws -> Bool {
        try file.transaction(create:false) { registry in
            let changed=registry.finish(entry,claim,status:status)
            return (changed,changed)
        } ?? false
    }

    /// Re-open only a current, stored entry, validate the exact physical root
    /// and signing scope anew. Callers must also gate capture and commit on
    /// live enrollment and stop/drain workers before revocation completes.
    func resume(_ entry: UpdateMonitorEnrollment.Entry, stillAllowed: () -> Bool,
                verify: (URL) -> UpdateMonitorCapture.Verification = UpdateMonitorCapture.verifyOffline)
        -> UpdateMonitorCapture.Approval? {
        UpdateMonitorCapture.resume(entry, stillApproved:{
            guard stillAllowed(),let registry=try? load(),registry.contains(entry) else{return false}
            return registry.attempt(for:entry)?.status != .reviewRequired
        }, verify:verify)
    }
}
