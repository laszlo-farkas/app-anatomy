import Foundation

// MARK: - Observations

/// Something the assembled graph makes visible, stated as a fact with its evidence attached.
///
/// An observation is never a verdict. A helper signed by another team is how a great many
/// legitimate applications ship an updater; an application group shared with an extension is
/// how extensions are meant to work. The anatomy says what it found and leaves the judgement
/// to the reader, because an inspector that cried wolf would be worth less than no inspector.
struct AnatomyObservation: Sendable, Equatable, Identifiable, Codable {
    enum Tone: String, Sendable, Codable {
        /// A fact established beyond doubt.
        case confirmed = "Confirmed"
        /// Context, offered because it helps read the rest.
        case information = "Information"
        /// Unusual enough to be worth a second look, and not on its own a fault.
        case notable = "Worth knowing"
    }

    let tone: Tone
    let title: String
    /// What was observed, in the concrete.
    let evidence: String
    /// Entities the observation is about, so it can be followed into the graph.
    let subjects: [AnatomyEntity.ID]
    let source: AnatomyAnalyzer

    var id: String { "\(tone.rawValue)\u{1}\(title)\u{1}\(evidence)" }

    var symbol: String {
        switch tone {
        case .confirmed: "checkmark.circle"
        case .information: "info.circle"
        case .notable: "eye.circle"
        }
    }

    init(_ tone: Tone, title: String, evidence: String, subjects: [AnatomyEntity.ID] = [],
         source: AnatomyAnalyzer = .anatomy) {
        self.tone = tone
        self.title = title
        self.evidence = evidence
        self.subjects = subjects
        self.source = source
    }
}

// MARK: - Contribution state

/// How one analyzer's pass went, kept so a partial graph can say which part is missing.
struct AnatomyContribution: Sendable, Equatable, Identifiable, Codable {
    let analyzer: AnatomyAnalyzer
    var state: AnatomyAnalysisState
    var entityCount: Int
    var relationshipCount: Int
    /// What the analyzer could not read. Never silently dropped.
    var issues: [String]

    var id: String { analyzer.rawValue }

    init(analyzer: AnatomyAnalyzer, state: AnatomyAnalysisState, entityCount: Int = 0,
         relationshipCount: Int = 0, issues: [String] = []) {
        self.analyzer = analyzer
        self.state = state
        self.entityCount = entityCount
        self.relationshipCount = relationshipCount
        self.issues = issues
    }
}

// MARK: - Application identity

/// Who the application at the root of the graph is.
struct AnatomyApplicationIdentity: Sendable, Equatable, Codable {
    let name: String
    let bundleIdentifier: String?
    let version: String?
    let build: String?
    let path: String
    let bytes: Int64?
    let signingIdentity: String?
    let teamIdentifier: String?

    init(name: String, bundleIdentifier: String? = nil, version: String? = nil, build: String? = nil,
         path: String, bytes: Int64? = nil, signingIdentity: String? = nil, teamIdentifier: String? = nil) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.build = build
        self.path = path
        self.bytes = bytes
        self.signingIdentity = signingIdentity
        self.teamIdentifier = teamIdentifier
    }

    var displayVersion: String {
        switch (version, build) {
        case let (version?, build?) where version != build: "\(version) (\(build))"
        case let (version?, _): version
        case let (nil, build?): build
        default: "No version"
        }
    }
}

// MARK: - The graph

/// Everything the inspectors established about one application, and how it hangs together.
///
/// This is the model the whole feature exists for. The bundle inspector knows what components
/// there are; the Mach-O analyzer knows what links to what; the signature inspector knows who
/// vouches for each part; entitlements knows what they may share; privacy knows what they
/// declare; the uninstall analyzer knows what they leave behind. Each of those on its own is a
/// list. Put together, with an explicit reason on every connection, they are an answer to the
/// question a person actually has: how does this application fit together?
///
/// It is a directed graph rather than a tree at the domain level, deliberately. Dependency
/// graphs contain cycles, the same framework is reached from several places, and a tree could
/// represent neither. Trees are a *view* of this, built on demand and allowed to stop.
struct ApplicationAnatomy: Sendable {
    let application: AnatomyApplicationIdentity
    let entities: [AnatomyEntity]
    let relationships: [AnatomyRelationship]
    let observations: [AnatomyObservation]
    /// One entry per analyzer that was asked to contribute, whether or not it succeeded.
    let contributions: [AnatomyContribution]
    let createdAt: Date

    /// Adjacency, indexed once at construction.
    ///
    /// Answering "what hangs off this?" by scanning the relationship list is fine for ten
    /// edges and ruinous for two thousand: the tree redraws on every expansion and every
    /// filter change, and a linear scan per row turns that into seconds of stalled main
    /// thread. The cost is paid once, off the main actor, where nobody is waiting.
    private let byID: [AnatomyEntity.ID: AnatomyEntity]
    private let outgoingByEntity: [AnatomyEntity.ID: [AnatomyRelationship]]
    private let incomingByEntity: [AnatomyEntity.ID: [AnatomyRelationship]]

    init(application: AnatomyApplicationIdentity, entities: [AnatomyEntity],
         relationships: [AnatomyRelationship], observations: [AnatomyObservation] = [],
         contributions: [AnatomyContribution] = [], createdAt: Date = Date()) {
        self.application = application
        self.entities = entities
        self.relationships = relationships
        self.observations = observations
        self.contributions = contributions
        self.createdAt = createdAt
        byID = Dictionary(entities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var outgoing: [AnatomyEntity.ID: [AnatomyRelationship]] = [:]
        var incoming: [AnatomyEntity.ID: [AnatomyRelationship]] = [:]
        for relationship in relationships {
            outgoing[relationship.source, default: []].append(relationship)
            incoming[relationship.target, default: []].append(relationship)
        }
        outgoingByEntity = outgoing
        incomingByEntity = incoming
    }

    static func empty(at url: URL) -> ApplicationAnatomy {
        ApplicationAnatomy(application: AnatomyApplicationIdentity(name: url.lastPathComponent,
                                                                   path: url.path),
                           entities: [], relationships: [])
    }

    var isEmpty: Bool { entities.isEmpty }

    // MARK: Lookup

    func entity(_ id: AnatomyEntity.ID?) -> AnatomyEntity? {
        guard let id else { return nil }
        return byID[id]
    }

    /// The application the graph is about, which is always its root.
    var root: AnatomyEntity? {
        entities.first { $0.type == .application && $0.identity.canonicalPath == application.path }
            ?? entities.first { $0.type == .application }
    }

    /// The entity for a bundle-relative component id, which is how every other pane in App
    /// Anatomy addresses a component.
    func entity(forComponent componentID: String) -> AnatomyEntity? {
        entities.first { $0.identity.componentID == componentID }
    }

    func entities(ofType type: AnatomyEntityType) -> [AnatomyEntity] {
        entities.filter { $0.type == type }
    }

    func entities(in cluster: AnatomyCluster) -> [AnatomyEntity] {
        entities.filter { $0.cluster == cluster }
    }

    // MARK: Adjacency

    func outgoing(from id: AnatomyEntity.ID) -> [AnatomyRelationship] {
        outgoingByEntity[id] ?? []
    }

    func incoming(to id: AnatomyEntity.ID) -> [AnatomyRelationship] {
        incomingByEntity[id] ?? []
    }

    /// Every edge with this entity at either end, which is what the node inspector lists.
    func relationships(touching id: AnatomyEntity.ID) -> [AnatomyRelationship] {
        outgoing(from: id) + incoming(to: id)
    }

    func relationship(_ id: AnatomyRelationship.ID) -> AnatomyRelationship? {
        relationships.first { $0.id == id }
    }

    /// The entities directly under this one along the structural relationships.
    ///
    /// Structure only — a framework's children are the things it contains and executes, not
    /// everything that happens to link to it. Following every edge would make the tree an
    /// unbounded walk of the whole graph.
    func children(of id: AnatomyEntity.ID) -> [AnatomyEntity] {
        var seen = Set<AnatomyEntity.ID>()
        return outgoing(from: id)
            .filter { $0.type.isHierarchical }
            .compactMap { byID[$0.target] }
            .filter { seen.insert($0.id).inserted }
    }

    /// Entities within `depth` hops of this one, ignoring direction.
    ///
    /// Undirected on purpose: a reader who focuses on a framework wants both what it needs
    /// and what needs it, and making them ask twice would be a worse answer.
    func neighbourhood(of id: AnatomyEntity.ID, depth: Int) -> Set<AnatomyEntity.ID> {
        var reached: Set<AnatomyEntity.ID> = [id]
        var frontier: [AnatomyEntity.ID] = [id]
        var remaining = max(0, depth)
        while remaining > 0, !frontier.isEmpty {
            var next: [AnatomyEntity.ID] = []
            for entity in frontier {
                for relationship in relationships(touching: entity) {
                    let other = relationship.source == entity ? relationship.target : relationship.source
                    if reached.insert(other).inserted { next.append(other) }
                }
            }
            frontier = next
            remaining -= 1
        }
        return reached
    }

    // MARK: Paths

    /// The shortest chain of relationships connecting two entities, if there is one.
    ///
    /// This is what answers "how is this file related to the app?" — the question a person
    /// asks when they find a database in a group container and want to know what put it there.
    /// Breadth-first, so the chain returned is the shortest one, which is also the one easiest
    /// to read. Direction is ignored during the search and preserved in the result.
    func path(from start: AnatomyEntity.ID, to destination: AnatomyEntity.ID) -> [AnatomyRelationship]? {
        guard start != destination else { return [] }
        guard byID[start] != nil, byID[destination] != nil else { return nil }
        var visited: Set<AnatomyEntity.ID> = [start]
        var queue: [AnatomyEntity.ID] = [start]
        var arrival: [AnatomyEntity.ID: AnatomyRelationship] = [:]
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            for relationship in relationships(touching: current) {
                let other = relationship.source == current ? relationship.target : relationship.source
                guard visited.insert(other).inserted else { continue }
                arrival[other] = relationship
                if other == destination {
                    var chain: [AnatomyRelationship] = []
                    var step = destination
                    while let edge = arrival[step] {
                        chain.append(edge)
                        step = edge.source == step ? edge.target : edge.source
                        if step == start { break }
                    }
                    return chain.reversed()
                }
                queue.append(other)
            }
        }
        return nil
    }

    /// Why an entity is part of the application: the chain back to the root and its weakest link.
    ///
    /// A chain is only as strong as its weakest relationship. A file reached through a
    /// resemblance is a `possible` member of the application even if every other step in the
    /// chain is certain, and saying so is the difference between a safe uninstall and a
    /// destructive one.
    struct Explanation: Sendable {
        let chain: [AnatomyRelationship]
        let confidence: RelationshipConfidence
        /// The chain in words, one step per line.
        let summary: String
    }

    func explain(_ id: AnatomyEntity.ID) -> Explanation? {
        guard let root, let chain = path(from: root.id, to: id) else { return nil }
        let confidence = chain.map(\.confidence).max() ?? .confirmed
        var lines: [String] = []
        var step = root.id
        for relationship in chain {
            let forwards = relationship.source == step
            let next = forwards ? relationship.target : relationship.source
            let label = forwards ? relationship.type.rawValue : relationship.type.inverseLabel
            let from = byID[step]?.title ?? step
            let to = byID[next]?.title ?? next
            lines.append("\(from) — \(label.lowercased()) → \(to)")
            step = next
        }
        return Explanation(chain: chain, confidence: confidence, summary: lines.joined(separator: "\n"))
    }

    // MARK: Counts

    var staticRelationships: [AnatomyRelationship] { relationships.filter { !$0.type.isRuntime } }
    var runtimeRelationships: [AnatomyRelationship] { relationships.filter(\.type.isRuntime) }

    func count(of confidence: RelationshipConfidence) -> Int {
        relationships.count { $0.confidence == confidence }
    }

    /// Whether any analyzer reported less than the whole answer, so the counts are known
    /// not to be final.
    var isPartial: Bool {
        contributions.contains { $0.state == .partial || $0.state == .failed }
    }

    var issues: [String] { contributions.flatMap(\.issues) }

    /// Clusters with something in them, in presentation order.
    var populatedClusters: [AnatomyCluster] {
        AnatomyCluster.presentationOrder.filter { cluster in
            entities.contains { $0.cluster == cluster && $0.type != .application }
        }
    }
}

// MARK: - Snapshot

/// The anatomy as something that can be written down, kept and compared.
///
/// A graph held only in memory can answer what an application is today. Written down it can
/// also answer what changed between two versions, which is the question a release engineer
/// and a security reviewer both actually have.
struct ApplicationAnatomySnapshot: Sendable, Codable {
    let application: AnatomyApplicationIdentity
    let createdAt: Date
    let entities: [AnatomyEntity]
    let relationships: [AnatomyRelationship]
    let observations: [AnatomyObservation]
    let contributions: [AnatomyContribution]

    init(_ anatomy: ApplicationAnatomy) {
        application = anatomy.application
        createdAt = anatomy.createdAt
        entities = anatomy.entities
        relationships = anatomy.relationships
        observations = anatomy.observations
        contributions = anatomy.contributions
    }

    var anatomy: ApplicationAnatomy {
        ApplicationAnatomy(application: application, entities: entities, relationships: relationships,
                           observations: observations, contributions: contributions, createdAt: createdAt)
    }
}
