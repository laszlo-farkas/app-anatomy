import Foundation

/// Bounded local evidence history. The narrow, versioned codec does not
/// serialize the full analysis report, app URL, signed identity, raw purpose
/// strings, actual permissions, or network endpoints. No filesystem writes,
/// enrollment, or background action happens in this model.
struct UpdateMonitorHistory: Equatable, Sendable {
    typealias Evidence = UpdateMonitorEvidence
    typealias Scope = Evidence.Scope
    static let maximumEncodedBytes = 4 * 1024 * 1024
    static let maximumScopes = 64
    static let maximumSnapshotsPerScope = 12

    enum AttemptStatus: String, Codable, Sendable {
        case accepted, changed, signingIdentityChanged, invalidSignature, unavailable
    }

    struct Attempt: Codable, Equatable, Sendable {
        let status: AttemptStatus
        let date: Double
        var attemptedAt: Date { Date(timeIntervalSinceReferenceDate: date) }
    }

    enum RecordResult: Equatable, Sendable {
        case recorded, unchanged, failedAttemptRecorded, notApproved, stale, invalid, capacity
    }
    enum PersistenceError: Error, Equatable { case invalid, capacity }

    private enum State: String, Codable, Sendable { case complete, partial, unavailable }
    private struct StoredSection<Row: Hashable & Codable & Sendable>: Codable, Equatable, Sendable {
        let state: State
        let rows: [Row]

        init(_ value: Evidence.Section<Row>, sortedBy: (Row, Row) -> Bool) {
            switch value {
            case .complete(let rows): state = .complete; self.rows = rows.sorted(by: sortedBy)
            case .partial: state = .partial; rows = []
            case .unavailable: state = .unavailable; rows = []
            }
        }

        func restored(maximum: Int, valid: (Row) -> Bool,
                      sortedBy: (Row, Row) -> Bool) throws -> Evidence.Section<Row> {
            guard rows.count <= maximum, Set(rows).count == rows.count,
                  rows.allSatisfy(valid), rows.sorted(by: sortedBy) == rows,
                  state == .complete || rows.isEmpty else { throw PersistenceError.invalid }
            switch state {
            case .complete: return .complete(Set(rows))
            case .partial: return .partial
            case .unavailable: return .unavailable
            }
        }
    }

    private struct Snapshot: Codable, Equatable, Sendable {
        let inspectedAt: Double
        let version: String?
        let build: String?
        let components: StoredSection<Evidence.Component>
        let declarations: StoredSection<Evidence.PrivacyFact>
        let launchd: StoredSection<Evidence.Job>
        let rootCodeFingerprint: String?
        let rootCapabilities: StoredSection<Evidence.PrivacyFact>?
        let nestedCode: StoredSection<Evidence.NestedCode>?

        init(_ evidence: Evidence) throws {
            guard evidence.localSignature == .valid, evidence.signingCapabilities == .unavailable else {
                throw PersistenceError.invalid
            }
            inspectedAt = evidence.inspectedAt.timeIntervalSinceReferenceDate
            version = evidence.version; build = evidence.build
            components = .init(evidence.components, sortedBy: Self.componentOrder)
            declarations = .init(evidence.declarations, sortedBy: Self.declarationOrder)
            launchd = .init(evidence.launchd, sortedBy: Self.jobOrder)
            rootCodeFingerprint=evidence.rootCodeFingerprint
            rootCapabilities=evidence.rootCapabilities == .unavailable ? nil : .init(evidence.rootCapabilities, sortedBy: Self.declarationOrder)
            nestedCode=evidence.nestedCode == .unavailable ? nil : .init(evidence.nestedCode,sortedBy:Self.nestedOrder)
            _ = try restored(scope: evidence.scope)
        }

        static func componentOrder(_ a: Evidence.Component, _ b: Evidence.Component) -> Bool {
            (a.path, a.kind) < (b.path, b.kind)
        }
        static func nestedOrder(_ a: Evidence.NestedCode,_ b: Evidence.NestedCode)->Bool {
            (a.path,a.kind,a.fingerprint)<(b.path,b.kind,b.fingerprint)
        }
        static func declarationOrder(_ a: Evidence.PrivacyFact, _ b: Evidence.PrivacyFact) -> Bool {
            (a.component, a.category, a.key) < (b.component, b.category, b.key)
        }
        static func jobOrder(_ a: Evidence.Job, _ b: Evidence.Job) -> Bool {
            (a.path, a.kind, a.label, a.bundledProgram ?? "") < (b.path, b.kind, b.label, b.bundledProgram ?? "")
        }

        func sameState(as other: Snapshot) -> Bool {
            version == other.version && build == other.build &&
                components == other.components && declarations == other.declarations &&
                launchd == other.launchd && rootCodeFingerprint == other.rootCodeFingerprint && rootCapabilities == other.rootCapabilities && nestedCode == other.nestedCode
        }

        func restored(scope: Scope) throws -> Evidence {
            guard validScope(scope), validDate(inspectedAt),
                  version.map({ safeText($0, limit: 128) }) ?? true,
                  build.map({ safeText($0, limit: 128) }) ?? true,
                  rootCodeFingerprint.map(Evidence.validFingerprint) ?? true else { throw PersistenceError.invalid }
            let c = try components.restored(maximum: 600, valid: {
                LaunchdDeclaration.validPath($0.path, absolute: false) &&
                    BundleComponentType(rawValue: $0.kind) != nil
            }, sortedBy: Self.componentOrder)
            let d = try declarations.restored(maximum: 4_096, valid: {
                ($0.component == "." || LaunchdDeclaration.validPath($0.component, absolute: false)) &&
                safeText($0.key, limit: 512) && !$0.key.contains("/") &&
                PrivacyCatalog.isUsageDescriptionKey($0.key) &&
                $0.category == (PrivacyCatalog.definition(for: $0.key)?.category ?? .other).rawValue
            }, sortedBy: Self.declarationOrder)
            let root = try rootCapabilities?.restored(maximum: PrivacyCatalog.capabilities.count,
                valid: Evidence.validRootCapability, sortedBy: Self.declarationOrder) ?? .unavailable
            guard rootCapabilities == nil || root != .unavailable else {throw PersistenceError.invalid}
            let nested=try nestedCode?.restored(maximum:UpdateMonitorNestedCode.maximum,valid:Evidence.validNested,sortedBy:Self.nestedOrder) ?? .unavailable
            guard nestedCode == nil || nested != .unavailable else{throw PersistenceError.invalid}
            if case .complete(let rows)=nested {
                guard case .complete(let inventory)=c,
                      Set(rows.map(\.path)).count==rows.count,
                      Set(rows.map{Evidence.Component(path:$0.path,kind:$0.kind)}) ==
                        Set(inventory.filter{BundleComponentType(rawValue:$0.kind).map(UpdateMonitorNestedCode.eligible)==true})
                else{throw PersistenceError.invalid}
            }
            let j = try launchd.restored(maximum: 128, valid: {
                let folder: String
                switch $0.kind {
                case AnatomyEntityType.launchAgent.rawValue: folder = "LaunchAgents"
                case AnatomyEntityType.launchDaemon.rawValue: folder = "LaunchDaemons"
                default: return false
                }
                let pieces = $0.path.split(separator: "/", omittingEmptySubsequences: false)
                return LaunchdDeclaration.validPath($0.path, absolute: false) &&
                    pieces.count == 4 && pieces[0] == "Contents" && pieces[1] == "Library" &&
                    pieces[2] == Substring(folder) && pieces[3].hasSuffix(".plist") &&
                    safeText($0.label, limit: 512) &&
                    ($0.bundledProgram.map { LaunchdDeclaration.validPath($0, absolute: false) } ?? true)
            }, sortedBy: Self.jobOrder)
            guard Set(components.rows.map(\.path)).count == components.rows.count,
                  Set(launchd.rows.map(\.path)).count == launchd.rows.count else { throw PersistenceError.invalid }
            // Bound one row collection as well as the entire encoded history.
            // Keep each reduction independently typed. Older/slower Swift
            // compilers can exhaust expression-solving time for the combined
            // generic reductions; the byte-counting policy is unchanged.
            let componentBytes: Int = components.rows.reduce(0) { total, row in
                total + row.path.utf8.count + row.kind.utf8.count
            }
            let declarationBytes: Int = declarations.rows.reduce(0) { total, row in
                total + row.component.utf8.count + row.category.utf8.count + row.key.utf8.count
            }
            let launchdBytes: Int = launchd.rows.reduce(0) { total, row in
                let programBytes = row.bundledProgram?.utf8.count ?? 0
                return total + row.path.utf8.count + row.kind.utf8.count + row.label.utf8.count + programBytes
            }
            let nestedBytes: Int = nestedCode?.rows.reduce(0) { total, row in
                total + row.path.utf8.count + row.kind.utf8.count + row.fingerprint.utf8.count
            } ?? 0
            let size = componentBytes + declarationBytes + launchdBytes + nestedBytes
            guard size <= 512 * 1024 else { throw PersistenceError.capacity }
            return .init(scope: scope, inspectedAt: Date(timeIntervalSinceReferenceDate: inspectedAt),
                         version: version, build: build, components: c, declarations: d,
                         signingCapabilities: .unavailable, launchd: j, localSignature: .valid,rootCodeFingerprint:rootCodeFingerprint,rootCapabilities:root,nestedCode:nested)
        }
    }

    private struct StoredScope: Codable, Equatable, Sendable {
        let scope: String
        var snapshots: [Snapshot]
        var latest: Attempt
    }
    private struct Envelope: Codable, Equatable, Sendable {
        let version: Int
        let scopes: [StoredScope]
    }

    private var scopes: [StoredScope] = []

    func snapshots(for scope: Scope) -> [Evidence] {
        // Only validated state ever enters scopes. Do not silently restore
        // a partial history if a future schema's validation changes.
        guard let stored = scopes.first(where: { $0.scope == scope.digest }),
              let restored = try? stored.snapshots.map({ try $0.restored(scope: scope) }) else { return [] }
        return restored
    }
    func latestAttempt(for scope: Scope) -> Attempt? {
        scopes.first(where: { $0.scope == scope.digest })?.latest
    }

    /// The caller must enforce exact live capture approval before proposing
    /// an outcome. A failed scan records only status/time, not a new baseline.
    /// No approval, stale evidence or exceeding a bound mutates any history.
    mutating func record(_ outcome: UpdateMonitorCapture.Outcome, approvedScope: Scope,
                         attemptedAt: Date, explicitlyApproved: Bool) -> RecordResult {
        guard explicitlyApproved, !Task.isCancelled, outcome != .notApproved else { return .notApproved }
        let time = attemptedAt.timeIntervalSinceReferenceDate
        guard Self.validScope(approvedScope), Self.validDate(time) else { return .invalid }
        var proposed = self
        let existing = proposed.scopes.firstIndex { $0.scope == approvedScope.digest }
        if let existing, proposed.scopes[existing].latest.date >= time { return .stale }
        let status: AttemptStatus
        var snapshot: Snapshot?
        switch outcome {
        case .accepted(let evidence):
            guard evidence.scope == approvedScope, evidence.inspectedAt <= attemptedAt else { return .invalid }
            if let existing, evidence.inspectedAt.timeIntervalSinceReferenceDate <= proposed.scopes[existing].latest.date { return .stale }
            do { snapshot = try Snapshot(evidence) }
            catch PersistenceError.capacity { return .capacity }
            catch { return .invalid }
            status = .accepted
        case .changed: status = .changed
        case .signingIdentityChanged: status = .signingIdentityChanged
        case .invalidSignature: status = .invalidSignature
        case .unavailable: status = .unavailable
        case .notApproved: return .notApproved
        }
        var row = existing.map { proposed.scopes[$0] } ??
            .init(scope: approvedScope.digest, snapshots: [], latest: .init(status: status, date: time))
        row.latest = .init(status: status, date: time)
        var result: RecordResult = .failedAttemptRecorded
        if let snapshot {
            if let previous = row.snapshots.last, previous.sameState(as: snapshot) {
                result = .unchanged
            } else {
                row.snapshots.append(snapshot)
                if row.snapshots.count > Self.maximumSnapshotsPerScope { row.snapshots.removeFirst() }
                result = .recorded
            }
        }
        if let existing { proposed.scopes[existing] = row }
        else {
            guard proposed.scopes.count < Self.maximumScopes else { return .capacity }
            proposed.scopes.append(row)
            proposed.scopes.sort { $0.scope < $1.scope }
        }
        do { _ = try proposed.encoded() }
        catch PersistenceError.capacity { return .capacity }
        catch { return .invalid }
        guard !Task.isCancelled else { return .notApproved }
        self = proposed
        return result
    }

    mutating func forget(_ scope: Scope, explicitlyApproved: Bool) {
        guard explicitlyApproved, !Task.isCancelled else { return }
        scopes.removeAll { $0.scope == scope.digest }
    }

    func encoded() throws -> Data {
        guard scopes.count <= Self.maximumScopes else { throw PersistenceError.capacity }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Exact v1 representation remains readable for old snapshots without
        // a fingerprint. Introduce v2 only when fingerprint evidence exists.
        let version=scopes.contains{$0.snapshots.contains{$0.nestedCode != nil}} ? 4 :
            scopes.contains{$0.snapshots.contains{$0.rootCapabilities != nil}} ? 3 :
            scopes.contains{$0.snapshots.contains{$0.rootCodeFingerprint != nil}} ? 2:1
        let bytes = try encoder.encode(Envelope(version: version, scopes: scopes))
        guard bytes.count <= Self.maximumEncodedBytes else { throw PersistenceError.capacity }
        return bytes
    }

    static func decoded(_ bytes: Data) throws -> Self {
        guard bytes.count <= maximumEncodedBytes,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: bytes),
              [1,2,3,4].contains(envelope.version), envelope.scopes.count <= maximumScopes,
              Set(envelope.scopes.map(\.scope)).count == envelope.scopes.count,
              envelope.scopes.map(\.scope) == envelope.scopes.map(\.scope).sorted() else { throw PersistenceError.invalid }
        for row in envelope.scopes {
            let scope = Scope(digest: row.scope)
            guard validScope(scope), validDate(row.latest.date),
                  row.snapshots.count <= maximumSnapshotsPerScope,
                  row.latest.status != .accepted || !row.snapshots.isEmpty else { throw PersistenceError.invalid }
            var previous: Snapshot?
            for snapshot in row.snapshots {
                _ = try snapshot.restored(scope: scope)
                guard snapshot.inspectedAt <= row.latest.date,
                      previous.map({ $0.inspectedAt < snapshot.inspectedAt && !$0.sameState(as: snapshot) }) ?? true
                else { throw PersistenceError.invalid }
                previous = snapshot
            }
        }
        var history = Self()
        history.scopes = envelope.scopes
        // The writer's one canonical format is required. Reject ignored
        // unknown fields, duplicate JSON names, malformed or noncanonical
        // representations rather than silently normalizing an edited file.
        guard try history.encoded() == bytes else { throw PersistenceError.invalid }
        return history
    }

    private static func validScope(_ scope: Scope) -> Bool {
        scope.digest.utf8.count == 64 && scope.digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func validDate(_ value: Double) -> Bool {
        value.isFinite && (-978_307_200...3_124_137_600).contains(value)
    }
    private static func safeText(_ value: String, limit: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= limit &&
            !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}
