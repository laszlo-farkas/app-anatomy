import Foundation

/// What changed between two privacy profiles: two versions of one application, or two different
/// applications put side by side.
///
/// This is where the feature earns most of its transparency value. A single build's declarations
/// are a snapshot, and a reader has no way to tell which of them are new. A microphone
/// declaration that appeared between 1.4 and 1.5, a tracking flag that flipped to true, a
/// tracking domain nobody had seen before — none of that is visible in either build alone, and
/// all of it is plain in the difference.
///
/// The vocabulary stays neutral on purpose. A new declaration is reported as *added*, never as
/// *worse*: an app that adds a microphone declaration may have added dictation, and an inspector
/// that called that a regression would be wrong most of the time while sounding certain.
struct PrivacyComparison: Sendable, Equatable {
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
    /// One row per privacy area, so "Camera: Declared / Not Declared" reads straight across.
    let categoryChanges: [Change]
    /// One row per usage-description key, which is the level a reviewer actually diffs at.
    let declarationChanges: [Change]
    /// Tracking, domains and the manifest counts.
    let manifestChanges: [Change]

    var differences: [Change] {
        (categoryChanges + declarationChanges + manifestChanges).filter { $0.kind != .unchanged }
    }

    var hasDifferences: Bool { !differences.isEmpty }

    /// The changes worth saying out loud, in the inspector's flat voice.
    var observations: [PrivacyObservation] {
        var result: [PrivacyObservation] = []

        let added = declarationChanges.filter { $0.kind == .added }
        if !added.isEmpty {
            result.append(.init(.notable,
                                "\(added.count) privacy declaration\(added.count == 1 ? "" : "s") added",
                                added.map(\.field).joined(separator: ", ") + ". A new declaration has a reason behind it; this says what changed, not whether it should have."))
        }
        let removed = declarationChanges.filter { $0.kind == .removed }
        if !removed.isEmpty {
            result.append(.init(.information,
                                "\(removed.count) privacy declaration\(removed.count == 1 ? "" : "s") removed",
                                removed.map(\.field).joined(separator: ", ")))
        }
        if let tracking = manifestChanges.first(where: { $0.field == "Tracking" && $0.kind != .unchanged }) {
            result.append(.init(.notable, "Tracking declaration changed",
                                "\(tracking.before ?? "not stated") became \(tracking.after ?? "not stated"). This is what the manifest declares, not an observation of tracking."))
        }
        let newDomains = manifestChanges.filter { $0.field.hasPrefix("Tracking domain") && $0.kind == .added }
        if !newDomains.isEmpty {
            result.append(.init(.notable,
                                "\(newDomains.count) new tracking domain\(newDomains.count == 1 ? "" : "s")",
                                newDomains.compactMap(\.after).joined(separator: ", ")))
        }
        let newData = manifestChanges.filter { $0.field.hasPrefix("Collected data") && $0.kind == .added }
        if !newData.isEmpty {
            result.append(.init(.information,
                                "\(newData.count) new collected data type\(newData.count == 1 ? "" : "s") declared",
                                newData.compactMap(\.after).joined(separator: ", ")))
        }
        if result.isEmpty {
            result.append(.init(.confirmed, "No privacy declarations changed",
                                hasDifferences
                                    ? "The declared areas and the manifest say the same things in both."
                                    : "Both profiles declare exactly the same privacy metadata."))
        }
        return result
    }

    static func compare(_ left: PrivacyInspection, _ right: PrivacyInspection,
                        leftName: String? = nil, rightName: String? = nil) -> PrivacyComparison {
        func kind(_ before: String?, _ after: String?) -> Change.Kind {
            switch (before, after) {
            case let (a?, b?) where a == b: .unchanged
            case (nil, nil): .unchanged
            case (nil, _?): .added
            case (_?, nil): .removed
            default: .changed
            }
        }

        // One row per area, always, so a reader can scan the whole privacy surface of both
        // builds rather than only the parts that moved.
        let categoryChanges = PrivacyCategory.allCases.map { category -> Change in
            let before = left.category(category)?.declarationState.summary
            let after = right.category(category)?.declarationState.summary
            return Change(field: category.rawValue, before: before, after: after,
                          kind: kind(before, after))
        }

        var declarationChanges: [Change] = []
        let before = Dictionary(left.declarations.map { ($0.key, $0.usageDescription) },
                                uniquingKeysWith: { first, _ in first })
        let after = Dictionary(right.declarations.map { ($0.key, $0.usageDescription) },
                               uniquingKeysWith: { first, _ in first })
        for key in Set(before.keys).union(after.keys).sorted() {
            declarationChanges.append(Change(field: key, before: before[key], after: after[key],
                                             kind: kind(before[key], after[key])))
        }

        var manifestChanges: [Change] = []
        func manifestRow(_ field: String, _ old: String?, _ new: String?) {
            manifestChanges.append(Change(field: field, before: old, after: new, kind: kind(old, new)))
        }
        manifestRow("Privacy Manifests", "\(left.manifests.count)", "\(right.manifests.count)")
        // "Not stated" and "No" are different answers, and the diff keeps them different.
        func tracking(_ inspection: PrivacyInspection) -> String? {
            guard !inspection.manifests.isEmpty else { return nil }
            return inspection.aggregate.declaresTracking ? "Declared" : "Not declared"
        }
        manifestRow("Tracking", tracking(left), tracking(right))
        for domain in Set(left.aggregate.trackingDomains.keys).union(right.aggregate.trackingDomains.keys).sorted() {
            manifestRow("Tracking domain · \(domain)",
                        left.aggregate.trackingDomains[domain] == nil ? nil : domain,
                        right.aggregate.trackingDomains[domain] == nil ? nil : domain)
        }
        for type in Set(left.aggregate.collectedDataTypes.keys).union(right.aggregate.collectedDataTypes.keys).sorted() {
            manifestRow("Collected data · \(type)",
                        left.aggregate.collectedDataTypes[type] == nil ? nil : type,
                        right.aggregate.collectedDataTypes[type] == nil ? nil : type)
        }
        for api in Set(left.aggregate.requiredReasonAPIs.keys).union(right.aggregate.requiredReasonAPIs.keys).sorted() {
            manifestRow("Required-reason API · \(api)",
                        left.aggregate.requiredReasonAPIs[api] == nil ? nil : api,
                        right.aggregate.requiredReasonAPIs[api] == nil ? nil : api)
        }

        return PrivacyComparison(leftName: leftName ?? describe(left), rightName: rightName ?? describe(right),
                                 categoryChanges: categoryChanges,
                                 declarationChanges: declarationChanges,
                                 manifestChanges: manifestChanges)
    }

    private static func describe(_ inspection: PrivacyInspection) -> String {
        inspection.version.map { "\(inspection.name) \($0)" } ?? inspection.name
    }
}
