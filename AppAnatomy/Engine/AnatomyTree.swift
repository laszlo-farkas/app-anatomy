import Foundation

/// The graph arranged as an outline.
///
/// A tree is not what the anatomy *is* — the same framework is reached from the bundle that
/// ships it and from every binary that links it, and a dependency graph can contain cycles that
/// no tree can hold. It is, however, what a person can read with a keyboard and what VoiceOver
/// can speak, and the rule is that the graph must never be the only way to reach the
/// information. So this is a view of the model, built on demand, allowed to stop repeating
/// itself, and thrown away when the filter changes.
///
/// The shape follows the question a reader has. What is this app? Then: what is it made of,
/// who vouches for it, what may it do, what does it declare, what does it keep, what is it
/// doing now. Clusters first, then kinds of thing, then the things themselves, then what hangs
/// off each of them.
struct AnatomyTree: Sendable {
    struct Node: Identifiable, Sendable, Equatable {
        enum Role: Sendable, Equatable {
            case application
            case cluster
            /// A kind of thing, with a count: "Frameworks (18)".
            case group
            case entity
            /// Somewhere the outline stopped because it had been here already.
            case repeated
        }

        let id: String
        let role: Role
        let title: String
        let subtitle: String?
        let symbol: String
        let entityID: AnatomyEntity.ID?
        let cluster: AnatomyCluster?
        /// How many entities this row stands for: one for a real entity, the count for a group.
        let count: Int
        let bytes: Int64?
        /// `nil` rather than an empty array for a leaf, which is what `OutlineGroup` needs to
        /// draw a row without a disclosure triangle.
        let children: [Node]?
    }

    /// How deep the outline may go before it stops.
    ///
    /// Not a safety rail against cycles — those are handled by the ancestor check — but against
    /// an application whose components nest further than anyone will read.
    static let maximumDepth = 12

    /// Builds the outline for a graph that has already been filtered.
    static func build(_ anatomy: ApplicationAnatomy) -> [Node] {
        guard let root = anatomy.root else {
            // No application entity: show whatever there is, grouped, rather than nothing.
            return clusters(of: anatomy, parent: nil, claimed: [])
        }
        // Entities reachable from the application through structure are shown under it. The
        // rest are grouped by cluster, which is where signing identities, teams, entitlements
        // and related files live — none of those is "inside" the bundle.
        var claimed: Set<AnatomyEntity.ID> = [root.id]
        let structural = children(of: root.id, in: anatomy, ancestors: [root.id],
                                  depth: 1, claimed: &claimed)
        let rest = clusters(of: anatomy, parent: root.id, claimed: claimed)
        return [Node(id: "entity\u{1}\(root.id)", role: .application, title: root.title,
                     subtitle: root.subtitle, symbol: root.type.symbol, entityID: root.id,
                     cluster: .application, count: 1, bytes: root.bytes,
                     children: structural + rest)]
    }

    // MARK: Structure

    /// What hangs off an entity, following only the relationships that carry structure.
    ///
    /// Structure only, because following every edge would make the outline an unbounded walk of
    /// the whole graph: a framework's children would include everything that links to it, and
    /// each of those would include the framework again. What links to what belongs in the
    /// inspector, where it is one selection away and cannot recurse.
    private static func children(of id: AnatomyEntity.ID, in anatomy: ApplicationAnatomy,
                                 ancestors: Set<AnatomyEntity.ID>, depth: Int,
                                 claimed: inout Set<AnatomyEntity.ID>) -> [Node] {
        guard depth < maximumDepth else { return [] }
        var result: [Node] = []
        let structural = anatomy.outgoing(from: id)
            .filter { $0.type.isHierarchical }
            .sorted { ordering($0.type) < ordering($1.type) }
        var seen = Set<AnatomyEntity.ID>()
        for relationship in structural {
            guard let entity = anatomy.entity(relationship.target) else { continue }
            guard seen.insert(entity.id).inserted else { continue }
            // A cycle: the outline has been here on the way down. Reported rather than
            // followed, so the reader can see that it closes rather than wondering why it
            // stopped.
            if ancestors.contains(entity.id) {
                result.append(Node(id: "repeat\u{1}\(id)\u{1}\(entity.id)", role: .repeated,
                                   title: entity.title, subtitle: "Already shown further up",
                                   symbol: "arrow.triangle.2.circlepath", entityID: entity.id,
                                   cluster: entity.cluster, count: 1, bytes: nil, children: nil))
                continue
            }
            claimed.insert(entity.id)
            let grandchildren = children(of: entity.id, in: anatomy,
                                         ancestors: ancestors.union([entity.id]),
                                         depth: depth + 1, claimed: &claimed)
            result.append(Node(id: "entity\u{1}\(entity.id)", role: .entity, title: entity.title,
                               subtitle: entity.subtitle ?? entity.type.rawValue,
                               symbol: entity.type.symbol, entityID: entity.id,
                               cluster: entity.cluster, count: entity.memberCount,
                               bytes: entity.bytes,
                               children: grandchildren.isEmpty ? nil : grandchildren))
        }
        return result
    }

    /// Structural relationships in the order they read: what it is, then what it holds.
    private static func ordering(_ type: AnatomyRelationshipType) -> Int {
        switch type {
        case .executes: 0
        case .contains: 1
        case .embeds: 2
        default: 3
        }
    }

    // MARK: Clusters

    /// Everything not reached through structure, grouped by cluster and then by kind.
    private static func clusters(of anatomy: ApplicationAnatomy, parent: AnatomyEntity.ID?,
                                 claimed: Set<AnatomyEntity.ID>) -> [Node] {
        AnatomyCluster.presentationOrder.compactMap { cluster -> Node? in
            guard cluster != .application else { return nil }
            let members = anatomy.entities(in: cluster).filter { !claimed.contains($0.id) }
            guard !members.isEmpty else { return nil }
            let groups = group(members, in: anatomy)
            return Node(id: "cluster\u{1}\(cluster.rawValue)", role: .cluster,
                        title: cluster.rawValue,
                        subtitle: "\(members.count) \(members.count == 1 ? "item" : "items")",
                        symbol: cluster.symbol, entityID: nil, cluster: cluster,
                        count: members.count, bytes: nil, children: groups)
        }
    }

    /// Entities of one cluster, grouped by kind when there is more than one kind to tell apart.
    ///
    /// A single kind is listed directly. Wrapping one framework in a "Frameworks (1)" row is a
    /// disclosure triangle that costs a click and adds nothing.
    private static func group(_ members: [AnatomyEntity], in anatomy: ApplicationAnatomy) -> [Node] {
        var byType: [AnatomyEntityType: [AnatomyEntity]] = [:]
        for member in members { byType[member.type, default: []].append(member) }
        guard byType.count > 1 else {
            return members.sorted(by: ordered).map { leaf($0, in: anatomy) }
        }
        return byType.keys.sorted { $0.rawValue < $1.rawValue }.map { type in
            let group = (byType[type] ?? []).sorted(by: ordered)
            guard group.count > 1 else { return leaf(group[0], in: anatomy) }
            return Node(id: "group\u{1}\(type.rawValue)", role: .group,
                        title: type.plural, subtitle: "\(group.count)", symbol: type.symbol,
                        entityID: nil, cluster: type.cluster, count: group.count,
                        bytes: group.compactMap(\.bytes).reduce(into: Int64?.none) { total, bytes in
                            total = (total ?? 0) + bytes
                        },
                        children: group.map { leaf($0, in: anatomy) })
        }
    }

    /// One entity as a row, with its members where it stands for several.
    ///
    /// An application group's members are its whole point, so they hang off it. A signing
    /// identity's are too: "everything this identity signed" is the question a reader selects
    /// it to ask.
    private static func leaf(_ entity: AnatomyEntity, in anatomy: ApplicationAnatomy) -> Node {
        let members = anatomy.incoming(to: entity.id)
            .filter { $0.type == .memberOf || $0.type == .signedBy || $0.type == .belongsToTeam
                        || $0.type == .hasEntitlement || $0.type == .declares }
            .compactMap { anatomy.entity($0.source) }
        var seen = Set<AnatomyEntity.ID>()
        let unique = members.filter { seen.insert($0.id).inserted }.sorted(by: ordered)
        let children = unique.map { member in
            Node(id: "member\u{1}\(entity.id)\u{1}\(member.id)", role: .entity, title: member.title,
                 subtitle: member.subtitle ?? member.type.rawValue, symbol: member.type.symbol,
                 entityID: member.id, cluster: member.cluster, count: 1, bytes: member.bytes,
                 children: nil)
        }
        return Node(id: "entity\u{1}\(entity.id)", role: .entity, title: entity.title,
                    subtitle: entity.subtitle ?? entity.type.rawValue, symbol: entity.type.symbol,
                    entityID: entity.id, cluster: entity.cluster, count: entity.memberCount,
                    bytes: entity.bytes, children: children.isEmpty ? nil : children)
    }

    /// Biggest first where sizes are known, then by name. Size is the most useful ordering for
    /// scanning a component list; a name is the only one available for an identifier.
    private static func ordered(_ left: AnatomyEntity, _ right: AnatomyEntity) -> Bool {
        switch (left.bytes, right.bytes) {
        case let (leftBytes?, rightBytes?) where leftBytes != rightBytes: leftBytes > rightBytes
        default: left.title.localizedStandardCompare(right.title) == .orderedAscending
        }
    }
}
