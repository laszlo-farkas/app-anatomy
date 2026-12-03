import Foundation

/// What the reader has asked to see.
///
/// One filter for both views, applied to the model rather than to the drawing. The tree and the
/// graph are two renderings of the same thing, and a reader who narrows the graph to confirmed
/// relationships and then switches to the tree should find the tree narrowed the same way. It
/// also means the filtering is testable without a window.
struct AnatomyFilter: Sendable, Equatable {
    var search = ""
    /// Empty means every cluster. An explicit empty set would be a view of nothing, which
    /// nobody wants and no control can produce.
    var clusters: Set<AnatomyCluster> = []
    var relationshipGroups: Set<AnatomyRelationshipType.Group> = []
    /// The weakest relationship still shown. `unknown` admits everything.
    var minimumConfidence: RelationshipConfidence = .unknown
    /// Apple's frameworks, collapsed out of the way by default. They are the same several
    /// hundred in every application and say nothing about this one.
    var includeSystemDependencies = false
    /// Off by default for the same reason: a bundle's resources are one entity, and the reader
    /// who wants them can ask.
    var includeResources = true
    /// When set, only this entity's neighbourhood is shown.
    var focus: AnatomyEntity.ID?
    /// How many hops out from the focus. Ignored when nothing is focused.
    var depth = 2

    static let `default` = AnatomyFilter()

    var isNarrowed: Bool {
        !search.isEmpty || !clusters.isEmpty || !relationshipGroups.isEmpty
            || minimumConfidence != .unknown || includeSystemDependencies || focus != nil
    }

    /// The filter in words, for the line that says what is being looked at.
    var summary: String {
        var parts: [String] = []
        if !search.isEmpty { parts.append("matching “\(search)”") }
        if !clusters.isEmpty {
            parts.append(AnatomyCluster.presentationOrder.filter(clusters.contains)
                .map(\.rawValue).joined(separator: ", "))
        }
        if minimumConfidence != .unknown { parts.append("\(minimumConfidence.rawValue) and stronger") }
        if focus != nil { parts.append("within \(depth) \(depth == 1 ? "step" : "steps")") }
        return parts.joined(separator: " · ")
    }
}

extension ApplicationAnatomy {
    /// The part of the graph a filter admits, as a graph in its own right.
    ///
    /// Returning a whole `ApplicationAnatomy` rather than two arrays is what lets the views stay
    /// simple: the adjacency is reindexed for the subset, so "what hangs off this?" answers the
    /// filtered question without every caller remembering to re-check the filter.
    ///
    /// The application itself is always kept, whatever the filter says. A graph of an
    /// application with no application in it would have nothing to hang anything off, and a
    /// reader who narrowed to Privacy did not mean to throw away the thing being inspected.
    func filtered(by filter: AnatomyFilter) -> ApplicationAnatomy {
        var admitted = Set<AnatomyEntity.ID>()
        for entity in entities where admits(entity, filter) { admitted.insert(entity.id) }

        // A search is a search for something, not a search for an island. The things a match is
        // connected to come with it, or a hit on a framework would arrive with no indication of
        // what needs it. Expanded from the matches alone, before the application is added back:
        // expanding from the application too would pull in the whole graph and the search would
        // narrow nothing.
        if !filter.search.isEmpty {
            for id in admitted {
                for relationship in relationships(touching: id) {
                    admitted.insert(relationship.source)
                    admitted.insert(relationship.target)
                }
            }
        }

        // The application is always kept, whatever the filter says.
        if let root { admitted.insert(root.id) }

        if let focus = filter.focus, entity(focus) != nil {
            let near = neighbourhood(of: focus, depth: filter.depth)
            admitted.formIntersection(near.union([root?.id].compactMap { $0 }))
            admitted.insert(focus)
        }

        let keptEntities = entities.filter { admitted.contains($0.id) }
        let keptRelationships = relationships.filter { relationship in
            guard admitted.contains(relationship.source), admitted.contains(relationship.target) else {
                return false
            }
            guard filter.minimumConfidence.admits(relationship.confidence) else { return false }
            guard filter.relationshipGroups.isEmpty
                    || filter.relationshipGroups.contains(relationship.type.group) else { return false }
            return true
        }
        return ApplicationAnatomy(application: application, entities: keptEntities,
                                  relationships: keptRelationships, observations: observations,
                                  contributions: contributions, createdAt: createdAt)
    }

    private func admits(_ entity: AnatomyEntity, _ filter: AnatomyFilter) -> Bool {
        if entity.type == .systemDependency, !filter.includeSystemDependencies { return false }
        if entity.type == .cluster, !filter.includeResources { return false }
        if !filter.clusters.isEmpty, !filter.clusters.contains(entity.cluster) { return false }
        guard !filter.search.isEmpty else { return true }
        return entity.matches(filter.search)
    }
}

extension AnatomyEntity {
    /// Whether this entity answers a search.
    ///
    /// Title, subtitle, type, every identity field and every attribute value. Searching for a
    /// team identifier should find the components signed with it, and searching for a path
    /// should find the thing at that path, not only the thing whose name happens to match.
    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        let needle = query.lowercased()
        if title.lowercased().contains(needle) { return true }
        if subtitle?.lowercased().contains(needle) == true { return true }
        if type.rawValue.lowercased().contains(needle) { return true }
        if identity.canonicalPath?.lowercased().contains(needle) == true { return true }
        if identity.bundleIdentifier?.lowercased().contains(needle) == true { return true }
        if identity.identifier?.lowercased().contains(needle) == true { return true }
        if identity.componentID?.lowercased().contains(needle) == true { return true }
        return attributes.contains { $0.value.lowercased().contains(needle) }
    }
}
