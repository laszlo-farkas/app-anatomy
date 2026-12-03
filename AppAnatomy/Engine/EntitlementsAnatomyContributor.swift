import Foundation

/// Turns the entitlements inspection into anatomy facts.
///
/// Entitlements are where an application stops being a collection of files and starts being a
/// set of things allowed to happen, and where components stop being independent. Two components
/// that name the same application group are not merely alike: macOS gives them the same
/// directory. Modelling the group as an entity with members, rather than as a string repeated
/// on each component, is what turns "both declare group.com.example.shared" into a relationship
/// the reader can select and follow.
///
/// Capabilities are not faults. A sandboxed app with a network client entitlement is an app that
/// can reach the internet, which is what almost every app is for. The contributor states what
/// was signed and leaves the reading to the reader.
struct EntitlementsAnatomyContributor: Sendable {
    let inspection: EntitlementsInspection
    /// The bundle root, so a component's bundle-relative path can be turned into a real path.
    let applicationURL: URL

    init(_ inspection: EntitlementsInspection, applicationURL: URL) {
        self.inspection = inspection
        self.applicationURL = applicationURL
    }

    private var analyzer: AnatomyAnalyzer { .entitlements }

    func facts() -> AnatomyFacts {
        var entities: [AnatomyEntity] = []
        var relationships: [AnatomyRelationship] = []
        var observations: [AnatomyObservation] = []

        var componentIDs: [String: AnatomyEntity.ID] = [:]
        for component in inspection.components {
            let entity = entity(for: component)
            entities.append(entity)
            componentIDs[component.path] = entity.id
        }

        // One entity per distinct capability, shared by every component that carries it. That
        // is what makes "which parts of this app may record the screen?" answerable by
        // selecting the entitlement rather than by reading forty component lists.
        var entitlementEntities: [String: AnatomyEntity] = [:]
        for entitlement in inspection.allEntitlements where entitlement.state.isRequested {
            guard let owner = componentIDs[entitlement.component] else { continue }
            let entity = entitlementEntities[entitlement.key] ?? self.entity(for: entitlement)
            entitlementEntities[entitlement.key] = entity
            relationships.append(AnatomyRelationship(
                from: owner, to: entity.id, type: .hasEntitlement,
                evidence: [RelationshipEvidence(
                    .entitlementKey, from: analyzer,
                    detail: "\(inspection.componentName(entitlement.component)) is signed with \(entitlement.key)\(entitlement.values.isEmpty ? "" : " = \(entitlement.values.joined(separator: ", "))").",
                    value: entitlement.rawDisplay, strength: .decisive)]))
        }
        entities += entitlementEntities.values.sorted { $0.title < $1.title }

        // Shared identifiers: groups, keychain groups, iCloud containers. These are the
        // relationships that matter most, because macOS enforces them.
        for relationship in inspection.relationships {
            guard let type = Self.type(of: relationship.kind) else { continue }
            let group = groupEntity(relationship, type: type)
            entities.append(group)
            for member in relationship.members {
                guard let owner = componentIDs[member] else { continue }
                relationships.append(AnatomyRelationship(
                    from: owner, to: group.id, type: .memberOf,
                    evidence: [RelationshipEvidence(
                        .entitlementIdentifier, from: analyzer,
                        detail: "\(inspection.componentName(member)) names \(relationship.identifier) under \(relationship.entitlementKey) in its signed entitlements.",
                        value: relationship.identifier, strength: .decisive)]))
            }
        }

        observations += inspection.observations.map { observation in
            AnatomyObservation(tone(observation.tone), title: observation.title,
                               evidence: observation.evidence,
                               subjects: observation.component.flatMap { componentIDs[$0] }.map { [$0] } ?? [],
                               source: analyzer)
        }

        return AnatomyFacts(analyzer: analyzer, entities: entities, relationships: relationships,
                            observations: observations,
                            state: inspection.truncated ? .partial : .complete,
                            issues: inspection.issues)
    }

    // MARK: Entities

    private func url(for path: String) -> URL {
        path == "." ? applicationURL : applicationURL.appendingPathComponent(path)
    }

    private func entity(for component: EntitlementsComponent) -> AnatomyEntity {
        let url = url(for: component.path)
        var entity = AnatomyEntity.make(
            type: Self.type(of: component.kind), title: component.shortName,
            identity: AnatomyIdentity(canonicalPath: url.canonicalPath,
                                      componentID: component.path),
            source: analyzer,
            analysisState: component.issue == nil ? .complete : .partial,
            url: url)
        entity.add("Entitlements", component.summary, from: analyzer)
        entity.add("Entitlements Not Read", component.determination.absence?.explanation, from: analyzer)
        entity.add("Team Identifier", component.teamIdentifier, from: analyzer)
        entity.add("Hardened Runtime", component.hardenedRuntime.rawValue, from: analyzer)
        return entity
    }

    private func entity(for entitlement: InspectedEntitlement) -> AnatomyEntity {
        var entity = AnatomyEntity.make(
            type: .entitlement, title: entitlement.displayName,
            subtitle: entitlement.key,
            identity: AnatomyIdentity(identifier: entitlement.key), source: analyzer)
        entity.add("Key", entitlement.key, from: analyzer)
        entity.add("Category", entitlement.category.rawValue, from: analyzer)
        entity.add("Meaning", entitlement.meaning, from: analyzer)
        if entitlement.securityRelevant {
            entity.add("Worth Knowing", "Yes", from: analyzer)
        }
        if !entitlement.isKnown {
            entity.add("Catalog", "No definition; the raw value is kept as it was read.", from: analyzer)
        }
        return entity
    }

    private func groupEntity(_ relationship: EntitlementRelationship,
                             type: AnatomyEntityType) -> AnatomyEntity {
        var entity = AnatomyEntity.make(
            type: type, title: relationship.identifier,
            subtitle: "\(relationship.members.count) \(relationship.members.count == 1 ? "component" : "components")",
            identity: AnatomyIdentity(identifier: relationship.identifier),
            source: analyzer, memberCount: relationship.members.count)
        entity.add("Entitlement Key", relationship.entitlementKey, from: analyzer)
        entity.add("Meaning", relationship.kind.meaning, from: analyzer)
        return entity
    }

    // MARK: Mapping

    /// The identifier kinds that become entities of their own.
    ///
    /// A team prefix and an identifier namespace are properties of a name rather than things
    /// macOS grants access to, and the graph already records both — the team as a signing
    /// entity, the namespace as supporting evidence on containment. Turning them into shared
    /// resources as well would say the same thing twice, in a place that implies more.
    private static func type(of kind: EntitlementRelationship.Kind) -> AnatomyEntityType? {
        switch kind {
        case .applicationGroup: .applicationGroup
        case .keychainGroup: .keychainGroup
        case .iCloudContainer: .iCloudContainer
        case .teamPrefix, .identifierNamespace: nil
        }
    }

    private static func type(of kind: EntitlementsComponent.Kind) -> AnatomyEntityType {
        switch kind {
        case .mainApplication: .application
        case .mainExecutable, .tool: .executable
        case .framework: .framework
        case .helperApplication: .helperApplication
        case .xpcService: .xpcService
        case .appExtension: .appExtension
        case .plugin: .plugin
        case .loginItem: .loginItem
        case .library: .dynamicLibrary
        case .other: .unknown
        }
    }

    private func tone(_ tone: EntitlementObservation.Tone) -> AnatomyObservation.Tone {
        switch tone {
        case .confirmed: .confirmed
        case .information: .information
        case .notable: .notable
        }
    }
}
