import Foundation

/// What changed in the signature between two builds of the same application.
///
/// The useful comparison is not "are these signatures different" — every rebuild produces a new
/// CDHash — but which of the things that carry meaning moved: who signed it, under which team,
/// with what runtime protections, and which entitlements it now asks for. An entitlement that
/// appeared between two releases is the single most informative line a supply-chain reader can
/// get out of a signature, and it is invisible in either build on its own.
///
/// Nothing here is graded. A change is reported as a change; whether it is a good one is the
/// reader's call, and the vocabulary stays out of the way of that judgement.
struct SignatureComparison: Sendable, Equatable {
    struct Change: Sendable, Equatable, Identifiable {
        enum Kind: String, Sendable {
            case added = "Added", removed = "Removed", changed = "Changed", unchanged = "Unchanged"
        }

        let field: String
        let before: String?
        let after: String?
        let kind: Kind
        var id: String { "\(field)\u{1}\(before ?? "")\u{1}\(after ?? "")" }
    }

    let leftName: String
    let rightName: String
    let changes: [Change]
    /// Entitlement keys, kept apart from the field list because there can be dozens.
    let entitlementChanges: [Change]

    var differences: [Change] { changes.filter { $0.kind != .unchanged } }
    var entitlementDifferences: [Change] { entitlementChanges.filter { $0.kind != .unchanged } }
    var hasDifferences: Bool { !differences.isEmpty || !entitlementDifferences.isEmpty }

    /// The changes worth saying out loud, in the inspector's flat voice.
    var observations: [SignatureObservation] {
        var result: [SignatureObservation] = []
        if let team = changes.first(where: { $0.field == "Team ID" && $0.kind != .unchanged }) {
            result.append(.init(tone: .notable, title: "Team identifier changed",
                                evidence: "\(team.before ?? "none") became \(team.after ?? "none"). Vendors do move teams — after an acquisition, or when a certificate is reissued — so this is worth knowing rather than worth alarm."))
        }
        if let signer = changes.first(where: { $0.field == "Signer" && $0.kind != .unchanged }) {
            result.append(.init(tone: .information, title: "Signing identity changed",
                                evidence: "\(signer.before ?? "none") became \(signer.after ?? "none")."))
        }
        if let type = changes.first(where: { $0.field == "Signature Type" && $0.kind != .unchanged }) {
            result.append(.init(tone: .information, title: "Distribution channel changed",
                                evidence: "\(type.before ?? "none") became \(type.after ?? "none")."))
        }
        let added = entitlementChanges.filter { $0.kind == .added }
        if !added.isEmpty {
            result.append(.init(tone: .notable, title: "\(added.count) entitlement\(added.count == 1 ? "" : "s") added",
                                evidence: added.map(\.field).joined(separator: ", ")))
        }
        let removed = entitlementChanges.filter { $0.kind == .removed }
        if !removed.isEmpty {
            result.append(.init(tone: .information, title: "\(removed.count) entitlement\(removed.count == 1 ? "" : "s") removed",
                                evidence: removed.map(\.field).joined(separator: ", ")))
        }
        if let runtime = changes.first(where: { $0.field == "Hardened Runtime" && $0.kind != .unchanged }),
           runtime.after == EvidenceState.no.rawValue {
            result.append(.init(tone: .notable, title: "Hardened Runtime no longer enabled",
                                evidence: "The newer build does not set CS_RUNTIME, which the older one did."))
        }
        if result.isEmpty, hasDifferences {
            result.append(.init(tone: .information, title: "Signing configuration unchanged",
                                evidence: "Only the build itself differs: the identity, protections and entitlements are the same."))
        }
        return result
    }

    static func compare(_ left: CodeSignatureAnatomy, _ right: CodeSignatureAnatomy,
                        leftName: String? = nil, rightName: String? = nil) -> SignatureComparison {
        var changes: [Change] = []

        func compare(_ field: String, _ before: String?, _ after: String?) {
            let kind: Change.Kind = switch (before, after) {
            case let (a?, b?) where a == b: .unchanged
            case (nil, nil): .unchanged
            case (nil, _?): .added
            case (_?, nil): .removed
            default: .changed
            }
            changes.append(.init(field: field, before: before, after: after, kind: kind))
        }

        compare("Version", left.bundleVersion, right.bundleVersion)
        compare("Status", left.statusLabel, right.statusLabel)
        compare("Signature Type", left.signatureType.rawValue, right.signatureType.rawValue)
        compare("Signer", left.signer?.commonName, right.signer?.commonName)
        compare("Team ID", left.teamIdentifier, right.teamIdentifier)
        compare("Signing Identifier", left.signingIdentifier, right.signingIdentifier)
        compare("Bundle Identifier", left.bundleIdentifier, right.bundleIdentifier)
        compare("Hardened Runtime", left.hardenedRuntime.rawValue, right.hardenedRuntime.rawValue)
        compare("Library Validation", left.libraryValidation.rawValue, right.libraryValidation.rawValue)
        compare("App Sandbox", left.sandbox.rawValue, right.sandbox.rawValue)
        compare("Notarization", left.distribution.rawValue, right.distribution.rawValue)
        compare("Stapled Ticket", left.stapledTicket.rawValue, right.stapledTicket.rawValue)
        compare("Secure Timestamp",
                left.secureTimestamp?.formatted(date: .abbreviated, time: .omitted),
                right.secureTimestamp?.formatted(date: .abbreviated, time: .omitted))
        compare("Signing Flags", left.flags.map(\.constant).sorted().joined(separator: " "),
                right.flags.map(\.constant).sorted().joined(separator: " "))
        compare("Designated Requirement", left.designatedRequirement?.rawValue, right.designatedRequirement?.rawValue)
        compare("Code Directory Hash", left.cdHash, right.cdHash)
        compare("Nested Components",
                left.nestedCode.isEmpty ? nil : "\(left.nestedCode.count)",
                right.nestedCode.isEmpty ? nil : "\(right.nestedCode.count)")

        var entitlementChanges: [Change] = []
        let before = Dictionary(left.entitlements.map { ($0.key, $0.value.display) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(right.entitlements.map { ($0.key, $0.value.display) }, uniquingKeysWith: { first, _ in first })
        for key in Set(before.keys).union(after.keys).sorted() {
            let old = before[key]
            let new = after[key]
            guard old != new else {
                entitlementChanges.append(.init(field: key, before: old, after: new, kind: .unchanged))
                continue
            }
            let kind: Change.Kind = old == nil ? .added : (new == nil ? .removed : .changed)
            entitlementChanges.append(.init(field: key, before: old, after: new, kind: kind))
        }

        return SignatureComparison(leftName: leftName ?? left.name, rightName: rightName ?? right.name,
                                   changes: changes, entitlementChanges: entitlementChanges)
    }
}
