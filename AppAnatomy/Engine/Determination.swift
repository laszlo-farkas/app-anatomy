import Foundation

// MARK: - Remediation

/// Something the reader can actually do to turn an absence into an answer.
///
/// Only ever attached where it is true. A restriction nobody can lift — `~/Library/Cookies`, which
/// no process may read whatever permissions it holds — carries no remediation, and an interface
/// that offered a button there would be teaching people to ignore the buttons that work.
struct Remediation: Sendable, Equatable, Hashable, Codable {
    /// What the reader would be doing, in their words.
    let title: String
    /// Why it would help, and what it would not fix.
    let detail: String
    /// Where macOS would take them, when there is such a place.
    let settingsURL: URL?

    init(title: String, detail: String, settingsURL: URL? = nil) {
        self.title = title
        self.detail = detail
        self.settingsURL = settingsURL
    }
}

// MARK: - Absence

/// Why there is no answer.
///
/// The cases are kept apart because they differ in the only way that matters to a reader: who,
/// if anybody, can do something about it. An access restriction may be the reader's to lift; a
/// missing platform interface is nobody's; a question that does not apply to this artefact was
/// never going to have an answer; and something another inspector owns is not missing at all.
/// Collapsing these into one "not available" would throw away exactly the distinction that makes
/// the difference between a useful notice and noise.
///
/// Every case explains itself. `explanation` is a central sentence for the reason plus whatever
/// the caller adds, so an absence can never reach the interface as a bare word, and two panes
/// cannot word the same absence differently. A `because:` therefore *continues* the reason's own
/// sentence rather than restating it: the framing already says that macOS publishes no supported
/// way to read this, and the caller's job is to say which reading, not to say it again.
enum Absence: Sendable, Equatable, Hashable {
    /// Looked, and the evidence does not decide. Not a catch-all: where the reason is known,
    /// the specific case says it.
    case unknown(because: String)
    /// The read itself failed — a corrupt file, a parse that gave up. Distinct from a refusal.
    case unreadable(because: String)
    /// macOS would answer, and will not answer *us*. `remedy` is present only when the reader
    /// can lift the restriction.
    case accessRestricted(because: String, remedy: Remediation? = nil)
    /// The platform publishes no supported way to know. Nobody can act on this.
    case unavailable(because: String)
    /// The question does not apply to this artefact at all — Mach-O slices of a shell script.
    case notApplicable(because: String)
    /// App Anatomy could read this and does not yet. An honest admission, not a platform limit.
    case notImplemented(because: String)
    /// Nothing is watching, so nothing follows from the silence in either direction.
    case notMonitored(because: String)
    /// Another inspector owns this question. Not missing — elsewhere.
    case availableElsewhere(InspectionDestination)

    /// The flat vocabulary, for display grouping and for export. One word per reason, and the
    /// same word wherever the reason appears.
    enum Reason: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
        case unknown = "Unknown"
        case unreadable = "Unable to Read"
        case accessRestricted = "Access Restricted"
        case unavailable = "Unavailable"
        case notApplicable = "Not Applicable"
        case notImplemented = "Not Implemented"
        case notMonitored = "Not Monitored"
        case availableElsewhere = "Available Elsewhere"

        /// The sentence every absence of this kind begins with, written once.
        var framing: String {
            switch self {
            case .unknown:
                "This could not be established."
            case .unreadable:
                "This could not be read."
            case .accessRestricted:
                "App Anatomy is not permitted to read this."
            case .unavailable:
                "macOS publishes no supported way to read this."
            case .notApplicable:
                "This does not apply here."
            case .notImplemented:
                "App Anatomy does not read this yet."
            case .notMonitored:
                "Nothing is watching this, so nothing follows from its silence."
            case .availableElsewhere:
                "Another inspector answers this."
            }
        }

        var symbol: String {
            switch self {
            case .unknown: "questionmark.circle"
            case .unreadable: "exclamationmark.triangle"
            case .accessRestricted: "lock"
            case .unavailable: "minus.circle"
            case .notApplicable: "slash.circle"
            case .notImplemented: "hammer"
            case .notMonitored: "eye.slash"
            case .availableElsewhere: "arrow.up.forward.square"
            }
        }

        /// Whether the absence could in principle become an answer on this Mac. Used for
        /// counting what is worth chasing, never for a badge.
        var isResolvable: Bool {
            switch self {
            case .accessRestricted, .notMonitored, .notImplemented, .availableElsewhere: true
            case .unknown, .unreadable, .unavailable, .notApplicable: false
            }
        }
    }

    var reason: Reason {
        switch self {
        case .unknown: .unknown
        case .unreadable: .unreadable
        case .accessRestricted: .accessRestricted
        case .unavailable: .unavailable
        case .notApplicable: .notApplicable
        case .notImplemented: .notImplemented
        case .notMonitored: .notMonitored
        case .availableElsewhere: .availableElsewhere
        }
    }

    /// The caller's own words, where they added any.
    var detail: String {
        switch self {
        case let .unknown(because), let .unreadable(because), let .unavailable(because),
             let .notApplicable(because), let .notImplemented(because), let .notMonitored(because):
            because
        case let .accessRestricted(because, _):
            because
        case let .availableElsewhere(destination):
            "It is shown in the \(destination.title)."
        }
    }

    /// Never empty, by construction: the reason's own sentence, with the specifics after it.
    var explanation: String {
        let detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? reason.framing : "\(reason.framing) \(detail)"
    }

    /// What the reader could do about it, and nothing where they can do nothing.
    var remediation: Remediation? {
        guard case let .accessRestricted(_, remedy) = self else { return nil }
        return remedy
    }

    /// Where the answer lives, when it lives somewhere.
    var destination: InspectionDestination? {
        guard case let .availableElsewhere(destination) = self else { return nil }
        return destination
    }

    /// What to show as the value itself: a short phrase, not a sentence.
    var label: String {
        guard case let .availableElsewhere(destination) = self else { return reason.rawValue }
        return "In \(destination.title)"
    }
}

// MARK: - Determination

/// One reading: either an answer with the evidence behind it, or the reason there is none.
///
/// This type exists to make a particular bug impossible to write. An inspector that returns `0`
/// for a measurement it could not take, `false` for a flag it never read, or `[]` for a list it
/// was refused, is stating something it does not know — and every one of those has looked exactly
/// like a real answer at some point in this app's history. A `Determination` has no default and
/// no empty state: either something is known, and then the confidence behind it came from
/// evidence, or it is absent, and then it says why.
///
///     known(0, confidence)   // measured, and the answer is zero
///     absent(.unavailable)   // not measured, and here is why
///
/// The two are different in the domain, different in the interface and different in an export,
/// and nothing in this type lets them be folded together.
enum Determination<Value: Sendable>: Sendable {
    case known(Value, Confidence)
    case absent(Absence)

    /// A reading the inspector made itself, with the observation recorded as its evidence.
    static func observed(_ value: Value, by source: AnatomyAnalyzer, detail: String,
                         raw: String? = nil) -> Determination {
        .known(value, .observed(detail, by: source, value: raw))
    }

    var value: Value? {
        guard case let .known(value, _) = self else { return nil }
        return value
    }

    var confidence: Confidence? {
        guard case let .known(_, confidence) = self else { return nil }
        return confidence
    }

    var absence: Absence? {
        guard case let .absent(absence) = self else { return nil }
        return absence
    }

    var isKnown: Bool { value != nil }

    /// The evidence behind the answer, which is empty exactly when there is no answer.
    var evidence: [EvidenceRecord] { confidence?.evidence ?? [] }

    /// Why there is no answer, or `nil` when there is one. Never a bare word.
    var explanation: String? { absence?.explanation }

    /// The answer transformed, keeping the confidence or the absence exactly as it was.
    func map<Other: Sendable>(_ transform: (Value) -> Other) -> Determination<Other> {
        switch self {
        case let .known(value, confidence): .known(transform(value), confidence)
        case let .absent(absence): .absent(absence)
        }
    }

    /// The answer, or a stand-in for display *only*. Deliberately explicit at the call site, so
    /// a default can never creep in silently the way `?? 0` does.
    func valueOr(_ fallback: Value) -> Value { value ?? fallback }
}

extension Determination: Equatable where Value: Equatable {}
extension Determination: Hashable where Value: Hashable {}

// MARK: - Export

/// The written-down shape, which keeps known-zero and absent apart in a document too.
///
///     {"status": "known", "value": 0, "confidence": "Confirmed"}
///     {"status": "Unavailable", "reason": "macOS publishes no supported way …"}
///
/// A reader of the JSON therefore cannot mistake one for the other either, which is the whole
/// point of carrying the distinction this far.
extension Determination: Codable where Value: Codable {
    private enum CodingKeys: String, CodingKey {
        case status, value, confidence, evidence, reason, destination, remediation
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .known(value, confidence):
            try container.encode("known", forKey: .status)
            try container.encode(value, forKey: .value)
            try container.encode(confidence.level, forKey: .confidence)
            if !confidence.evidence.isEmpty {
                try container.encode(confidence.evidence, forKey: .evidence)
            }
        case let .absent(absence):
            try container.encode(absence.reason, forKey: .status)
            try container.encode(absence.explanation, forKey: .reason)
            try container.encodeIfPresent(absence.destination, forKey: .destination)
            try container.encodeIfPresent(absence.remediation, forKey: .remediation)
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let status = try container.decode(String.self, forKey: .status)
        if status == "known" {
            let value = try container.decode(Value.self, forKey: .value)
            let level = try container.decode(Confidence.Level.self, forKey: .confidence)
            let evidence = try container.decodeIfPresent([EvidenceRecord].self, forKey: .evidence) ?? []
            self = .known(value, Confidence(restoring: level, evidence: evidence))
            return
        }
        let reason = Absence.Reason(rawValue: status) ?? .unknown
        let explanation = try container.decodeIfPresent(String.self, forKey: .reason) ?? ""
        let destination = try container.decodeIfPresent(InspectionDestination.self, forKey: .destination)
        let remediation = try container.decodeIfPresent(Remediation.self, forKey: .remediation)
        switch reason {
        case .unknown: self = .absent(.unknown(because: explanation))
        case .unreadable: self = .absent(.unreadable(because: explanation))
        case .accessRestricted: self = .absent(.accessRestricted(because: explanation, remedy: remediation))
        case .unavailable: self = .absent(.unavailable(because: explanation))
        case .notApplicable: self = .absent(.notApplicable(because: explanation))
        case .notImplemented: self = .absent(.notImplemented(because: explanation))
        case .notMonitored: self = .absent(.notMonitored(because: explanation))
        case .availableElsewhere:
            self = .absent(.availableElsewhere(destination ?? .anatomy))
        }
    }
}
