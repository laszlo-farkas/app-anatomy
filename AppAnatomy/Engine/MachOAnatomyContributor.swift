import Foundation

/// Turns the dependency analysis into anatomy facts.
///
/// This is where the graph stops being a list of parts and starts being a model of how they
/// fit. The bundle inspector can say that Sparkle.framework is in the bundle; only the load
/// commands can say that the main executable is the thing that needs it, and that is the
/// difference between an inventory and an anatomy.
///
/// Two decisions shape what comes out. First, a dependency is stated between *binaries*, not
/// between bundles: a framework's binary is what gets loaded, and the framework around it is
/// what ships. The contributor emits the enclosing bundle as a stub and an `executes` edge to
/// the binary, so when the bundle inspector's richer description of the same framework is
/// folded in they resolve to one entity. Second, Apple's frameworks are collapsed into a single
/// entity by default. Several hundred of them are real, they are the same several hundred in
/// every application, and drawing them individually would bury everything that is particular
/// to this one.
struct MachOAnatomyContributor: Sendable {
    let analysis: MachOBundleAnalysis
    /// The bundle root, used to tell code the application ships from code it borrows.
    let applicationPath: String

    init(_ analysis: MachOBundleAnalysis, applicationPath: String) {
        self.analysis = analysis
        self.applicationPath = applicationPath
    }

    private var analyzer: AnatomyAnalyzer { .machO }

    func facts() -> AnatomyFacts {
        var entities: [AnatomyEntity] = []
        var relationships: [AnatomyRelationship] = []
        /// Analysis node id to the anatomy entity id it is drawn as. System dependencies all
        /// map onto one cluster entity, which is why this is not simply a computed function.
        var entityIDs: [String: AnatomyEntity.ID] = [:]

        var systemCount = 0
        var systemNames: [String] = []

        for node in analysis.nodes {
            switch node.kind {
            case .systemFramework, .privateFramework, .systemLibrary:
                systemCount += 1
                if !systemNames.contains(node.name) { systemNames.append(node.name) }
                entityIDs[node.id] = systemClusterID
            case .unresolved:
                let entity = unresolvedEntity(node)
                entities.append(entity)
                entityIDs[node.id] = entity.id
            case .bundleBinary, .external:
                let entity = binaryEntity(node)
                entities.append(entity)
                entityIDs[node.id] = entity.id
                // The bundle this binary belongs to, worked out from its own path. No other
                // inspector is consulted; if the bundle inspector also found it, resolution
                // will merge the two descriptions into one entity.
                if let enclosing = enclosingBundle(of: node) {
                    entities.append(enclosing.bundle)
                    relationships.append(AnatomyRelationship(
                        from: enclosing.bundle.id, to: entity.id, type: enclosing.type,
                        evidence: [enclosing.evidence]))
                }
            }
        }

        if systemCount > 0 {
            entities.append(systemEntity(count: systemCount, names: systemNames))
        }

        for edge in analysis.edges {
            guard let source = entityIDs[edge.from], let target = entityIDs[edge.to] else { continue }
            guard let from = analysis.node(edge.from), let to = analysis.node(edge.to) else { continue }
            relationships.append(dependency(edge, from: from, to: to, source: source, target: target))
        }

        return AnatomyFacts(analyzer: analyzer, entities: entities, relationships: relationships,
                            state: analysis.isTruncated ? .partial : .complete,
                            issues: analysis.issues)
    }

    // MARK: Entities

    private var systemClusterID: AnatomyEntity.ID {
        AnatomyEntity.identifier(type: .systemDependency,
                                 identity: AnatomyIdentity(identifier: "apple-system-frameworks"),
                                 fallback: "System Dependencies")
    }

    private func systemEntity(count: Int, names: [String]) -> AnatomyEntity {
        var entity = AnatomyEntity.make(
            type: .systemDependency, title: "System Dependencies",
            subtitle: "\(count) Apple \(count == 1 ? "framework or library" : "frameworks and libraries")",
            identity: AnatomyIdentity(identifier: "apple-system-frameworks"),
            source: analyzer, memberCount: count)
        entity.add("Frameworks", names.sorted().joined(separator: ", "), from: analyzer)
        return entity
    }

    /// A dependency whose install name leads nowhere this inspector can see.
    ///
    /// Titled by the install name rather than by the library it names. An application can both
    /// ship `Mantle.framework` and carry a load command for an `@rpath` spelling that does not
    /// resolve, and calling both of them "Mantle.framework" would make one look like the other.
    /// The unresolved thing is the *name*, so the name is what it is called.
    private func unresolvedEntity(_ node: MachOBundleAnalysis.Node) -> AnatomyEntity {
        var entity = AnatomyEntity.make(
            type: .unresolvedDependency, title: node.id,
            subtitle: "Install name does not resolve",
            identity: AnatomyIdentity(identifier: node.id),
            source: analyzer, analysisState: .unavailable)
        entity.add("Install Name", node.id, from: analyzer)
        entity.add("Names", node.name, from: analyzer)
        return entity
    }

    private func binaryEntity(_ node: MachOBundleAnalysis.Node) -> AnatomyEntity {
        let path = node.path
        // Named by its own file, not by the framework around it. The dependency analysis names
        // a binary after the bundle it sits in, which is right in a tree where the framework is
        // the unit; here the bundle is a separate entity of its own, and borrowing its name
        // would give six different libraries inside one framework the same title.
        var entity = AnatomyEntity.make(
            type: type(of: node),
            title: path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? node.name,
            subtitle: node.kind == .external ? "Outside the application" : nil,
            identity: AnatomyIdentity(canonicalPath: path.map { URL(fileURLWithPath: $0).canonicalPath },
                                      machOUUID: node.uuid,
                                      identifier: path == nil ? node.id : nil,
                                      componentID: node.componentID),
            source: analyzer,
            analysisState: node.architectures.isEmpty ? .partial : .complete,
            url: path.map { URL(fileURLWithPath: $0) },
            bytes: node.bytes > 0 ? node.bytes : nil)
        if !node.architectures.isEmpty {
            entity.add("Architectures", node.architectures.joined(separator: ", "), from: analyzer)
        }
        entity.add("Mach-O UUID", node.uuid, from: analyzer)
        if let hasSignature = node.hasCodeSignature {
            entity.add("Code Signature", hasSignature ? "Present" : "Absent", from: analyzer)
        }
        return entity
    }

    /// A Mach-O node is a file; what kind of code it is follows from where it sits.
    private func type(of node: MachOBundleAnalysis.Node) -> AnatomyEntityType {
        guard let path = node.path else { return .dynamicLibrary }
        if path.hasSuffix(".dylib") || path.hasSuffix(".so") { return .dynamicLibrary }
        return .executable
    }

    // MARK: Bundles around binaries

    /// The bundle a binary lives in, derived from the path alone.
    ///
    /// Path arithmetic on purpose: the contributor must not consult another inspector's
    /// results, so it works out from `.../Sparkle.framework/Versions/A/Sparkle` that the thing
    /// that ships is `Sparkle.framework`. The stub it emits carries only the path, which is all
    /// entity resolution needs to recognise it as the framework the bundle inspector described.
    private func enclosingBundle(of node: MachOBundleAnalysis.Node)
        -> (bundle: AnatomyEntity, type: AnatomyRelationshipType, evidence: RelationshipEvidence)? {
        guard let path = node.path else { return nil }
        let url = URL(fileURLWithPath: path)
        let file = url.lastPathComponent
        var candidate = url.deletingLastPathComponent()
        var depth = 0
        while depth < 6, candidate.path != "/" {
            if let type = Self.bundleType(for: candidate.pathExtension.lowercased()) {
                // The application itself is not "a bundle around a binary" in the sense this
                // edge means; the bundle inspector already states which binary it declares.
                guard candidate.canonicalPath != applicationPath else { return nil }
                let entity = AnatomyEntity.make(
                    type: type, title: candidate.lastPathComponent,
                    identity: AnatomyIdentity(canonicalPath: candidate.canonicalPath),
                    source: analyzer, url: candidate)
                // A framework has one binary it *is* and any number of others it merely ships.
                // Sparkle.framework executes Sparkle; it does not execute the libEGL.dylib in
                // its Libraries folder, and saying so would be a claim about loading that
                // nothing here established.
                let principal = candidate.deletingPathExtension().lastPathComponent
                let isPrincipal = file == principal
                let relationship: AnatomyRelationshipType = isPrincipal ? .executes : .contains
                let evidence = RelationshipEvidence(
                    isPrincipal ? .bundleExecutable : .physicalContainment, from: analyzer,
                    detail: isPrincipal
                        ? "\(file) is the Mach-O binary \(candidate.lastPathComponent) is named for."
                        : "\(file) is a Mach-O binary shipped inside \(candidate.lastPathComponent).",
                    value: file, strength: .decisive)
                return (entity, relationship, evidence)
            }
            candidate = candidate.deletingLastPathComponent()
            depth += 1
        }
        return nil
    }

    private static func bundleType(for pathExtension: String) -> AnatomyEntityType? {
        switch pathExtension {
        case "framework": .framework
        case "xpc": .xpcService
        case "appex": .appExtension
        case "app": .helperApplication
        case "plugin", "bundle": .plugin
        default: nil
        }
    }

    // MARK: Dependencies

    /// One load command, with the install name and how it was followed attached.
    ///
    /// This is the evidence §55 asks for, and it is the reason the analysis was taught to keep
    /// install names: "links to Sparkle" is an assertion, and "LC_LOAD_DYLIB
    /// @rpath/Sparkle.framework/Versions/B/Sparkle, resolved through @rpath to this file" is
    /// something a reader can go and check with `otool`.
    private func dependency(_ edge: MachOBundleAnalysis.Edge,
                            from: MachOBundleAnalysis.Node, to: MachOBundleAnalysis.Node,
                            source: AnatomyEntity.ID, target: AnatomyEntity.ID) -> AnatomyRelationship {
        var evidence: [RelationshipEvidence] = []
        let installName = edge.installName.isEmpty ? to.id : edge.installName
        evidence.append(RelationshipEvidence(
            .machODependency, from: analyzer,
            detail: "\(from.name) carries a load command for \(installName).",
            value: installName, strength: .decisive))
        if installName.hasPrefix("@"), let path = to.path {
            evidence.append(RelationshipEvidence(
                .rpathResolution, from: analyzer,
                detail: edge.resolution.isEmpty
                    ? "The install name resolves to \(path)."
                    : "Resolved as: \(edge.resolution.joined(separator: " → "))",
                value: path, strength: .moderate))
        }
        if edge.isWeak {
            evidence.append(RelationshipEvidence(
                .weakLink, from: analyzer,
                detail: "The link is weak: the binary loads without it if it is not there.",
                value: nil, strength: .moderate))
        }
        if to.kind == .unresolved {
            evidence.append(RelationshipEvidence(
                .unresolved, from: analyzer,
                detail: "\(installName) does not lead to a file this inspector can see. The library may be supplied by a host application or installed elsewhere.",
                value: installName, strength: .moderate, polarity: .context))
        }
        return AnatomyRelationship(from: source, to: target, type: .linksTo, evidence: evidence)
    }
}
