import Foundation

/// Turns the bundle inspection into anatomy facts.
///
/// This is the contributor that lays the ground: it establishes the application at the root of
/// the graph and everything physically inside it. Every relationship it states rests on the
/// strongest evidence there is — the component is in the bundle, or the bundle's own Info.plist
/// names it — so the structure a reader sees first is the part they can rely on completely.
///
/// It also emits, for every bundle component that declares an executable, the executable as an
/// entity of its own. A helper app and the binary inside it are not the same thing: one is what
/// ships, the other is what runs, and keeping them apart is what later lets a process be
/// attributed to the component it came from.
struct BundleAnatomyContributor: Sendable {
    let anatomy: BundleAnatomy
    private let inspectionRoot: URL?

    init(_ anatomy: BundleAnatomy, inspectionRoot: URL? = nil) {
        self.anatomy = anatomy
        self.inspectionRoot = inspectionRoot
    }

    private var analyzer: AnatomyAnalyzer { .bundle }

    func facts() -> AnatomyFacts {
        var entities: [AnatomyEntity] = []
        var relationships: [AnatomyRelationship] = []
        var observations: [AnatomyObservation] = []

        let root = applicationEntity()
        entities.append(root)

        // Component id to entity id, so a child can be hung off its parent rather than off the
        // application when the bundle inspection established a nesting.
        var entityIDs: [String: AnatomyEntity.ID] = [:]
        var componentEntities: [String: AnatomyEntity] = [:]

        for component in anatomy.components {
            let entity = entity(for: component)
            entities.append(entity)
            entityIDs[component.id] = entity.id
            componentEntities[component.id] = entity
        }

        for component in anatomy.components {
            guard let entity = componentEntities[component.id] else { continue }
            let parent = component.parentID.flatMap { entityIDs[$0] } ?? root.id
            let parentName = component.parentID.flatMap { componentEntities[$0]?.title } ?? anatomy.identity.name
            relationships.append(containment(from: parent, to: entity.id, component: component,
                                             parentName: parentName))

            // The executable a bundle component declares, as its own entity. Only for bundles:
            // a plain executable component *is* the binary and needs no second node.
            if let executable = executableEntity(for: component) {
                entities.append(executable)
                relationships.append(AnatomyRelationship(
                    from: entity.id, to: executable.id, type: .executes,
                    evidence: [RelationshipEvidence(
                        .bundleExecutable, from: analyzer,
                        detail: "\(component.name) declares \(executable.title) as its executable, and the file is present where a bundle of this shape keeps it.",
                        value: component.executableName, strength: .decisive)]))
            }
        }

        // The main executable: named by the application's own Info.plist, which is the
        // strongest statement there is about which binary runs when the app is launched.
        if let main = anatomy.mainExecutable, let mainID = entityIDs[main.id] {
            relationships.append(AnatomyRelationship(
                from: root.id, to: mainID, type: .executes,
                evidence: [RelationshipEvidence(
                    .declaredExecutable, from: analyzer,
                    detail: "\(anatomy.identity.name) names \(main.name) as CFBundleExecutable in its Info.plist.",
                    value: main.name, strength: .decisive)]))
        }

        relationships += declaredRelationships(root: root, entityIDs: entityIDs,
                                               components: componentEntities)

        // Resources as one entity rather than several thousand. A bundle's PNGs are real and
        // drawing each of them would bury everything that answers a question.
        if let resources = resourceEntity() {
            entities.append(resources)
            relationships.append(AnatomyRelationship(
                from: root.id, to: resources.id, type: .contains,
                evidence: [RelationshipEvidence(
                    .physicalContainment, from: analyzer,
                    detail: "\(anatomy.resources.fileCount) resource files were counted inside the bundle.",
                    value: nil, strength: .decisive)]))
        }

        let launchd = anatomy.launchd
        for job in launchd.jobs {
            let url = anatomy.url.appendingPathComponent(job.relativePath)
            var entity = AnatomyEntity.make(type: job.type, title: job.declaration.label,
                subtitle: job.type.rawValue, identity: AnatomyIdentity(
                    canonicalPath: (root.identity.canonicalPath ?? anatomy.url.path) + "/" + job.relativePath,
                    componentID: job.relativePath), source: analyzer, url: url)
            job.declaration.addAttributes(to: &entity, source: analyzer, location: "Shipped inside bundle")
            entities.append(entity)
            relationships.append(AnatomyRelationship(from: root.id, to: entity.id, type: .contains,
                evidence: [RelationshipEvidence(.physicalContainment, from: analyzer,
                    detail: "The launchd property list is shipped inside the inspected bundle; registration is not checked.",
                    value: job.relativePath, strength: .decisive)]))
            // Link only to a binary already established by this same bundle
            // inspection. Never create an executable node from a plist string.
            if case .bundleRelative(let path) = job.declaration.target,
               let binary = componentEntities[path], binary.type == .executable {
                relationships.append(AnatomyRelationship(from: entity.id, to: binary.id, type: .executes,
                    evidence: [RelationshipEvidence(.plistReference, from: analyzer,
                        detail: "BundleProgram names this already inspected executable; runtime is not observed.",
                        value: path, strength: .decisive)]))
            }
        }

        entities += manifestEntities()
        relationships += manifestRelationships(root: root, entityIDs: entityIDs)

        observations += anatomy.observations.map { observation in
            AnatomyObservation(tone(observation.weight), title: observation.title,
                               evidence: ([observation.detail] + observation.evidence)
                                   .joined(separator: " "),
                               source: analyzer)
        }

        return AnatomyFacts(analyzer: analyzer, entities: entities, relationships: relationships,
                            observations: observations,
                            state: anatomy.health == .complete && !launchd.partial ? .complete : .partial,
                            issues: anatomy.issues + (launchd.partial ? ["Some bundled launchd declarations could not be read safely or exceeded the scan limit."] : []))
    }

    // MARK: The application

    private func applicationEntity() -> AnatomyEntity {
        var entity = AnatomyEntity.make(
            type: .application,
            title: anatomy.identity.preferredName,
            subtitle: anatomy.identity.bundleIdentifier,
            identity: AnatomyIdentity(canonicalPath: anatomy.url.canonicalPath,
                                      bundleIdentifier: anatomy.identity.bundleIdentifier,
                                      componentID: "."),
            source: analyzer, url: anatomy.url, bytes: anatomy.totalBytes)
        entity.add("Bundle Identifier", anatomy.identity.bundleIdentifier, from: analyzer)
        entity.add("Version", anatomy.identity.version, from: analyzer)
        entity.add("Build", anatomy.identity.build, from: analyzer)
        entity.add("Kind", anatomy.kind.rawValue, from: analyzer)
        entity.add("Package Type", anatomy.identity.packageType, from: analyzer)
        entity.add("Files", "\(anatomy.fileCount)", from: analyzer)
        if let signingIdentifier = anatomy.identity.signingIdentifier {
            entity.add("Signed Identifier", signingIdentifier, from: analyzer)
        }
        return entity
    }

    // MARK: Components

    private func entity(for component: BundleComponent) -> AnatomyEntity {
        var entity = AnatomyEntity.make(
            type: Self.type(of: component),
            title: component.name,
            subtitle: component.bundleIdentifier ?? component.role.rawValue,
            identity: AnatomyIdentity(canonicalPath: component.url.canonicalPath,
                                      bundleIdentifier: component.bundleIdentifier,
                                      componentID: component.id),
            source: analyzer, url: component.url, bytes: component.bytes)
        entity.add("Role", component.role.rawValue, from: analyzer)
        entity.add("Bundle Identifier", component.bundleIdentifier, from: analyzer)
        entity.add("Version", component.version, from: analyzer)
        entity.add("Location", component.location, from: analyzer)
        if !component.architectures.isEmpty {
            entity.add("Architectures", component.architectures.joined(separator: ", "), from: analyzer)
        }
        entity.add("Extension Point", component.extensionPointName ?? component.extensionPoint, from: analyzer)
        entity.add("Minimum macOS", component.builtMinimumSystem ?? component.declaredMinimumSystem, from: analyzer)
        if let signing = component.signing {
            entity.add("Team Identifier", signing.teamID, from: analyzer)
            entity.add("Signature", signing.summary, from: analyzer)
        }
        return entity
    }

    /// The binary a bundle component declares, as an entity in its own right.
    ///
    /// Returned only when the file is actually there. A declared executable that is missing is
    /// a fact the bundle inspector already reports as an observation, and inventing a node for
    /// something that does not exist would put a lie in the graph.
    private func executableEntity(for component: BundleComponent) -> AnatomyEntity? {
        guard component.type.isBundle, let name = component.executableName else { return nil }
        let candidates: [URL]
        if component.type == .framework {
            candidates = [component.url.appendingPathComponent(name),
                          component.url.appendingPathComponent("Versions/Current/\(name)")]
        } else {
            candidates = [component.url.appendingPathComponent("Contents/MacOS/\(name)")]
        }
        guard let url = candidates.first(where: {
            if let inspectionRoot {
                guard MachODependencyResolver.contained($0, in: inspectionRoot),
                      MachODependencyResolver.contained($0, in: component.url) else { return false }
                return (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            }
            return FileManager.default.fileExists(atPath: $0.path)
        }) else {
            return nil
        }
        var entity = AnatomyEntity.make(
            type: .executable, title: name, subtitle: "Executable of \(component.name)",
            identity: AnatomyIdentity(canonicalPath: url.canonicalPath),
            source: analyzer, url: url)
        entity.add("Declared By", component.name, from: analyzer)
        return entity
    }

    private static func type(of component: BundleComponent) -> AnatomyEntityType {
        switch component.role {
        case .privilegedHelper: return .privilegedHelper
        case .loginItem: return .loginItem
        default: break
        }
        switch component.type {
        case .mainExecutable, .executable: return .executable
        case .framework: return .framework
        case .dynamicLibrary: return .dynamicLibrary
        case .staticLibrary: return .staticLibrary
        case .xpcService: return .xpcService
        case .appExtension: return .appExtension
        case .plugin: return .plugin
        case .helperApplication: return .helperApplication
        case .loginItem: return .loginItem
        case .privacyManifest: return .privacyManifest
        case .bundle: return .resourceBundle
        case .unknown: return .unknown
        }
    }

    // MARK: Containment

    /// The relationship that says a component is part of the application.
    ///
    /// `embeds` rather than `contains` for third-party code, because the two are read
    /// differently: a framework a vendor ships inside their app is a supply-chain fact, and a
    /// folder of their own resources is not. The distinction is drawn from the signature's team
    /// where one has been read, and never guessed from the name.
    private func containment(from parent: AnatomyEntity.ID, to child: AnatomyEntity.ID,
                             component: BundleComponent, parentName: String) -> AnatomyRelationship {
        var evidence = [RelationshipEvidence(
            .physicalContainment, from: analyzer,
            detail: "\(component.name) is physically inside \(parentName), at \(component.location).",
            value: component.id, strength: .decisive)]

        let applicationTeam = anatomy.identity.teamIdentifier
        let componentTeam = component.signing?.teamID
        var type = AnatomyRelationshipType.contains
        if let componentTeam, let applicationTeam, componentTeam != applicationTeam {
            type = .embeds
            evidence.append(RelationshipEvidence(
                .differentTeam, from: analyzer,
                detail: "\(component.name) is signed by team \(componentTeam); \(anatomy.identity.name) is signed by \(applicationTeam). Shipping a component signed by its own vendor is ordinary, and it does mean a second party vouches for code that runs here.",
                value: componentTeam, strength: .strong, polarity: .context))
        } else if let componentTeam, componentTeam == applicationTeam {
            evidence.append(RelationshipEvidence(
                .sameTeam, from: analyzer,
                detail: "Both are signed by team \(componentTeam).",
                value: componentTeam, strength: .moderate))
        }
        if let identifier = component.bundleIdentifier, let application = anatomy.identity.bundleIdentifier {
            if identifier.hasPrefix(application + ".") {
                evidence.append(RelationshipEvidence(
                    .identifierNamespace, from: analyzer,
                    detail: "Its identifier \(identifier) sits inside the application's namespace \(application).",
                    value: identifier, strength: .moderate))
            }
        }
        return AnatomyRelationship(from: parent, to: child, type: type, evidence: evidence)
    }

    /// The relationships the bundle inspector states in its own terms — helper of, service of,
    /// extension of, login item of, declared privileged helper.
    private func declaredRelationships(root: AnatomyEntity, entityIDs: [String: AnatomyEntity.ID],
                                       components: [String: AnatomyEntity]) -> [AnatomyRelationship] {
        anatomy.relationships.compactMap { relationship -> AnatomyRelationship? in
            guard relationship.kind != .containedIn else { return nil }
            guard let source = entityIDs[relationship.source] else { return nil }
            let target = entityIDs[relationship.target] ?? root.id
            let type: AnatomyRelationshipType
            let kind: RelationshipEvidenceKind
            let strength: EvidenceStrength
            switch relationship.kind {
            case .declaredPrivilegedHelper:
                type = .installs
                kind = .plistReference
                strength = .decisive
            case .helperOf, .serviceOf, .extensionOf, .loginItemOf:
                type = .contains
                kind = .physicalContainment
                strength = .decisive
            case .containedIn:
                return nil
            }
            let detail = relationship.evidence.isEmpty
                ? "\(relationship.kind.rawValue) \(components[relationship.target]?.title ?? anatomy.identity.name)."
                : relationship.evidence.joined(separator: " ")
            // Stated from the owner's end: `source` here is the component and `target` the
            // thing it belongs to, and the graph reads outwards from the application.
            return AnatomyRelationship(
                from: target, to: source, type: type,
                evidence: [RelationshipEvidence(kind, from: analyzer, detail: detail,
                                                value: relationship.kind.rawValue, strength: strength)])
        }
    }

    // MARK: Resources and manifests

    private func resourceEntity() -> AnatomyEntity? {
        guard anatomy.resources.fileCount > 0 else { return nil }
        var entity = AnatomyEntity.make(
            type: .cluster, title: "Resources",
            subtitle: "\(anatomy.resources.fileCount) files",
            identity: AnatomyIdentity(identifier: "resources:\(anatomy.url.canonicalPath)"),
            source: analyzer, bytes: anatomy.resources.totalBytes,
            memberCount: anatomy.resources.fileCount)
        for category in anatomy.resources.categories where category.fileCount > 0 {
            entity.add(category.category.rawValue, "\(category.fileCount) files", from: analyzer)
        }
        if anatomy.resources.languageCount > 0 {
            entity.add("Localizations", "\(anatomy.resources.languageCount) languages", from: analyzer)
        }
        return entity
    }

    private func manifestEntities() -> [AnatomyEntity] {
        anatomy.resources.privacyManifests.map { manifest in
            AnatomyEntity.make(
                type: .privacyManifest, title: PrivacyManifestParser.fileName,
                subtitle: manifest.owner,
                identity: AnatomyIdentity(canonicalPath: anatomy.url.appendingPathComponent(manifest.path).canonicalPath,
                                          componentID: manifest.path),
                source: analyzer,
                url: anatomy.url.appendingPathComponent(manifest.path))
        }
    }

    /// Hangs each manifest off the component that ships it, which is the point of recording
    /// them at all: a tracking declaration made by an embedded SDK is not the application's own.
    private func manifestRelationships(root: AnatomyEntity,
                                       entityIDs: [String: AnatomyEntity.ID]) -> [AnatomyRelationship] {
        anatomy.resources.privacyManifests.compactMap { manifest in
            let url = anatomy.url.appendingPathComponent(manifest.path)
            let manifestID = AnatomyEntity.identifier(
                type: .privacyManifest,
                identity: AnatomyIdentity(canonicalPath: url.canonicalPath),
                fallback: manifest.path)
            let owner = anatomy.components.first { $0.name == manifest.owner }
                .flatMap { entityIDs[$0.id] } ?? root.id
            return AnatomyRelationship(
                from: owner, to: manifestID, type: .contains,
                evidence: [RelationshipEvidence(
                    .manifestLocation, from: analyzer,
                    detail: "\(PrivacyManifestParser.fileName) is inside \(manifest.owner), at \(manifest.path).",
                    value: manifest.path, strength: .decisive)])
        }
    }

    private func tone(_ weight: BundleObservation.Weight) -> AnatomyObservation.Tone {
        switch weight {
        case .notable: .notable
        case .informational: .information
        }
    }
}
