import Foundation

/// What changed between two sets of capabilities: two versions of one application, or two parts
/// of the same one put side by side.
///
/// A single build's entitlements are a snapshot, and a reader has no way to tell which of them
/// are new. A network-server entitlement that appeared between 1.4 and 1.5, a library-validation
/// exception that was added, an App Group that became two — none of that is visible in either
/// build alone, and all of it is plain in the difference. The same machinery answers the other
/// question §38 asks: how the helper's capabilities differ from the application's.
///
/// The vocabulary stays neutral. A new entitlement is *added*, never *worse*. An application
/// that adds `allow-jit` may have adopted a JavaScript engine, and an inspector that called that
/// a regression would be wrong most of the time while sounding certain.
struct EntitlementsComparison: Sendable, Equatable {
    struct Change: Sendable, Equatable, Identifiable {
        enum Kind: String, Sendable {
            case added = "Added", removed = "Removed", changed = "Changed", unchanged = "Unchanged"

            var symbol: String {
                switch self {
                case .added: "plus.circle"
                case .removed: "minus.circle"
                case .changed: "arrow.left.arrow.right.circle"
                case .unchanged: "equal.circle"
                }
            }
        }

        /// What changed: an entitlement key, or the name of a capability.
        let field: String
        /// The key behind the row, where the row is about one. Nil for a derived capability.
        let key: String?
        let before: String?
        let after: String?
        let kind: Kind
        let category: EntitlementCategory?

        var id: String { "\(field)\u{1}\(before ?? "")\u{1}\(after ?? "")" }
    }

    let leftName: String
    let rightName: String
    /// One row per entitlement key, which is the level a reviewer actually diffs at.
    let entitlementChanges: [Change]
    /// One row per headline capability, so "Sandbox: Enabled / Not Present" reads straight across.
    let capabilityChanges: [Change]
    /// Group and container membership, where the interesting change is a list growing.
    let sharedResourceChanges: [Change]
    /// Components present on one side and not the other. Empty when two components are compared.
    let componentChanges: [Change]

    var added: [Change] { entitlementChanges.filter { $0.kind == .added } }
    var removed: [Change] { entitlementChanges.filter { $0.kind == .removed } }
    var changed: [Change] { entitlementChanges.filter { $0.kind == .changed } }

    var differences: [Change] {
        (capabilityChanges + entitlementChanges + sharedResourceChanges + componentChanges)
            .filter { $0.kind != .unchanged }
    }

    var hasDifferences: Bool { !differences.isEmpty }

    // MARK: - Two components

    /// Two separately signed pieces of code, compared key by key.
    ///
    /// Used for both questions: the main application against its helper, and one build of an
    /// application against another.
    static func between(_ left: EntitlementsComponent, _ right: EntitlementsComponent,
                        leftName: String, rightName: String) -> EntitlementsComparison {
        EntitlementsComparison(
            leftName: leftName, rightName: rightName,
            entitlementChanges: entitlementChanges(left, right),
            capabilityChanges: capabilityChanges(left, right),
            sharedResourceChanges: sharedResourceChanges(left, right),
            componentChanges: [])
    }

    // MARK: - Two applications

    /// Two whole applications: their main capabilities, their entitlements, and what each ships.
    static func between(_ left: EntitlementsInspection, _ right: EntitlementsInspection) -> EntitlementsComparison {
        let leftMain = left.main
        let rightMain = right.main
        let entitlements = leftMain.flatMap { l in rightMain.map { entitlementChanges(l, $0) } } ?? []
        let capabilities = leftMain.flatMap { l in rightMain.map { capabilityChanges(l, $0) } } ?? []

        // Groups and containers are compared across the whole application rather than per
        // component: a group that moved from the app to its extension is the same group, and
        // reporting it as removed and added would be two lies for the price of one.
        let leftGroups = identifiers(left)
        let rightGroups = identifiers(right)
        var shared: [Change] = []
        for kind in [EntitlementRelationship.Kind.applicationGroup, .keychainGroup, .iCloudContainer] {
            shared += listChange(kind.rawValue, leftGroups[kind] ?? [], rightGroups[kind] ?? [],
                                 category: category(for: kind))
        }

        var components: [Change] = []
        let leftPaths = Set(left.components.map(\.path))
        let rightPaths = Set(right.components.map(\.path))
        for path in leftPaths.subtracting(rightPaths).sorted() {
            components.append(.init(field: "Component", key: nil, before: path, after: nil,
                                    kind: .removed, category: nil))
        }
        for path in rightPaths.subtracting(leftPaths).sorted() {
            components.append(.init(field: "Component", key: nil, before: nil, after: path,
                                    kind: .added, category: nil))
        }

        return EntitlementsComparison(
            leftName: "\(left.name)\(left.version.map { " \($0)" } ?? "")",
            rightName: "\(right.name)\(right.version.map { " \($0)" } ?? "")",
            entitlementChanges: entitlements, capabilityChanges: capabilities,
            sharedResourceChanges: shared, componentChanges: components)
    }

    // MARK: - Rows

    private static func entitlementChanges(_ left: EntitlementsComponent,
                                           _ right: EntitlementsComponent) -> [Change] {
        let leftValues = left.values
        let rightValues = right.values
        let keys = Set(leftValues.keys).union(rightValues.keys).sorted()
        return keys.map { key in
            let before = leftValues[key]
            let after = rightValues[key]
            let category = EntitlementCatalog.definition(for: key)?.category
                ?? EntitlementCatalog.inferredCategory(of: key)
            let kind: Change.Kind = switch (before, after) {
            case (nil, .some): .added
            case (.some, nil): .removed
            case let (.some(a), .some(b)): a == b ? .unchanged : .changed
            case (nil, nil): .unchanged
            }
            return Change(field: key, key: key, before: before?.display, after: after?.display,
                          kind: kind, category: category)
        }
    }

    /// The headline capabilities, as a reader states them rather than as keys.
    private static func capabilityChanges(_ left: EntitlementsComponent,
                                          _ right: EntitlementsComponent) -> [Change] {
        let before = left.overview
        let after = right.overview
        var result: [Change] = []

        func row(_ field: String, _ a: String, _ b: String, _ category: EntitlementCategory?) {
            result.append(.init(field: field, key: nil, before: a, after: b,
                                kind: a == b ? .unchanged : .changed, category: category))
        }

        row("App Sandbox", before.sandbox.rawValue, after.sandbox.rawValue, .sandbox)
        row("Outgoing Connections", before.networkClient.rawValue, after.networkClient.rawValue, .network)
        row("Incoming Connections", before.networkServer.rawValue, after.networkServer.rawValue, .network)
        row("User Selected Files", before.userSelectedFiles, after.userSelectedFiles, .fileAccess)
        row("Application Groups", "\(before.applicationGroups)", "\(after.applicationGroups)", .appGroups)
        row("Keychain Groups", "\(before.keychainGroups)", "\(after.keychainGroups)", .keychain)
        row("Apple Events", before.appleEvents.rawValue, after.appleEvents.rawValue, .automation)
        row("Hardened Runtime", left.hardenedRuntime.rawValue, right.hardenedRuntime.rawValue, .hardenedRuntime)
        row("Hardened Runtime Exceptions", "\(before.hardenedRuntimeExceptions)",
            "\(after.hardenedRuntimeExceptions)", .hardenedRuntime)
        row("Temporary Exceptions", "\(before.temporaryExceptions)", "\(after.temporaryExceptions)", .sandbox)
        row("Total Entitlements", "\(before.total)", "\(after.total)", nil)
        return result
    }

    private static func sharedResourceChanges(_ left: EntitlementsComponent,
                                              _ right: EntitlementsComponent) -> [Change] {
        listChange("Application Group", left.strings(EntitlementCatalog.applicationGroupsKey),
                   right.strings(EntitlementCatalog.applicationGroupsKey), category: .appGroups)
            + listChange("Keychain Access Group", left.strings(EntitlementCatalog.keychainGroupsKey),
                         right.strings(EntitlementCatalog.keychainGroupsKey), category: .keychain)
            + listChange("iCloud Container", left.strings(EntitlementCatalog.iCloudContainersKey),
                         right.strings(EntitlementCatalog.iCloudContainersKey), category: .iCloud)
    }

    /// One row per identifier that appears on only one side. Membership, not counts.
    private static func listChange(_ field: String, _ left: [String], _ right: [String],
                                   category: EntitlementCategory?) -> [Change] {
        var result: [Change] = []
        let leftSet = Set(left)
        let rightSet = Set(right)
        for value in leftSet.subtracting(rightSet).sorted() {
            result.append(.init(field: field, key: nil, before: value, after: nil,
                                kind: .removed, category: category))
        }
        for value in rightSet.subtracting(leftSet).sorted() {
            result.append(.init(field: field, key: nil, before: nil, after: value,
                                kind: .added, category: category))
        }
        return result
    }

    private static func identifiers(_ inspection: EntitlementsInspection)
        -> [EntitlementRelationship.Kind: [String]] {
        var result: [EntitlementRelationship.Kind: [String]] = [:]
        for relationship in inspection.relationships {
            result[relationship.kind, default: []].append(relationship.identifier)
        }
        return result
    }

    private static func category(for kind: EntitlementRelationship.Kind) -> EntitlementCategory? {
        switch kind {
        case .applicationGroup: .appGroups
        case .keychainGroup: .keychain
        case .iCloudContainer: .iCloud
        case .teamPrefix, .identifierNamespace: .distribution
        }
    }

    // MARK: - What the difference is worth saying

    /// The changes worth stating out loud, in the inspector's flat voice.
    var observations: [EntitlementObservation] {
        var result: [EntitlementObservation] = []
        if !added.isEmpty {
            result.append(.init(.notable,
                                "\(added.count) entitlement\(added.count == 1 ? "" : "s") added",
                                added.map(\.field).joined(separator: ", ")
                                    + ". A new entitlement has a reason behind it; this says what changed, not whether it should have."))
        }
        if !removed.isEmpty {
            result.append(.init(.information,
                                "\(removed.count) entitlement\(removed.count == 1 ? "" : "s") removed",
                                removed.map(\.field).joined(separator: ", ")))
        }
        if !changed.isEmpty {
            result.append(.init(.information,
                                "\(changed.count) entitlement value\(changed.count == 1 ? "" : "s") changed",
                                changed.map { "\($0.field): \($0.before ?? "none") → \($0.after ?? "none")" }
                                    .joined(separator: ", ")))
        }
        for row in capabilityChanges where row.kind == .changed && row.field == "App Sandbox" {
            result.append(.init(.notable, "App Sandbox state changed",
                                "\(row.before ?? "unknown") became \(row.after ?? "unknown")."))
        }
        let newGroups = sharedResourceChanges.filter { $0.kind == .added }
        if !newGroups.isEmpty {
            result.append(.init(.information,
                                "\(newGroups.count) shared identifier\(newGroups.count == 1 ? "" : "s") added",
                                newGroups.map { "\($0.field) \($0.after ?? "")" }.joined(separator: ", ")
                                    + ". Each names a container or keychain group shared with other code from the same team."))
        }
        if !componentChanges.isEmpty {
            let added = componentChanges.count { $0.kind == .added }
            let removed = componentChanges.count { $0.kind == .removed }
            result.append(.init(.information, "The set of signed components changed",
                                "\(added) added, \(removed) removed."))
        }
        return result
    }
}
