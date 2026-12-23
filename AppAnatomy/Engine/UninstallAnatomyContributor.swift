import Foundation

/// Turns the related-file scan into anatomy facts.
///
/// This contributor is the reason the evidence model exists. Everywhere else in the anatomy a
/// weak relationship is a curiosity; here it is the difference between deleting the right
/// folder and deleting somebody else's. The uninstall scanner already grades every finding by
/// the evidence it gathered, and this maps that grading directly onto relationship confidence
/// so the two can never drift apart: a folder matched only on a resemblance to the application's
/// name arrives in the graph as `possible` and stays there.
///
/// Nothing here removes anything, and nothing here is an instruction. What it adds is the chain
/// — application, to the group it declares, to the container macOS gives that group, to the file
/// inside it — that answers "why is this here?" with something better than "the name matched".
struct UninstallAnatomyContributor: Sendable {
    let report: UninstallReport
    let applicationURL: URL

    init(_ report: UninstallReport, applicationURL: URL) {
        self.report = report
        self.applicationURL = applicationURL
    }

    private var analyzer: AnatomyAnalyzer { .uninstall }

    func facts() -> AnatomyFacts {
        var entities: [AnatomyEntity] = []
        var relationships: [AnatomyRelationship] = []

        // The application, described from this analyzer's side as well.
        //
        // Every edge here starts at it, and a contributor that pointed at an entity it never
        // described would produce nothing at all whenever it ran before the bundle scan.
        // Resolution folds this into the bundle inspector's much richer description of the
        // same thing, so describing it costs nothing and not describing it costs everything.
        let applicationEntity = AnatomyEntity.make(
            type: .application, title: applicationURL.lastPathComponent,
            identity: AnatomyIdentity(canonicalPath: applicationURL.canonicalPath, componentID: "."),
            source: analyzer, url: applicationURL)
        entities.append(applicationEntity)
        let applicationID = applicationEntity.id

        // The related-file report already has the exact referenced paths.
        // Do not open files or invent a new node from a launchd string here.
        let declaredTargets = Dictionary(grouping: report.related.files.filter {
            !$0.isDirectory && [.privilegedHelper, .helperTool, .updater].contains($0.category) &&
            $0.evidence.contains { $0.kind == .launchdReference && $0.isAffirmative && $0.origin == .propertyList }
        }, by: { $0.url.path })
        for file in report.related.files {
            let entity = entity(for: file)
            entities.append(entity)
            relationships.append(ownership(applicationID, entity.id, file: file))

            // A group container is not merely something the application owns: it is the
            // directory macOS hands to a declared application group. Where the scan recorded
            // which group, the graph says so, and the chain from the entitlement to the file
            // becomes followable.
            if file.category == .groupContainers, let group = file.componentIdentifier {
                let groupID = AnatomyEntity.identifier(
                    type: .applicationGroup, identity: AnatomyIdentity(identifier: group),
                    fallback: group)
                relationships.append(AnatomyRelationship(
                    from: groupID, to: entity.id, type: .mapsTo,
                    evidence: [RelationshipEvidence(
                        .containerMapping, from: analyzer,
                        detail: "macOS places the container for application group \(group) at this path.",
                        value: group, strength: .decisive)]))
            }
            // A plist is static evidence of a declared job, not proof of
            // which application installed it or of current registration.
            // Keep the scanner's graded ownership edge rather than inventing
            // an installation event.
            if [.launchAgent, .launchDaemon].contains(file.category),
               let program = file.launchDeclaration?.absoluteProgram,
               let matches = declaredTargets[program], matches.count == 1, let target = matches.first {
                let targetEntity = self.entity(for: target)
                relationships.append(AnatomyRelationship(from: entity.id, to: targetEntity.id,
                    type: .executes, evidence: [RelationshipEvidence(.plistReference, from: analyzer,
                        detail: "The launchd declaration names this exact already-inspected helper path. This establishes only the declared executable; ownership and runtime are not established.",
                        value: program, strength: .decisive)]))
            }
        }

        let state: AnatomyAnalysisState = report.isIncompleteWithoutPermission ? .partial : .complete
        return AnatomyFacts(analyzer: analyzer, entities: entities, relationships: relationships,
                            state: state, issues: report.issues)
    }

    // MARK: Entities

    private func entity(for file: RelatedFile) -> AnatomyEntity {
        var entity = AnatomyEntity.make(
            type: Self.type(of: file.category), title: file.url.lastPathComponent,
            subtitle: file.category.rawValue,
            identity: AnatomyIdentity(canonicalPath: file.url.canonicalPath,
                                      bundleIdentifier: file.ownerBundleIdentifier),
            source: analyzer, url: file.url, bytes: file.bytes)
        entity.add("Path", file.url.path, from: analyzer)
        entity.add("Category", file.category.rawValue, from: analyzer)
        entity.add("Removal", file.deletionSafety.rawValue, from: analyzer)
        if let componentIdentifier = file.componentIdentifier {
            entity.add("Belongs To", componentIdentifier, from: analyzer)
        }
        if let modified = file.modificationDate {
            entity.add("Last Modified", modified.formatted(date: .abbreviated, time: .omitted), from: analyzer)
        }
        if file.isShared { entity.add("Shared", "Other applications may rely on this.", from: analyzer) }
        if file.requiresPrivileges { entity.add("Access", "Requires administrator rights", from: analyzer) }
        if file.category == .launchAgent || file.category == .launchDaemon {
            if let declaration = file.launchDeclaration {
                declaration.addAttributes(to: &entity, source: analyzer, location: "Found outside bundle")
            } else {
                entity.add("Declaration", "Not parsed — attribution based on available evidence", from: analyzer)
                entity.add("Runtime status", "Not checked — registration and running state are unknown", from: analyzer)
            }
        }
        if file.category.holdsPrivateData {
            // Stated plainly, because the missing size is deliberate and would otherwise read
            // as a failure to measure.
            entity.add("Size", "Not measured; walking a sandbox container would attribute a private-data access to this inspector.", from: analyzer)
        }
        return entity
    }

    /// The ownership edge, carrying the scanner's own reasons verbatim.
    ///
    /// The confidence the graph shows is computed from these, using the same rule the uninstall
    /// inspector uses. There is no second opinion and no adjustment: if the two ever disagreed,
    /// one of them would be lying to somebody about to delete a folder.
    private func ownership(_ application: AnatomyEntity.ID, _ file: AnatomyEntity.ID,
                           file finding: RelatedFile) -> AnatomyRelationship {
        var evidence = finding.orderedEvidence.map(Self.evidence)
        if evidence.isEmpty {
            evidence = [RelationshipEvidence(
                .pathResemblance, from: analyzer,
                detail: "The path was found by the related-file scan, which recorded no reason for it.",
                value: finding.url.path, strength: .weak)]
        }
        if finding.isShared {
            evidence.append(RelationshipEvidence(
                .sharedWithOthers, from: analyzer,
                detail: "Something other than this application may also rely on it.",
                value: nil, strength: .moderate, polarity: .context))
        }
        let type: AnatomyRelationshipType = finding.confidence == .confirmed ? .owns : .relatedTo
        return AnatomyRelationship(from: application, to: file, type: type, evidence: evidence)
    }

    /// One scanner observation, as the graph sees it.
    ///
    /// This used to translate a whole vocabulary: uninstall kinds into relationship kinds,
    /// uninstall weights into relationship strengths, with a comment explaining that the weights
    /// mapped one to one. Both models are now the same type, so there is nothing to translate —
    /// the observation travels with its own kind, its own provenance and its own strength, and
    /// arrives in the graph as the thing the scanner actually saw rather than as the nearest
    /// relationship-shaped word for it.
    private static func evidence(_ evidence: Evidence) -> EvidenceRecord { evidence }

    private static func type(of category: RelatedFile.Category) -> AnatomyEntityType {
        switch category {
        case .application: .application
        case .applicationSupport: .applicationSupport
        case .caches: .cache
        case .preferences: .preferences
        case .containers: .container
        case .groupContainers: .groupContainer
        case .launchAgent: .launchAgent
        case .launchDaemon: .launchDaemon
        case .privilegedHelper: .privilegedHelper
        case .helperTool, .updater: .executable
        case .logs, .savedState, .httpStorage: .file
        }
    }
}
