import Foundation

/// What one inspector has to say about an application, in the anatomy's own terms.
///
/// Contributors do not know about each other and never look each other up. Each one turns the
/// result it already produces into entities and relationships, and the builder is the only
/// thing that knows they describe the same application. That is what keeps the inspectors
/// independent: adding a seventh does not mean touching the other six.
struct AnatomyFacts: Sendable {
    let analyzer: AnatomyAnalyzer
    var entities: [AnatomyEntity]
    var relationships: [AnatomyRelationship]
    var observations: [AnatomyObservation]
    /// Names this analyzer resolved during its own reading, with what each one led to.
    ///
    /// Not entities and not relationships: an observation that a name led to a filesystem
    /// object is a statement about identity, and the only thing that can act on it is the
    /// resolver. A contributor states what it saw and never decides what it means.
    var filesystemIdentities: [FilesystemIdentityObservation]
    var state: AnatomyAnalysisState
    /// What the analyzer could not read. Carried through to the graph rather than dropped.
    var issues: [String]

    init(analyzer: AnatomyAnalyzer, entities: [AnatomyEntity] = [],
         relationships: [AnatomyRelationship] = [], observations: [AnatomyObservation] = [],
         filesystemIdentities: [FilesystemIdentityObservation] = [],
         state: AnatomyAnalysisState = .complete, issues: [String] = []) {
        self.analyzer = analyzer
        self.entities = entities
        self.relationships = relationships
        self.observations = observations
        self.filesystemIdentities = filesystemIdentities
        self.state = state
        self.issues = issues
    }

    /// A contributor that was asked and could not run, so the graph can say which part of the
    /// answer is missing instead of silently being short.
    static func failed(_ analyzer: AnatomyAnalyzer, _ reason: String) -> AnatomyFacts {
        AnatomyFacts(analyzer: analyzer, state: .failed, issues: [reason])
    }

    static func unavailable(_ analyzer: AnatomyAnalyzer) -> AnatomyFacts {
        AnatomyFacts(analyzer: analyzer, state: .unavailable)
    }
}

/// Assembles one coherent application model out of the inspectors' separate results.
///
/// The builder is deliberately incremental. An application's bundle structure is known in
/// milliseconds, its dependency graph in a second, its signature in several, and its related
/// files only after a filesystem scan. Waiting for all of them before showing anything would
/// leave the reader looking at a spinner while the answer they wanted was already known, so
/// each contribution is folded in as it arrives and the graph can be built and shown at any
/// point along the way.
struct ApplicationAnatomyBuilder: Sendable {
    private(set) var application: AnatomyApplicationIdentity
    private var resolver = AnatomyEntityResolver()
    private var relationships: [AnatomyRelationship.ID: AnatomyRelationship] = [:]
    private var relationshipOrder: [AnatomyRelationship.ID] = []
    private var observations: [AnatomyObservation] = []
    private var contributions: [AnatomyAnalyzer: AnatomyContribution] = [:]
    private var contributionOrder: [AnatomyAnalyzer] = []

    init(application: AnatomyApplicationIdentity) {
        self.application = application
    }

    /// Fills in facts about the application itself that a later analyzer established.
    ///
    /// The signature is what names the team, and it arrives after the bundle walk. Nothing is
    /// overwritten: only answers that were missing are filled in.
    mutating func refine(signingIdentity: String? = nil, teamIdentifier: String? = nil,
                         bundleIdentifier: String? = nil, version: String? = nil,
                         build: String? = nil, bytes: Int64? = nil) {
        application = AnatomyApplicationIdentity(
            name: application.name,
            bundleIdentifier: application.bundleIdentifier ?? bundleIdentifier,
            version: application.version ?? version,
            build: application.build ?? build,
            path: application.path,
            bytes: application.bytes ?? bytes,
            signingIdentity: application.signingIdentity ?? signingIdentity,
            teamIdentifier: application.teamIdentifier ?? teamIdentifier)
    }

    /// Folds one inspector's result into the model.
    ///
    /// Entities are resolved first so that every relationship can be rewritten onto whatever
    /// ids the entities actually ended up with. A contributor that points an edge at a
    /// framework it described itself therefore ends up pointing at the one entity every other
    /// contributor also found, which is the whole purpose of the exercise.
    mutating func add(_ facts: AnatomyFacts) {
        // Before the entities, because what a name was observed to lead to decides which
        // entities the ones in this contribution are. An analyzer that reported an object it
        // also describes has to have its identity claim on record before that description
        // arrives, or the description lands on a second node and the two never meet.
        //
        // Nothing is created here. An observation about a name no entity stands at is kept by
        // the reading that made it and changes nothing in the graph.
        for observation in facts.filesystemIdentities { resolver.observed(observation) }
        var entityCount = 0
        for entity in facts.entities {
            resolver.resolve(entity)
            entityCount += 1
        }
        var relationshipCount = 0
        for relationship in facts.relationships {
            guard record(relationship) else { continue }
            relationshipCount += 1
        }
        for observation in facts.observations where !observations.contains(observation) {
            observations.append(observation)
        }
        let contribution = AnatomyContribution(analyzer: facts.analyzer, state: facts.state,
                                               entityCount: entityCount,
                                               relationshipCount: relationshipCount,
                                               issues: facts.issues)
        if contributions.updateValue(contribution, forKey: facts.analyzer) == nil {
            contributionOrder.append(facts.analyzer)
        }
    }

    /// Marks an analyzer as running, so the graph can show the work in progress rather than
    /// implying that what is missing is not there.
    mutating func expect(_ analyzer: AnatomyAnalyzer, state: AnatomyAnalysisState = .pending) {
        guard contributions[analyzer] == nil || contributions[analyzer]?.state == .pending else { return }
        if contributions[analyzer] == nil { contributionOrder.append(analyzer) }
        contributions[analyzer] = AnatomyContribution(analyzer: analyzer, state: state)
    }

    /// Stores a relationship, merging its evidence with any already recorded for the same edge.
    ///
    /// Two analyzers reaching the same conclusion is not two relationships; it is one
    /// relationship with two reasons behind it, and that is exactly what `4 evidence sources`
    /// in the inspector means.
    @discardableResult
    private mutating func record(_ relationship: AnatomyRelationship) -> Bool {
        let source = resolver.canonical(relationship.source)
        let target = resolver.canonical(relationship.target)
        // Resolution can make an edge point at itself — the Mach-O analyzer describing a
        // bundle's own executable, say. A self-edge carries no information and would draw as
        // a loop nobody asked for.
        guard source != target else { return false }
        guard resolver.entity(source) != nil, resolver.entity(target) != nil else { return false }
        guard !relationship.evidence.isEmpty else { return false }
        let rewritten = AnatomyRelationship(from: source, to: target, type: relationship.type,
                                            evidence: relationship.evidence,
                                            observation: relationship.observation)
        // The first analyzer to say something is listed first. Folding the new statement into
        // the existing one rather than the other way round is what keeps `provenance` in the
        // order the reasons were actually established.
        if var existing = relationships[rewritten.id] {
            existing.merge(rewritten)
            relationships[rewritten.id] = existing
            return false
        }
        relationships[rewritten.id] = rewritten
        relationshipOrder.append(rewritten.id)
        return true
    }

    /// The model as it stands, with the observations the assembled graph itself supports.
    func build() -> ApplicationAnatomy {
        let entities = resolver.entities
        let edges = relationshipOrder.compactMap { relationships[$0] }
        let base = ApplicationAnatomy(
            application: application, entities: entities, relationships: edges,
            observations: observations,
            contributions: contributionOrder.compactMap { contributions[$0] })
        let derived = AnatomyObservationEngine.observations(for: base, resolutions: resolver.resolutions)
        var combined = observations
        for observation in derived where !combined.contains(observation) { combined.append(observation) }
        return ApplicationAnatomy(application: application, entities: entities, relationships: edges,
                                  observations: combined,
                                  contributions: contributionOrder.compactMap { contributions[$0] },
                                  createdAt: base.createdAt)
    }
}
