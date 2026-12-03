import Foundation

/// What a Safe Uninstall would remove, decided before anything is touched.
///
/// The plan is the second level of the feature, and it is built entirely out of the first:
/// nothing enters it that the analysis could not explain. The defaults are conservative by
/// policy, not by accident — only `Confirmed` items arrive selected, and a person can always
/// widen or narrow that by hand before the plan is carried out.
struct UninstallPlan: Sendable {
    /// Why an item may or may not be removed by App Anatomy.
    ///
    /// Kept apart from `RelatedFile.DeletionSafety`, which describes the finding. This
    /// describes what *this application* is willing and able to do about it.
    enum Eligibility: String, Sendable, CaseIterable {
        /// Confirmed, exclusively this app's, and inside a folder the user can write to.
        case removable = "Ready to Remove"
        /// Supported by evidence, but not decisively. Off by default.
        case reviewFirst = "Review First"
        /// Another application may rely on it. Off by default, and kept unless asked.
        case shared = "Shared"
        /// A name resemblance and nothing more. Never selected automatically.
        case nameMatchOnly = "Name Match Only"
        /// Removing it needs administrator rights, which App Anatomy never asks for.
        case needsAdministrator = "Needs Administrator"
        /// The system protects it. It cannot be removed and should not be.
        case systemProtected = "Protected by the System"

        /// Whether App Anatomy can carry this out at all. The rest are shown, never acted on.
        var isActionable: Bool {
            switch self {
            case .removable, .reviewFirst, .shared, .nameMatchOnly: true
            case .needsAdministrator, .systemProtected: false
            }
        }

        /// What the reader needs to know about this group before deciding.
        var explanation: String {
            switch self {
            case .removable:
                "Confirmed to belong to this application, in a folder you can change yourself."
            case .reviewFirst:
                "The evidence supports this application without being decisive. Read it before including these."
            case .shared:
                "Another installed application may rely on these. Keeping them is the safe answer."
            case .nameMatchOnly:
                "These only resemble the application's name. That is not evidence of ownership, so they are never selected for you."
            case .needsAdministrator:
                "These live where only an administrator can write. App Anatomy asks for no elevated rights, so it will not remove them; the paths are listed so you can deal with them deliberately."
            case .systemProtected:
                "macOS protects these. Nothing can remove them, and nothing should try."
            }
        }

        var symbol: String {
            switch self {
            case .removable: "checkmark.circle"
            case .reviewFirst: "eye"
            case .shared: "person.2"
            case .nameMatchOnly: "exclamationmark.circle"
            case .needsAdministrator: "lock"
            case .systemProtected: "lock.shield"
            }
        }
    }

    struct Item: Identifiable, Sendable {
        let file: RelatedFile
        let eligibility: Eligibility
        /// Whether this item will be moved to the Trash when the plan is carried out.
        var isSelected: Bool

        var id: String { file.id }

        /// Whether the reader may change their mind about it at all.
        var isSelectable: Bool { eligibility.isActionable }
    }

    var items: [Item]
    /// Components that were running when the plan was made. They are stopped first, because
    /// a running application rewrites the files being removed.
    let running: RunningState

    /// The one place the default selection policy lives.
    ///
    /// `Confirmed` and exclusively this application's is the only thing selected for anyone.
    /// Everything else — likely, shared, name-resemblance — starts off, however convenient
    /// the opposite would be. "Never delete what we cannot explain" is only meaningful if
    /// the default respects it.
    static func proposing(_ report: UninstallReport) -> UninstallPlan {
        UninstallPlan(
            items: report.files.map { file in
                let eligibility = eligibility(for: file)
                return Item(file: file, eligibility: eligibility,
                            isSelected: eligibility == .removable)
            },
            running: report.running
        )
    }

    static func eligibility(for file: RelatedFile) -> Eligibility {
        switch file.deletionSafety {
        case .protected: return .systemProtected
        case .shared: return .shared
        default: break
        }
        if file.requiresPrivileges { return .needsAdministrator }
        if file.isShared { return .shared }
        if file.confidence == .possible { return .nameMatchOnly }
        return file.confidence == .confirmed && file.deletionSafety == .safe ? .removable : .reviewFirst
    }

    subscript(id: String) -> Item? {
        items.first { $0.id == id }
    }

    mutating func select(_ id: String, _ isSelected: Bool) {
        guard let position = items.firstIndex(where: { $0.id == id }), items[position].isSelectable else { return }
        items[position].isSelected = isSelected
    }

    /// Selects or clears everything a policy allows to be selected in one group.
    mutating func selectAll(_ eligibility: Eligibility, _ isSelected: Bool) {
        guard eligibility.isActionable else { return }
        for position in items.indices where items[position].eligibility == eligibility {
            items[position].isSelected = isSelected
        }
    }

    func items(_ eligibility: Eligibility) -> [Item] {
        items.filter { $0.eligibility == eligibility }
    }

    /// The groups that actually have items, in the order they should be read.
    var populatedGroups: [Eligibility] {
        Eligibility.allCases.filter { eligibility in items.contains { $0.eligibility == eligibility } }
    }

    var selected: [Item] { items.filter(\.isSelected) }
    var kept: [Item] { items.filter { !$0.isSelected } }

    /// Bytes that would be freed, or `nil` when nothing selected has a known size.
    ///
    /// A lower bound whenever a selected item could not be measured, which is why the
    /// preview says "at least" rather than promising a number.
    var selectedBytes: Int64? {
        let known = selected.compactMap(\.file.bytes)
        return known.isEmpty ? nil : known.reduce(0, +)
    }

    var selectionIsLowerBound: Bool { selected.contains { $0.file.bytes == nil } }

    /// Whether the application bundle itself is included, which decides whether the library
    /// needs rescanning afterwards.
    var includesApplicationBundle: Bool {
        selected.contains { $0.file.category == .application }
    }

    var canProceed: Bool { !selected.isEmpty }
}

/// What actually happened, item by item.
///
/// Recorded per item rather than as a count, because "could not remove" is as much a result
/// as "removed" and the reader deserves to know which is which.
struct UninstallOutcome: Sendable {
    struct Result: Identifiable, Sendable {
        let file: RelatedFile
        /// Where the item now lives in the Trash, when the system reported it.
        let trashedAt: URL?
        /// Why it could not be moved, when it could not.
        let failure: String?

        var id: String { file.id }
        var isRemoved: Bool { failure == nil }
    }

    let results: [Result]
    /// Items deliberately left alone, including everything App Anatomy will not touch.
    let keptCount: Int
    /// Items that were left because they need administrator rights.
    let administratorCount: Int
    /// Findings that only resembled the app's name and were never proposed for removal.
    let nameMatchCount: Int
    let finishedAt: Date

    var removed: [Result] { results.filter(\.isRemoved) }
    var failed: [Result] { results.filter { !$0.isRemoved } }

    /// Bytes recovered, counting only what was both removed and measured.
    var recoveredBytes: Int64? {
        let known = removed.compactMap(\.file.bytes)
        return known.isEmpty ? nil : known.reduce(0, +)
    }

    var recoveryIsLowerBound: Bool { removed.contains { $0.file.bytes == nil } }

    /// Whether everything asked for was carried out.
    var isComplete: Bool { failed.isEmpty }
}
