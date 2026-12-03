import Foundation

// MARK: - Evidence

/// How much one observation can carry on its own.
///
/// Magnitude and nothing else. Which way the observation points is `EvidencePolarity`, and the
/// two used to be one scale: a `caveat` case sat at the bottom of this enum, which said "argues
/// against" in a vocabulary whose other four words say "how much". That made a decisive argument
/// *against* a claim indistinguishable from a feeble argument *for* it, and those are opposites.
///
/// Four levels, because three of them decide a confidence and the fourth decides whether the
/// reader is being shown a reason or a resemblance.
enum EvidenceStrength: String, Sendable, Codable, CaseIterable, Comparable {
    /// Only this could have produced the observation: a load command naming the file, physical
    /// containment, an exact identifier match.
    case decisive = "Decisive"
    /// Strong, but something else could in principle explain it.
    case strong = "Strong"
    /// Consistent with the claim and worth little on its own.
    case moderate = "Moderate"
    /// A resemblance. Never sufficient, however many of them there are.
    case weak = "Weak"

    var rank: Int {
        switch self {
        case .decisive: 0
        case .strong: 1
        case .moderate: 2
        case .weak: 3
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

/// The kinds of observation the anatomy graph makes.
///
/// A vocabulary rather than a model: the evidence itself is `EvidenceRecord`, shared with every
/// other inspector, and this names the kinds of thing *this* one observes. Domain vocabularies
/// stay domain-specific on purpose — a Mach-O load command and a launchd job are not the same
/// idea wearing two hats.
enum RelationshipEvidenceKind: String, Sendable, Codable, CaseIterable {
    // Direct: the thing itself was observed.
    case physicalContainment = "Physically embedded in the bundle"
    case declaredExecutable = "Declared main executable"
    case bundleExecutable = "Executable of this bundle"
    case machODependency = "Mach-O load command"
    case rpathResolution = "Resolved through @rpath"
    case weakLink = "Weakly linked"
    case signingIdentity = "Code signing identity"
    case certificateChain = "Certificate chain"
    case teamIdentifier = "Team identifier"
    case entitlementIdentifier = "Exact entitlement identifier"
    case entitlementKey = "Entitlement present in the signature"
    case bundleIdentifier = "Exact bundle identifier match"
    case plistReference = "Explicit property list reference"
    case usageDescription = "Info.plist usage description"
    case manifestDeclaration = "Privacy manifest declaration"
    case manifestLocation = "Privacy manifest inside this component"
    case containerMapping = "Container path for a declared identifier"
    case launchdProgram = "Launchd job runs this executable"
    case componentIdentifier = "Shipped component identifier"
    case runningProcess = "Process running from this executable"
    case processParent = "Parent process identifier"
    case socketOwnership = "Socket held by this process"
    case listeningSocket = "Socket in the kernel's listen state"
    case hostnameResolution = "Address resolved to a hostname"
    case openDescriptor = "Open file descriptor"
    case grantedPermission = "Permission recorded by macOS"

    // Inferred: something consistent with the relationship was observed.
    case identifierNamespace = "Shared identifier namespace"
    case nameResemblance = "Name resemblance"
    case pathResemblance = "Path resemblance"
    case convention = "Known convention"
    case sameTeam = "Same team identifier"

    // Caveats.
    case differentTeam = "Signed by a different team"
    case unresolved = "Dependency could not be resolved"
    case sharedWithOthers = "May be used by other applications"
    case unreadable = "Could not be read"

    /// Whether the observation is of the relationship itself, or of a resemblance to it.
    ///
    /// The distinction §36 asks for: physical containment is direct, a folder whose name
    /// looks like the app's is not, and a reader deciding whether to delete something
    /// needs to know which kind of reason they are being given.
    var isDirect: Bool {
        switch self {
        case .identifierNamespace, .nameResemblance, .pathResemblance, .convention, .sameTeam,
             .hostnameResolution:
            false
        default: true
        }
    }
}


// MARK: - Confidence

/// How sure the anatomy is that a relationship exists.
///
/// Never set by hand: it is derived from the evidence actually gathered, so a label and the
/// reasons behind it cannot drift apart. `confirmed` needs one decisive observation — a load
/// command, physical containment, an exact identifier. Resemblance alone is `possible` and
/// stays `possible` however much of it there is, which is what stops the graph from inventing
/// certainty out of coincidence.
enum RelationshipConfidence: String, Sendable, Codable, CaseIterable, Comparable {
    case confirmed = "Confirmed"
    case likely = "Likely"
    case possible = "Possible"
    case unknown = "Unknown"

    init(evidence: [RelationshipEvidence]) {
        let affirmative = evidence.filter { $0.isAffirmative }
        if affirmative.isEmpty { self = .unknown }
        else if affirmative.contains(where: { $0.strength == .decisive }) { self = .confirmed }
        else if affirmative.contains(where: { $0.strength == .strong }) { self = .likely }
        else { self = .possible }
    }

    var symbol: String {
        switch self {
        case .confirmed: "checkmark.seal"
        case .likely: "questionmark.circle"
        case .possible: "exclamationmark.circle"
        case .unknown: "circle.dashed"
        }
    }

    var explanation: String {
        switch self {
        case .confirmed:
            "Something only this relationship could have produced was observed directly."
        case .likely:
            "The evidence strongly supports it, but something else could in principle explain it."
        case .possible:
            "A resemblance was observed. That is not on its own a reason to believe it."
        case .unknown:
            "Nothing affirmative was established."
        }
    }

    var rank: Int {
        switch self {
        case .confirmed: 0
        case .likely: 1
        case .possible: 2
        case .unknown: 3
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }

    /// Whether a filter set to this level admits `other`.
    func admits(_ other: RelationshipConfidence) -> Bool { other.rank <= rank }
}

// MARK: - Relationship types

/// What one entity is to another.
///
/// Directed: "the main executable links to Sparkle" and "Sparkle is used by the main
/// executable" are the same edge read from two ends, and only one of them is stored.
/// `inverseLabel` is how the other end reads, which is what the inspector shows when it lists
/// a framework's incoming relationships.
///
/// There is no `reads` and no `writes`, and their absence is the point. App Anatomy observes
/// descriptors, mappings and sockets: attachments, every one of them. A descriptor opened for
/// writing establishes that the process may write, never that it did, and nothing this product
/// reads can close that gap. The two cases were here, produced by nothing, until this step —
/// vocabulary for a claim the product cannot make is an invitation to make it anyway, and a
/// reviewer looking at a new contributor would have found them in the enum and taken them as
/// permission. Adding them back needs an observation that establishes activity, not an
/// argument that they would be convenient.
enum AnatomyRelationshipType: String, Sendable, Codable, CaseIterable {
    case contains = "Contains"
    case embeds = "Embeds"
    case executes = "Executes"
    case linksTo = "Links To"
    case signedBy = "Signed By"
    case certifiedBy = "Certified By"
    case belongsToTeam = "Belongs To Team"
    case hasEntitlement = "Has Entitlement"
    case memberOf = "Member Of"
    /// An observed endpoint is one of the addresses a host answers at.
    ///
    /// Split out of `memberOf`, which it shared with entitlement-group membership until
    /// the two were read as sentences side by side. They are not one relationship. A
    /// component names a group in its signed entitlements, and that is a property of the
    /// bundle; an address resolves to a name during a reading, and that is something
    /// observed at a moment. `isRuntime` is a property of the case rather than of the
    /// edge, so one case could not be both, and the runtime one was presenting as
    /// timeless — no observation time, and `isRuntime: false` in the export.
    case addressOf = "Address Of"
    case declares = "Declares"
    case owns = "Owns"
    case mapsTo = "Maps To"
    case installs = "Installs"
    case runningAs = "Running As"
    case spawned = "Spawned"
    /// A region of the process's address space was observed backed by this filesystem object.
    ///
    /// "Address space" and never "memory", because the two are not the same thing and the
    /// difference is the one this feature is most often misread about: a mapping is an
    /// arrangement with the virtual memory system, not a measure of what is resident. The
    /// mapping pane has said "of address space" since it shipped and this says the same.
    ///
    /// The forward reading is idiomatic rather than exact — a process usually did not perform
    /// the mapping itself, since the kernel maps the main executable and dyld at exec time and
    /// a forked child inherits its parent's address space. It sits with `contains` and
    /// `executes`, which name a relation rather than an act. The reverse reading is the exact
    /// one, and it is the one the evidence states.
    case mapsIntoAddressSpace = "Maps Into Address Space"
    case opens = "Opens"
    case connectsTo = "Connects To"
    case listensOn = "Listens On"
    case relatedTo = "Related To"

    var inverseLabel: String {
        switch self {
        case .contains: "Contained In"
        case .embeds: "Embedded In"
        case .executes: "Executable Of"
        case .linksTo: "Linked From"
        case .signedBy: "Signed"
        case .certifiedBy: "Certifies"
        case .belongsToTeam: "Team Of"
        case .hasEntitlement: "Carried By"
        case .memberOf: "Member"
        case .addressOf: "Address"
        case .declares: "Declared By"
        case .owns: "Owned By"
        case .mapsTo: "Mapped From"
        case .installs: "Installed By"
        case .runningAs: "Running Code Of"
        case .spawned: "Spawned By"
        case .mapsIntoAddressSpace: "Mapped Into"
        case .opens: "Held Open By"
        case .connectsTo: "Connected From"
        case .listensOn: "Listened On By"
        case .relatedTo: "Related To"
        }
    }

    /// The band this relationship belongs to, for the relationship filter.
    enum Group: String, Sendable, CaseIterable {
        case structure = "Structure"
        case code = "Code"
        case security = "Security"
        case capabilities = "Capabilities"
        case privacy = "Privacy"
        case data = "Data"
        case runtime = "Runtime"
    }

    var group: Group {
        switch self {
        case .contains, .embeds, .executes, .installs: .structure
        case .linksTo: .code
        case .signedBy, .certifiedBy, .belongsToTeam: .security
        case .hasEntitlement, .memberOf: .capabilities
        case .declares: .privacy
        case .owns, .mapsTo, .relatedTo: .data
        case .runningAs, .spawned, .opens, .mapsIntoAddressSpace, .connectsTo, .listensOn,
             .addressOf:
            .runtime
        }
    }

    /// Whether the edge describes what is happening now rather than what is on disk.
    ///
    /// Runtime edges come and go; static ones are a property of the snapshot. Keeping the two
    /// apart is what lets the graph be honest about which of its claims will still be true in
    /// a minute.
    var isRuntime: Bool {
        switch self {
        case .runningAs, .spawned, .opens, .mapsIntoAddressSpace, .connectsTo, .listensOn,
             .addressOf:
            true
        default: false
        }
    }

    /// The relationships that carry structure, which is what the collapsed tree walks.
    var isHierarchical: Bool {
        switch self {
        case .contains, .embeds, .executes: true
        default: false
        }
    }
}

// MARK: - Runtime metadata

/// When a runtime edge was observed, and — where the system reports it — since when it has held.
///
/// This replaces a `RelationshipLifetime` that carried `firstSeen`, `lastSeen` and `isActive`,
/// each of which said something the product had not established.
///
/// `isActive` was set to `true` at every construction site, was never extended, and was never
/// set to `false` by anything. It was exported. A consumer reading it was reading a liveness
/// claim backed by nothing, and the honest repair is not to start computing it — App Anatomy
/// takes one sample and has no mechanism that could ever make it false — but to stop making it.
/// An observation says what was there when it was taken; whether it is still there now is a
/// question this product does not answer.
///
/// `firstSeen` meant two different things depending on which edge carried it. On `opens` and on
/// the network edges it was the moment of the reading. On `runningAs` and `spawned` it was the
/// process's start time, which is not when anything was observed — it is a derivation, and a
/// sound one, since a process has run its image since it started. Two meanings in one field is
/// how a reader ends up believing a descriptor was watched from the moment the process began.
/// They are separated here: `observedAt` is always the reading, `heldSince` is the derivation
/// and is absent unless the system actually reports it.
struct RelationshipObservation: Sendable, Equatable, Hashable, Codable {
    /// When the sample that saw this edge was taken. Never a range, never a claim about now.
    var observedAt: Date
    /// When the relationship is derived to have held from, where the system reports a start.
    ///
    /// Absent for anything merely sampled: a descriptor seen at 14:02 was seen at 14:02, and
    /// nothing read says when it was opened.
    var heldSince: Date?

    init(at observedAt: Date, heldSince: Date? = nil) {
        self.observedAt = observedAt
        self.heldSince = heldSince
    }

    /// Folds in another sighting of the same edge.
    ///
    /// The latest reading wins for `observedAt` and the earliest known start wins for
    /// `heldSince`, because more evidence can move a derivation back but never forward.
    mutating func absorb(_ other: RelationshipObservation) {
        observedAt = max(observedAt, other.observedAt)
        heldSince = switch (heldSince, other.heldSince) {
        case let (mine?, theirs?): min(mine, theirs)
        case let (mine?, nil): mine
        case let (nil, theirs?): theirs
        case (nil, nil): nil
        }
    }
}

// MARK: - Relationship

/// One directed, evidence-backed connection between two entities.
struct AnatomyRelationship: Identifiable, Sendable, Equatable, Codable {
    let source: AnatomyEntity.ID
    let target: AnatomyEntity.ID
    let type: AnatomyRelationshipType
    /// Never empty for a relationship in the graph. The builder drops edges that lost all
    /// their evidence rather than presenting a bare assertion.
    var evidence: [RelationshipEvidence]
    /// Present only on runtime edges. Static structure is not observed at a moment; it is read
    /// from a bundle that is the same bundle a minute later.
    var observation: RelationshipObservation?

    /// Distinct per direction and per type, so `contains` and `links_to` between the same two
    /// entities remain two separate answers.
    var id: String { "\(source)\u{2}\(type.rawValue)\u{2}\(target)" }

    init(from source: AnatomyEntity.ID, to target: AnatomyEntity.ID, type: AnatomyRelationshipType,
         evidence: [RelationshipEvidence], observation: RelationshipObservation? = nil) {
        self.source = source
        self.target = target
        self.type = type
        self.evidence = evidence
        self.observation = observation
    }

    /// Derived from the evidence, never stated independently of it.
    var confidence: RelationshipConfidence { .init(evidence: evidence) }

    /// The analyzers that contributed a reason, in the order they first did.
    var provenance: [AnatomyAnalyzer] {
        var result: [AnatomyAnalyzer] = []
        for item in evidence where !result.contains(item.source) { result.append(item.source) }
        return result
    }

    /// Whether at least one reason is an observation of the relationship itself rather than a
    /// resemblance to it.
    var isDirect: Bool { evidence.contains { $0.isAffirmative && $0.kind.isDirect } }

    /// Reasons that argue against the relationship or limit it. Never hidden.
    var caveats: [RelationshipEvidence] { evidence.filter { !$0.isAffirmative } }

    /// Evidence in the order it should be read: what was established, then what was not.
    var orderedEvidence: [RelationshipEvidence] {
        evidence.sorted {
            $0.strength.rank == $1.strength.rank
                ? $0.kind.rawValue < $1.kind.rawValue
                : $0.strength.rank < $1.strength.rank
        }
    }

    /// The strongest single reason, for a one-line summary. The full list is the real answer.
    var reason: String {
        let affirmative = evidence.filter { $0.isAffirmative }
        return (affirmative.min { $0.strength.rank < $1.strength.rank } ?? evidence.first)?.detail ?? ""
    }

    /// How many distinct analyzers back this relationship, which is a more honest summary
    /// than a number between nought and one.
    var evidenceCount: Int { evidence.count { $0.isAffirmative } }

    /// Takes on the reasons another statement of the same edge carries.
    mutating func merge(_ other: AnatomyRelationship) {
        for item in other.evidence where !evidence.contains(item) { evidence.append(item) }
        switch (observation, other.observation) {
        case let (nil, incoming?): observation = incoming
        case (var existing?, let incoming?):
            existing.absorb(incoming)
            observation = existing
        default: break
        }
    }
}
