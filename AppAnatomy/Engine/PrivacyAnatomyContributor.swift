import Foundation

/// Turns the privacy inspection into anatomy facts.
///
/// The thing this contributes that no other inspector can is *who declared what*. A privacy
/// report that says an application declares tracking and a report that says an analytics SDK
/// the application embeds declares tracking read almost identically, and they mean rather
/// different things about who made the choice. Modelling the manifest as an entity that hangs
/// off the component shipping it, with the declarations hanging off the manifest, keeps that
/// distinction in the structure rather than in a footnote.
///
/// A declaration is a declaration. It is not evidence that anything was collected, and nothing
/// here says it was.
struct PrivacyAnatomyContributor: Sendable {
    let inspection: PrivacyInspection
    let applicationURL: URL

    init(_ inspection: PrivacyInspection, applicationURL: URL) {
        self.inspection = inspection
        self.applicationURL = applicationURL
    }

    private var analyzer: AnatomyAnalyzer { .privacy }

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

        // One entity per privacy area, shared by every component that declares it, so the
        // question "which part of this app asked for the microphone?" has one place to look.
        var declarationEntities: [PrivacyCategory: AnatomyEntity] = [:]
        for summary in inspection.categories where summary.hasAnything {
            let entity = entity(for: summary)
            declarationEntities[summary.category] = entity

            for declaration in summary.declarations {
                guard let owner = componentIDs[declaration.component] else { continue }
                relationships.append(AnatomyRelationship(
                    from: owner, to: entity.id, type: .declares,
                    evidence: [RelationshipEvidence(
                        .usageDescription, from: analyzer,
                        detail: "\(inspection.componentName(declaration.component)) declares \(declaration.key) in its Info.plist\(declaration.usageDescription.isEmpty ? "" : ": “\(declaration.usageDescription)”").",
                        value: declaration.key, strength: .decisive)]))
            }
            for capability in summary.capabilities {
                guard let owner = componentIDs[capability.component] else { continue }
                relationships.append(AnatomyRelationship(
                    from: owner, to: entity.id, type: .declares,
                    evidence: [RelationshipEvidence(
                        .entitlementKey, from: analyzer,
                        detail: "\(inspection.componentName(capability.component)) is signed with \(capability.key), which is what grants \(capability.displayName).",
                        value: capability.key, strength: .decisive)]))
            }
            if summary.permission.state == .granted {
                // What macOS itself recorded, which is a stronger claim than a declaration and
                // is kept as a separate reason rather than folded into one.
                if let main = componentIDs["."] {
                    relationships.append(AnatomyRelationship(
                        from: main, to: entity.id, type: .declares,
                        evidence: [RelationshipEvidence(
                            .grantedPermission, from: analyzer,
                            detail: "macOS records that access to \(summary.category.rawValue) has been granted to this application.",
                            value: summary.permission.state.rawValue, strength: .strong)]))
                }
            }
        }
        entities += declarationEntities.values.sorted { $0.title < $1.title }

        // Manifests, and what each of them declares. The owner is the component that ships the
        // file, which is the whole point: a tracking declaration made by an embedded SDK is
        // attributed to the SDK.
        for manifest in inspection.manifests {
            let entity = entity(for: manifest)
            entities.append(entity)
            let owner = componentIDs[manifest.component]
                ?? inspection.components.first { $0.name == manifest.component }.flatMap { componentIDs[$0.path] }
                ?? componentIDs["."]
            if let owner {
                relationships.append(AnatomyRelationship(
                    from: owner, to: entity.id, type: .contains,
                    evidence: [RelationshipEvidence(
                        .manifestLocation, from: analyzer,
                        detail: "\(PrivacyManifestParser.fileName) is inside \(manifest.component), at \(manifest.path).",
                        value: manifest.path, strength: .decisive)]))
            }
            let (declared, declarations) = manifestDeclarations(manifest)
            entities += declared
            relationships += declarations
        }

        observations += inspection.observations.map { observation in
            AnatomyObservation(tone(observation.tone), title: observation.title,
                               evidence: observation.evidence, source: analyzer)
        }

        return AnatomyFacts(analyzer: analyzer, entities: entities, relationships: relationships,
                            observations: observations, state: .complete, issues: inspection.issues)
    }

    // MARK: Entities

    private func entity(for component: PrivacyComponent) -> AnatomyEntity {
        let url = component.path == "." ? applicationURL : applicationURL.appendingPathComponent(component.path)
        var entity = AnatomyEntity.make(
            type: Self.type(of: component.kind), title: component.name,
            identity: AnatomyIdentity(canonicalPath: url.canonicalPath,
                                      bundleIdentifier: component.bundleIdentifier,
                                      componentID: component.path),
            source: analyzer, url: url)
        entity.add("Bundle Identifier", component.bundleIdentifier, from: analyzer)
        return entity
    }

    private func entity(for summary: PrivacyCategorySummary) -> AnatomyEntity {
        var entity = AnatomyEntity.make(
            type: .privacyDeclaration, title: summary.category.rawValue,
            subtitle: summary.declarationState.rawValue,
            identity: AnatomyIdentity(identifier: "privacy:\(summary.category.rawValue)"),
            source: analyzer)
        entity.add("Declarations", "\(summary.declarations.count)", from: analyzer)
        entity.add("Capabilities", "\(summary.capabilities.count)", from: analyzer)
        entity.add("Permission", summary.permission.state.rawValue, from: analyzer)
        entity.add("Usage Description", summary.primaryUsageDescription, from: analyzer)
        return entity
    }

    private func entity(for manifest: PrivacyManifest) -> AnatomyEntity {
        let url = applicationURL.appendingPathComponent(manifest.path)
        var entity = AnatomyEntity.make(
            type: .privacyManifest, title: PrivacyManifestParser.fileName,
            subtitle: manifest.component,
            identity: AnatomyIdentity(canonicalPath: url.canonicalPath, componentID: manifest.path),
            source: analyzer,
            analysisState: manifest.issue == nil ? .complete : .partial,
            url: url)
        entity.add("Shipped By", manifest.component, from: analyzer)
        if let tracking = manifest.tracking {
            entity.add("Tracking", tracking ? "Declared" : "Not declared", from: analyzer)
        }
        entity.add("Collected Data Types", manifest.collectedDataTypes.isEmpty ? nil
                    : "\(manifest.collectedDataTypes.count)", from: analyzer)
        entity.add("Required-Reason APIs", manifest.requiredReasonAPIs.isEmpty ? nil
                    : "\(manifest.requiredReasonAPIs.count)", from: analyzer)
        return entity
    }

    /// What one manifest declares, as entities hanging off the manifest itself.
    ///
    /// Tracking, the data types collected and the required-reason APIs called are each a
    /// declaration made by whoever wrote that file. Hanging them off the manifest rather than
    /// off the application is the structural way of saying so.
    private func manifestDeclarations(_ manifest: PrivacyManifest)
        -> ([AnatomyEntity], [AnatomyRelationship]) {
        let url = applicationURL.appendingPathComponent(manifest.path)
        let manifestID = AnatomyEntity.identifier(
            type: .privacyManifest, identity: AnatomyIdentity(canonicalPath: url.canonicalPath),
            fallback: manifest.path)
        var entities: [AnatomyEntity] = []
        var relationships: [AnatomyRelationship] = []

        func declare(_ title: String, subtitle: String?, identifier: String,
                     detail: String, value: String?) {
            let entity = AnatomyEntity.make(
                type: .privacyDeclaration, title: title, subtitle: subtitle,
                identity: AnatomyIdentity(identifier: identifier), source: analyzer)
            entities.append(entity)
            relationships.append(AnatomyRelationship(
                from: manifestID, to: entity.id, type: .declares,
                evidence: [RelationshipEvidence(
                    .manifestDeclaration, from: analyzer, detail: detail, value: value,
                    strength: .decisive)]))
        }

        if manifest.tracking == true {
            declare("Tracking", subtitle: manifest.component, identifier: "privacy-manifest:tracking",
                    detail: "\(manifest.component) declares NSPrivacyTracking as true in its \(PrivacyManifestParser.fileName).",
                    value: "NSPrivacyTracking")
        }
        for domain in manifest.trackingDomains {
            declare(domain, subtitle: "Tracking domain",
                    identifier: "privacy-manifest:domain:\(domain)",
                    detail: "\(manifest.component) lists \(domain) under NSPrivacyTrackingDomains.",
                    value: domain)
        }
        for type in manifest.collectedDataTypes {
            declare(type.displayName, subtitle: type.usedForTracking ? "Collected · used for tracking" : "Collected",
                    identifier: "privacy-manifest:data:\(type.identifier)",
                    detail: "\(manifest.component) declares that it collects \(type.displayName)\(type.purposes.isEmpty ? "" : " for \(type.purposes.joined(separator: ", "))").",
                    value: type.identifier)
        }
        for api in manifest.requiredReasonAPIs {
            declare(api.displayName, subtitle: "Required-reason API",
                    identifier: "privacy-manifest:api:\(api.identifier)",
                    detail: "\(manifest.component) declares use of \(api.displayName) with \(api.reasons.isEmpty ? "no reason code" : "reason \(api.reasons.map(\.code).joined(separator: ", "))").",
                    value: api.identifier)
        }
        return (entities, relationships)
    }

    private static func type(of kind: PrivacyComponent.Kind) -> AnatomyEntityType {
        switch kind {
        case .mainApplication: .application
        case .framework: .framework
        case .appExtension: .appExtension
        case .xpcService: .xpcService
        case .helperApplication: .helperApplication
        case .loginItem: .loginItem
        case .plugin: .plugin
        case .other: .unknown
        }
    }

    private func tone(_ tone: PrivacyObservation.Tone) -> AnatomyObservation.Tone {
        switch tone {
        case .confirmed: .confirmed
        case .information: .information
        case .notable: .notable
        }
    }
}
