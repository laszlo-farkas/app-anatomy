import Foundation

/// Carries out a plan by moving items to the Trash.
///
/// There is no permanent-deletion path in this type, and that is deliberate: the recovery
/// story for a wrong judgement is the Trash, so removal that cannot be undone is not
/// offered at all. Items outside the user's reach are never attempted — the plan marks them
/// unactionable before this runs — because a failed `rm` on a system path teaches nothing
/// and an elevated one is not something App Anatomy asks for.
struct UninstallPerformer: Sendable {
    /// How one item is disposed of, returning where it landed.
    ///
    /// Injectable so the rules can be tested without putting anything in the real Trash.
    var trash: @Sendable (URL) throws -> URL? = { url in
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    /// Moves every selected item, data first and the application bundle last.
    ///
    /// The order matters on failure: if something cannot be moved, the application is still
    /// installed and can be analysed again, rather than gone with its leftovers intact.
    func perform(_ plan: UninstallPlan) -> UninstallOutcome {
        let ordered = plan.selected.sorted { lhs, rhs in
            (lhs.file.category == .application ? 1 : 0) < (rhs.file.category == .application ? 1 : 0)
        }
        var results: [UninstallOutcome.Result] = []
        for item in ordered {
            guard item.eligibility.isActionable else {
                results.append(.init(file: item.file, trashedAt: nil,
                                     failure: "App Anatomy does not remove items in this location."))
                continue
            }
            do {
                let destination = try trash(item.file.url)
                results.append(.init(file: item.file, trashedAt: destination, failure: nil))
            } catch {
                results.append(.init(file: item.file, trashedAt: nil,
                                     failure: error.localizedDescription))
            }
        }
        return UninstallOutcome(
            results: results,
            keptCount: plan.kept.count,
            administratorCount: plan.items(.needsAdministrator).count,
            nameMatchCount: plan.items(.nameMatchOnly).count,
            finishedAt: Date()
        )
    }
}
