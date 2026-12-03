import Foundation

// MARK: - Evidence

/// One reason to believe something, in the shape every inspector can use.
///
/// App Anatomy already had this idea twice — `RelationshipEvidence` for the graph and `Evidence`
/// for the uninstall scan — written separately and already drifting apart. This is the shared
/// one they fold into. It is deliberately not about relationships, or about files, or about any
/// one inspector: it is the general shape of *a reason*, and the specifics live in `kind` and
/// `origin`, which are open rather than enumerated so a new inspector needs no case added here.
///
/// The transitional name is on purpose. `Evidence` is still taken by the uninstall model; when
/// that folds in, this takes the plain name and the two old types become typealiases and then
/// disappear. Renaming fifty call sites today would be the big-bang refactor this migration is
/// explicitly avoiding.
/// Which way a piece of evidence points.
///
/// Separate from how much it carries, because they are different questions and the old model
/// answered them with one word. "Signed by a different team" was recorded as a `caveat`, which
/// says it argues against the conclusion but not how strongly — and a different team is *decisive*
/// evidence against expected ownership, not a footnote. Polarity and strength being orthogonal is
/// what lets that be said.
enum EvidencePolarity: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// Argues for the claim.
    case supports = "Supports"
    /// Argues against it. Never raises confidence, and is never hidden.
    case contradicts = "Contradicts"
    /// Neither: something that qualifies or limits the claim without arguing either way, such
    /// as a resource that may be shared with other applications.
    case context = "Context"

    var symbol: String {
        switch self {
        case .supports: "checkmark"
        case .contradicts: "xmark"
        case .context: "info"
        }
    }
}

/// One reason to believe something, in the shape every inspector uses.
///
/// App Anatomy had this idea twice — `RelationshipEvidence` for the graph and `Evidence` for the
/// uninstall scan — written separately and already drifting. This is the one they became. It is
/// deliberately about none of them in particular: `kind` and `origin` carry the specifics, and
/// each inspector keeps its own vocabulary of kinds, because a Mach-O load command and a launchd
/// job are not one idea wearing two hats.
///
/// Four axes, kept apart because they answer different questions:
///
/// - `kind` — what sort of observation this is.
/// - `source` — which analyzer made it. `origin` — how it was made.
/// - `strength` — how much it can carry on its own.
/// - `polarity` — which way it points.
///
/// The transitional name is on purpose: `Evidence` and `RelationshipEvidence` are aliases of this
/// type while their call sites still spell the old names, and it takes the plain name when they
/// are gone.
struct EvidenceRecord: Identifiable, Sendable, Equatable, Hashable, Codable {
    /// What kind of observation was made.
    ///
    /// An open vocabulary rather than an enum, so a new inspector needs no case added to a shared
    /// file by somebody whose change has nothing to do with the rest of it.
    struct Kind: Sendable, Equatable, Hashable, Codable, ExpressibleByStringLiteral,
                 CustomStringConvertible, RawRepresentable {
        let rawValue: String

        init(rawValue: String) { self.rawValue = rawValue }
        init(_ rawValue: String) { self.rawValue = rawValue }
        init(stringLiteral value: String) { self.rawValue = value }
        init(_ kind: RelationshipEvidenceKind) { self.rawValue = kind.rawValue }
        init(_ kind: UninstallEvidenceKind) { self.rawValue = kind.rawValue }

        var description: String { rawValue }

        /// Comparison against a vocabulary, so `$0.kind == .machODependency` keeps reading the
        /// way it did. Where a case name exists in both vocabularies the call site names the one
        /// it means, because the two are different claims and guessing would be worse.
        static func == (lhs: Self, rhs: RelationshipEvidenceKind) -> Bool { lhs.rawValue == rhs.rawValue }
        static func != (lhs: Self, rhs: RelationshipEvidenceKind) -> Bool { lhs.rawValue != rhs.rawValue }
        static func == (lhs: Self, rhs: UninstallEvidenceKind) -> Bool { lhs.rawValue == rhs.rawValue }
        static func != (lhs: Self, rhs: UninstallEvidenceKind) -> Bool { lhs.rawValue != rhs.rawValue }

        /// Kinds that are not specific to any one inspector.
        static let measurement: Kind = "Measured directly"
        static let systemReport: Kind = "Reported by the system"
        static let declaration: Kind = "Declared by the application"

        /// Whether the observation is of the thing itself, or of a resemblance to it.
        ///
        /// Read from the vocabularies rather than restated, so a kind cannot be direct in its own
        /// enum and inferred here.
        var isDirect: Bool { !Self.inferred.contains(rawValue) }

        private static let inferred: Set<String> = Set(
            RelationshipEvidenceKind.allCases.filter { !$0.isDirect }.map(\.rawValue)
                + [UninstallEvidenceKind.nameResemblance.rawValue,
                   UninstallEvidenceKind.bundleIdentifierNamespace.rawValue,
                   UninstallEvidenceKind.identifierTail.rawValue,
                   UninstallEvidenceKind.applicationName.rawValue,
                   UninstallEvidenceKind.teamIdentifierMatch.rawValue,
                   UninstallEvidenceKind.vendorFolder.rawValue])
    }

    let kind: Kind
    /// Which inspector made the observation.
    let source: AnatomyAnalyzer
    /// How it was made: the file read, the table walked. Provenance a reader can go and check.
    let origin: EvidenceOrigin?
    /// The observation in the reader's words. Always populated.
    let detail: String
    /// The raw fact behind it — a path, an identifier, a number — where quoting it adds
    /// something the sentence cannot.
    let value: String?
    let strength: EvidenceStrength
    let polarity: EvidencePolarity

    init(_ kind: Kind, from source: AnatomyAnalyzer, detail: String, value: String? = nil,
         strength: EvidenceStrength, polarity: EvidencePolarity = .supports,
         origin: EvidenceOrigin? = nil) {
        self.kind = kind
        self.source = source
        self.origin = origin
        self.detail = detail
        self.value = value
        self.strength = strength
        self.polarity = polarity
    }

    /// The graph's shape, unchanged for its call sites.
    init(_ kind: RelationshipEvidenceKind, from source: AnatomyAnalyzer, detail: String,
         value: String? = nil, strength: EvidenceStrength,
         polarity: EvidencePolarity = .supports) {
        self.init(Kind(kind), from: source, detail: detail, value: value, strength: strength,
                  polarity: polarity)
    }

    /// The uninstall scan's shape. Its old `source:` — file name, folder contents, property list
    /// — was never the analyzer but the *provenance*, and is now named as such.
    init(kind: UninstallEvidenceKind, description: String, weight: EvidenceStrength,
         origin: EvidenceOrigin, polarity: EvidencePolarity = .supports) {
        self.init(Kind(kind), from: .uninstall, detail: description, strength: weight,
                  polarity: polarity, origin: origin)
    }

    var id: String { "\(kind.rawValue)\u{1}\(detail)\u{1}\(value ?? "")" }

    /// The fact this evidence is about, independent of who phrased it or who found it.
    ///
    /// Two analyzers finding the same executable path have corroborated one fact, not produced
    /// two. The derivation takes the strongest piece rather than counting, so duplicates could
    /// never inflate a confidence — but they can pad a list the reader is asked to weigh, and a
    /// reason shown three times reads as three reasons.
    var factIdentity: String { "\(kind.rawValue)\u{1}\(value ?? detail)" }

    /// Whether this argues *for* the claim. Only supporting evidence can raise a confidence.
    var isAffirmative: Bool { polarity == .supports }

    // MARK: Compatibility
    //
    // The old names, kept while their call sites are migrated one inspector at a time.

    /// The uninstall scan's name for the strength.
    var weight: EvidenceStrength { strength }
    /// The uninstall scan's name for the sentence.
    var description: String { detail }

    /// The whole record as one sentence, for anything that has to speak it rather than draw it.
    ///
    /// Every evidence list in the product draws the same three things — the reason, the value it
    /// turned on, and the provenance line — with the polarity carried by a symbol beside them.
    /// That symbol is decorative and correctly hidden from assistive technology, which left the
    /// one axis that can reverse the meaning of a reason unreadable: a record that *argues
    /// against* a claim sounded exactly like one that argues for it. So polarity leads here, and
    /// only when it is not the ordinary supporting case, because prefixing every affirmative
    /// reason with "supports" would bury the two that are not.
    ///
    /// Written once, on the record, because there are two evidence lists and they must not drift
    /// into describing one observation two ways.
    var spokenDescription: String {
        var parts: [String] = []
        switch polarity {
        case .supports: break
        case .contradicts: parts.append("Argues against this")
        case .context: parts.append("Qualifies this")
        }
        parts.append(detail)
        // Only when the sentence does not already carry it. The visible row shows the value on
        // its own line because a reader's eye can skip it; spoken, a bare number after a
        // sentence that already contained it is noise.
        if let value, !detail.contains(value) { parts.append(value) }
        parts.append("\(kind.rawValue), \(strength.rawValue.lowercased()) on its own")
        if let origin { parts.append("from \(origin.rawValue.lowercased())") }
        return parts
            .map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
            .joined(separator: ". ") + "."
    }
}

/// The graph's evidence and the uninstall scan's evidence are the same type now. The names
/// survive until their call sites are rewritten, which is a rename rather than a migration and
/// is not worth doing in the same change as the consolidation.
typealias RelationshipEvidence = EvidenceRecord
typealias Evidence = EvidenceRecord

// MARK: - Confidence

/// How sure we are of something we do know.
///
/// There is no way to write this down by hand. The only initialiser derives it from evidence and
/// fails when there is none worth the name, so "Confirmed" cannot be asserted next to reasoning
/// that does not support it — the label and the argument cannot drift apart because the label is
/// made out of the argument.
///
/// Note what is *not* here: `unknown`. An unknown is not a weak kind of knowledge, it is the
/// absence of knowledge, and it belongs to `Absence` where it has to say why. That separation is
/// the whole reason this type and `Determination` exist.
struct Confidence: Sendable, Equatable, Hashable, Codable {
    enum Level: String, Sendable, Equatable, Hashable, Codable, CaseIterable, Comparable {
        /// Something only this conclusion could have produced was observed directly.
        case confirmed = "Confirmed"
        /// Strong, but something else could in principle explain it.
        case likely = "Likely"
        /// A resemblance was observed. Not on its own a reason to believe it.
        case possible = "Possible"

        var rank: Int {
            switch self {
            case .confirmed: 0
            case .likely: 1
            case .possible: 2
            }
        }

        var symbol: String {
            switch self {
            case .confirmed: "checkmark.seal"
            case .likely: "questionmark.circle"
            case .possible: "exclamationmark.circle"
            }
        }

        var explanation: String {
            switch self {
            case .confirmed: "Something only this could have produced was observed directly."
            case .likely: "The evidence strongly supports it, but something else could in principle explain it."
            case .possible: "A resemblance was observed. That is not on its own a reason to believe it."
            }
        }

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
    }

    let level: Level
    let evidence: [EvidenceRecord]

    /// The only way to state a confidence: derive it.
    ///
    /// Returns `nil` when nothing affirmative was gathered, and that `nil` is the point — a
    /// caller with no evidence cannot produce a `known` reading at all and has to say which
    /// `Absence` it is instead.
    init?(evidence: [EvidenceRecord]) {
        let gathered = Self.deduplicated(evidence)
        // Only evidence that argues *for* the claim can raise a confidence. A contradiction
        // never does, and neither does context — both are kept and shown, and neither is
        // silently counted as support.
        let affirmative = gathered.filter(\.isAffirmative)
        guard !affirmative.isEmpty else { return nil }
        if affirmative.contains(where: { $0.strength == .decisive }) { level = .confirmed }
        else if affirmative.contains(where: { $0.strength == .strong }) { level = .likely }
        else { level = .possible }
        self.evidence = gathered
    }

    /// The same fact observed twice is one reason, not two.
    ///
    /// Two analyzers can reach the same conclusion honestly — the bundle inspector and the live
    /// session both find the same executable path — and that is corroboration rather than extra
    /// weight. The derivation takes the strongest piece rather than counting, so a duplicate
    /// could not inflate a level anyway; what it can do is pad a list the reader is being asked
    /// to weigh, and a reason shown three times reads as three reasons. Deterministic: the first
    /// observation of a fact is the one kept, so the same input always yields the same list.
    static func deduplicated(_ evidence: [EvidenceRecord]) -> [EvidenceRecord] {
        var seen: Set<String> = []
        return evidence.filter { seen.insert($0.factIdentity).inserted }
    }

    /// A reading the inspector took itself, with the taking of it as the evidence.
    ///
    /// Measuring a bundle's size or reading a socket's peer is decisive evidence of its own
    /// value, and demanding a hand-written justification for it would push callers towards the
    /// shortcut this type exists to close off.
    static func observed(_ detail: String, by source: AnatomyAnalyzer, kind: EvidenceRecord.Kind = .measurement,
                         value: String? = nil, origin: EvidenceOrigin? = nil) -> Confidence {
        Confidence(level: .confirmed, evidence: [
            EvidenceRecord(kind, from: source, detail: detail, value: value,
                           strength: .decisive, polarity: .supports, origin: origin),
        ])
    }

    /// Restores what a document already said, for decoding only.
    ///
    /// Not a way to assert a confidence: it re-reads one that was derived when the document was
    /// written, which is a different act from claiming one now.
    init(restoring level: Level, evidence: [EvidenceRecord]) {
        self.level = level
        self.evidence = evidence
    }

    private init(level: Level, evidence: [EvidenceRecord]) {
        self.level = level
        self.evidence = evidence
    }

    var supporting: [EvidenceRecord] { evidence.filter { $0.polarity == .supports } }

    /// Observations that argue the other way. A decisive contradiction is *strong* evidence, not
    /// weak evidence — it simply points at the opposite conclusion.
    var contradictions: [EvidenceRecord] { evidence.filter { $0.polarity == .contradicts } }

    /// Observations that qualify the claim without arguing either way.
    var context: [EvidenceRecord] { evidence.filter { $0.polarity == .context } }

    /// Everything that is not support, which is what a reader is shown after the argument.
    var caveats: [EvidenceRecord] { evidence.filter { !$0.isAffirmative } }

    /// Whether the evidence argues both ways at once.
    ///
    /// A property of the *evidence*, not a fourth confidence level. Support and contradiction can
    /// both be true — a component physically inside the bundle and signed by another vendor is
    /// both, and neither observation is wrong — so the derivation does not quietly split the
    /// difference into a number. The conflict is surfaced and stays visible instead.
    var hasConflict: Bool { !supporting.isEmpty && !contradictions.isEmpty }

    /// The strongest thing arguing the other way, for an interface that wants to lead with it.
    var strongestContradiction: EvidenceRecord? {
        contradictions.min { $0.strength.rank < $1.strength.rank }
    }
}

// MARK: - Adapters
//
// The graph and the uninstall scan keep their own confidence vocabularies while their panes
// migrate. They read the same records now, so these are conversions of a *label*, not of a model,
// and the tests assert that all three derivations agree on the same evidence.

extension Confidence {
    /// The graph's vocabulary, which carries `unknown` as a fourth case because its edges exist
    /// before it is known whether anything supports them.
    var relationship: RelationshipConfidence {
        switch level {
        case .confirmed: .confirmed
        case .likely: .likely
        case .possible: .possible
        }
    }

    /// The uninstall scan's vocabulary, which has no `unknown` because a finding with nothing
    /// behind it is never created.
    var relatedFile: RelatedFile.Confidence {
        switch level {
        case .confirmed: .confirmed
        case .likely: .likely
        case .possible: .possible
        }
    }
}

extension RelationshipConfidence {
    /// A derived confidence read back into the graph's vocabulary. Nothing derived means
    /// `unknown`, which is what the graph already says in that case.
    init(_ confidence: Confidence?) {
        self = confidence?.relationship ?? .unknown
    }
}
