import Foundation

/// Reads the assembled graph and states what it shows.
///
/// These are observations, not findings. A helper signed by another team is how a great many
/// applications ship a third-party updater; an application group shared between an app and its
/// extension is how extensions are meant to work; a JIT entitlement is what every browser and
/// every scripting runtime needs. Presenting any of that as a problem would make the inspector
/// scareware, which is the one thing it must not be. What the engine does instead is say
/// plainly what is there and let the reader decide whether it matters to them.
///
/// Everything here is derived from the graph after it has been assembled, which is why it
/// lives apart from the contributors: no single inspector can see that a framework is signed
/// by one team while the application is signed by another, because no single inspector looks
/// at both.
enum AnatomyObservationEngine {
    static func observations(for anatomy: ApplicationAnatomy,
                             resolutions: [AnatomyEntityResolver.Resolution] = []) -> [AnatomyObservation] {
        guard let root = anatomy.root else { return [] }
        var result: [AnatomyObservation] = []
        result += composition(anatomy, root: root)
        result += dependencies(anatomy, root: root)
        result += teams(anatomy, root: root)
        result += sharing(anatomy)
        result += privacy(anatomy)
        result += identityConflicts(anatomy)
        result += coverage(anatomy)
        return result
    }

    // MARK: What the application is made of

    private static func composition(_ anatomy: ApplicationAnatomy, root: AnatomyEntity) -> [AnatomyObservation] {
        var result: [AnatomyObservation] = []
        for type in [AnatomyEntityType.helperApplication, .xpcService, .appExtension, .loginItem] {
            let members = anatomy.entities(ofType: type)
            guard !members.isEmpty else { continue }
            result.append(AnatomyObservation(
                .information,
                title: "\(members.count) \(members.count == 1 ? type.rawValue.lowercased() : type.plural.lowercased())",
                evidence: members.map(\.title).sorted().joined(separator: ", "),
                subjects: members.map(\.id), source: .bundle))
        }
        let frameworks = anatomy.entities(ofType: .framework)
        if !frameworks.isEmpty {
            result.append(AnatomyObservation(
                .information,
                title: "Ships \(frameworks.count) embedded \(frameworks.count == 1 ? "framework" : "frameworks")",
                evidence: "Frameworks shipped inside the bundle rather than borrowed from macOS.",
                subjects: frameworks.map(\.id), source: .bundle))
        }
        return result
    }

    // MARK: What it links against

    private static func dependencies(_ anatomy: ApplicationAnatomy, root: AnatomyEntity) -> [AnatomyObservation] {
        var result: [AnatomyObservation] = []
        let embedded = anatomy.relationships.filter {
            $0.type == .linksTo && anatomy.entity($0.target).map { $0.type != .systemDependency } == true
        }
        if let mainExecutable = mainExecutable(anatomy, root: root) {
            let links = embedded.count { $0.source == mainExecutable.id }
            if links > 0 {
                result.append(AnatomyObservation(
                    .information,
                    title: "The main executable links to \(links) embedded \(links == 1 ? "library" : "libraries")",
                    evidence: "Read from the binary's load commands.",
                    subjects: [mainExecutable.id], source: .machO))
            }
        }
        let unresolved = anatomy.entities(ofType: .unresolvedDependency)
        if !unresolved.isEmpty {
            result.append(AnatomyObservation(
                .notable,
                title: "\(unresolved.count) \(unresolved.count == 1 ? "dependency" : "dependencies") could not be resolved",
                evidence: "The install name does not point at anything this inspector can see. That is normal for a library supplied by a host application or installed elsewhere on the system.",
                subjects: unresolved.map(\.id), source: .machO))
        }
        return result
    }

    private static func mainExecutable(_ anatomy: ApplicationAnatomy, root: AnatomyEntity) -> AnatomyEntity? {
        anatomy.outgoing(from: root.id)
            .first { $0.type == .executes }
            .flatMap { anatomy.entity($0.target) }
    }

    // MARK: Who signed what

    private static func teams(_ anatomy: ApplicationAnatomy, root: AnatomyEntity) -> [AnatomyObservation] {
        let teams = anatomy.entities(ofType: .team)
        guard teams.count > 1 else { return [] }
        let applicationTeam = anatomy.outgoing(from: root.id)
            .first { $0.type == .belongsToTeam }
            .flatMap { anatomy.entity($0.target) }
        let others = teams.filter { $0.id != applicationTeam?.id }
        guard !others.isEmpty else { return [] }
        var members: [String] = []
        for team in others {
            for relationship in anatomy.incoming(to: team.id) where relationship.type == .belongsToTeam {
                if let entity = anatomy.entity(relationship.source) { members.append(entity.title) }
            }
        }
        return [AnatomyObservation(
            .notable,
            title: "Components from \(teams.count) signing teams",
            evidence: "\(members.sorted().joined(separator: ", ")) \(members.count == 1 ? "is" : "are") signed by a team other than the application's. Shipping a third-party framework or updater signed by its own vendor is ordinary; it is recorded here because it is a fact about who vouches for what runs.",
            subjects: others.map(\.id), source: .codeSignature)]
    }

    // MARK: What is shared

    private static func sharing(_ anatomy: ApplicationAnatomy) -> [AnatomyObservation] {
        var result: [AnatomyObservation] = []
        for type in [AnatomyEntityType.applicationGroup, .keychainGroup] {
            for group in anatomy.entities(ofType: type) {
                let members = anatomy.incoming(to: group.id).filter { $0.type == .memberOf }
                guard members.count > 1 else { continue }
                let names = members.compactMap { anatomy.entity($0.source)?.title }.sorted()
                result.append(AnatomyObservation(
                    .information,
                    title: "\(members.count) components share \(group.title)",
                    evidence: "\(names.joined(separator: ", ")) all name the same \(type.rawValue.lowercased()) in their signed entitlements.",
                    subjects: [group.id] + members.map(\.source), source: .entitlements))
            }
        }
        return result
    }

    // MARK: What is declared

    private static func privacy(_ anatomy: ApplicationAnatomy) -> [AnatomyObservation] {
        var result: [AnatomyObservation] = []
        // A declaration that came from something the application embeds rather than from the
        // application's own manifest is worth naming, because the two read identically in a
        // privacy report and mean rather different things about who chose it.
        for manifest in anatomy.entities(ofType: .privacyManifest) {
            let owner = anatomy.incoming(to: manifest.id)
                .first { $0.type == .contains }
                .flatMap { anatomy.entity($0.source) }
            guard let owner, owner.type != .application else { continue }
            let declared = anatomy.outgoing(from: manifest.id).filter { $0.type == .declares }
            guard !declared.isEmpty else { continue }
            let subjects = declared.compactMap { anatomy.entity($0.target)?.title }.sorted()
            result.append(AnatomyObservation(
                .notable,
                title: "\(owner.title) carries its own privacy manifest",
                evidence: "It declares \(subjects.joined(separator: ", ")). The declaration comes from a component the application embeds, not from the application's own manifest.",
                subjects: [manifest.id, owner.id], source: .privacy))
        }
        return result
    }

    // MARK: What disagreed

    private static func identityConflicts(_ anatomy: ApplicationAnatomy) -> [AnatomyObservation] {
        anatomy.entities.filter { !$0.conflicts.isEmpty }.map { entity in
            let detail = entity.conflicts.map { name -> String in
                let answers = entity.attributes(named: name)
                    .map { "\($0.value) (\($0.source.rawValue))" }
                    .joined(separator: " vs ")
                return "\(name): \(answers)"
            }
            return AnatomyObservation(
                .notable,
                title: "Two inspectors describe \(entity.title) differently",
                evidence: "\(detail.joined(separator: "; ")). Both answers are kept; neither was chosen for you.",
                subjects: [entity.id])
        }
    }

    // MARK: What was not established

    private static func coverage(_ anatomy: ApplicationAnatomy) -> [AnatomyObservation] {
        anatomy.contributions
            .filter { $0.state == .failed || $0.state == .partial }
            .map { contribution in
                AnatomyObservation(
                    .information,
                    title: contribution.state == .failed
                        ? "\(contribution.analyzer.rawValue) could not run"
                        : "\(contribution.analyzer.rawValue) returned partial results",
                    evidence: contribution.issues.isEmpty
                        ? "The rest of the anatomy is unaffected; what this analyzer would have added is simply not here."
                        : contribution.issues.joined(separator: "; "),
                    source: contribution.analyzer)
            }
    }
}
