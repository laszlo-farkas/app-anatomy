import Foundation

/// What changed between two snapshots of the same application.
///
/// This is why the graph is written down rather than only held in memory. "Version 1.5 adds an
/// analytics framework, the main executable now links it, and that framework declares tracking"
/// is three separate facts in three separate inspectors and one sentence here, because the
/// comparison is of a model rather than of a list.
///
/// Comparison is by entity identity, never by display name. A framework renamed between
/// releases is a changed attribute on one entity; a framework at a new path is a new entity.
/// That distinction is what stops a cosmetic change from reading as a structural one.
struct ApplicationAnatomyDiff: Sendable {
    /// One entity's attributes answered differently by the two snapshots.
    struct AttributeChange: Sendable, Equatable, Identifiable {
        let entity: AnatomyEntity.ID
        let title: String
        let name: String
        let before: String?
        let after: String?

        var id: String { "\(entity)\u{1}\(name)" }

        var summary: String {
            switch (before, after) {
            case let (before?, after?): "\(name): \(before) → \(after)"
            case let (nil, after?): "\(name): \(after) (added)"
            case let (before?, nil): "\(name): \(before) (removed)"
            case (nil, nil): name
            }
        }
    }

    let before: AnatomyApplicationIdentity
    let after: AnatomyApplicationIdentity
    let addedEntities: [AnatomyEntity]
    let removedEntities: [AnatomyEntity]
    let addedRelationships: [AnatomyRelationship]
    let removedRelationships: [AnatomyRelationship]
    /// Relationships present in both, whose confidence moved. A `likely` that became
    /// `confirmed` is a real change and would otherwise be invisible.
    let confidenceChanges: [(relationship: AnatomyRelationship, before: RelationshipConfidence,
                             after: RelationshipConfidence)]
    let attributeChanges: [AttributeChange]

    var isEmpty: Bool {
        addedEntities.isEmpty && removedEntities.isEmpty && addedRelationships.isEmpty
            && removedRelationships.isEmpty && confidenceChanges.isEmpty && attributeChanges.isEmpty
    }

    /// The comparison in one line, for a list of releases.
    var summary: String {
        guard !isEmpty else { return "No structural change." }
        var parts: [String] = []
        if !addedEntities.isEmpty { parts.append("+\(addedEntities.count) entities") }
        if !removedEntities.isEmpty { parts.append("−\(removedEntities.count) entities") }
        if !addedRelationships.isEmpty { parts.append("+\(addedRelationships.count) relationships") }
        if !removedRelationships.isEmpty { parts.append("−\(removedRelationships.count) relationships") }
        if !attributeChanges.isEmpty { parts.append("\(attributeChanges.count) changed attributes") }
        return parts.joined(separator: ", ")
    }

    static func compare(_ before: ApplicationAnatomy, _ after: ApplicationAnatomy) -> ApplicationAnatomyDiff {
        let beforeEntities = Dictionary(before.entities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let afterEntities = Dictionary(after.entities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let beforeRelationships = Dictionary(before.relationships.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let afterRelationships = Dictionary(after.relationships.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var attributeChanges: [AttributeChange] = []
        for entity in after.entities {
            guard let old = beforeEntities[entity.id] else { continue }
            // Compared per analyzer as well as per name: two inspectors disagreeing is a fact
            // the entity already records, and folding them together here would turn a
            // disagreement into a spurious change.
            let oldValues = Dictionary(old.attributes.map { ("\($0.name)\u{1}\($0.source.rawValue)", $0.value) },
                                       uniquingKeysWith: { first, _ in first })
            let newValues = Dictionary(entity.attributes.map { ("\($0.name)\u{1}\($0.source.rawValue)", $0.value) },
                                       uniquingKeysWith: { first, _ in first })
            for key in Set(oldValues.keys).union(newValues.keys).sorted() {
                guard oldValues[key] != newValues[key] else { continue }
                let name = key.split(separator: "\u{1}").first.map(String.init) ?? key
                attributeChanges.append(AttributeChange(entity: entity.id, title: entity.title,
                                                        name: name, before: oldValues[key],
                                                        after: newValues[key]))
            }
        }

        var confidenceChanges: [(AnatomyRelationship, RelationshipConfidence, RelationshipConfidence)] = []
        for relationship in after.relationships {
            guard let old = beforeRelationships[relationship.id],
                  old.confidence != relationship.confidence else { continue }
            confidenceChanges.append((relationship, old.confidence, relationship.confidence))
        }

        return ApplicationAnatomyDiff(
            before: before.application,
            after: after.application,
            addedEntities: after.entities.filter { beforeEntities[$0.id] == nil },
            removedEntities: before.entities.filter { afterEntities[$0.id] == nil },
            addedRelationships: after.relationships.filter { beforeRelationships[$0.id] == nil },
            removedRelationships: before.relationships.filter { afterRelationships[$0.id] == nil },
            confidenceChanges: confidenceChanges,
            attributeChanges: attributeChanges)
    }

    // MARK: Reporting

    func markdown(_ anatomy: ApplicationAnatomy) -> String {
        var lines = ["# Anatomy Diff — \(after.name)", "",
                     "\(before.displayVersion) → \(after.displayVersion)", "", summary, ""]

        func section(_ title: String, _ entities: [AnatomyEntity]) {
            guard !entities.isEmpty else { return }
            lines.append("## \(title)")
            lines.append("")
            for entity in entities.sorted(by: { $0.title < $1.title }) {
                lines.append("- **\(entity.title)** (\(entity.type.rawValue))")
            }
            lines.append("")
        }
        section("Added", addedEntities)
        section("Removed", removedEntities)

        func edges(_ title: String, _ relationships: [AnatomyRelationship]) {
            guard !relationships.isEmpty else { return }
            lines.append("## \(title)")
            lines.append("")
            for relationship in relationships {
                let source = anatomy.entity(relationship.source)?.title ?? relationship.source
                let target = anatomy.entity(relationship.target)?.title ?? relationship.target
                lines.append("- \(source) — \(relationship.type.rawValue.lowercased()) → \(target) (\(relationship.confidence.rawValue)): \(relationship.reason)")
            }
            lines.append("")
        }
        edges("Added relationships", addedRelationships)
        edges("Removed relationships", removedRelationships)

        if !confidenceChanges.isEmpty {
            lines.append("## Confidence changed")
            lines.append("")
            for change in confidenceChanges {
                let source = anatomy.entity(change.relationship.source)?.title ?? change.relationship.source
                let target = anatomy.entity(change.relationship.target)?.title ?? change.relationship.target
                lines.append("- \(source) → \(target): \(change.before.rawValue) → \(change.after.rawValue)")
            }
            lines.append("")
        }

        if !attributeChanges.isEmpty {
            lines.append("## Changed attributes")
            lines.append("")
            for change in attributeChanges {
                lines.append("- **\(change.title)** — \(change.summary)")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
