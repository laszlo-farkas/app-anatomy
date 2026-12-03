import Foundation

// MARK: - Statement

/// One thing the Overview says about an application, with everything needed to justify it and
/// everything needed to leave it.
///
/// This is not a row in a dashboard. It is a claim, and the type is shaped so that a claim
/// cannot be made without its reasons: a statement carries the analyzer that established it,
/// the confidence that analyzer derived, the limitation that has to travel with it, and the
/// pane that proves it. A statement that cannot say why it exists is one this type cannot
/// represent.
///
/// `confidence` is optional on purpose, and the reason is the rule that caused most of the
/// trouble elsewhere in this app: **coverage is not confidence**. "Four of five processes were
/// inspected" is a true and important statement with no confidence at all — it says how much of
/// a population was reached, not how sure anybody is of anything. Forcing a level onto it would
/// be inventing one.
struct OverviewStatement: Identifiable, Sendable {
    /// How much weight the statement carries when the eye first lands on the band.
    ///
    /// Emphasis, never severity. Nothing in App Anatomy's domain supports "this application is
    /// risky", so nothing here can encode it — `notable` means *read this first*, and `absent`
    /// means *there is no answer here and the reason matters*.
    enum Standing: String, Sendable, Equatable {
        case plain, notable, absent
    }

    let id: String
    /// What is being said, in the reader's words.
    let text: String
    /// The measurement, where the statement is one. `nil` for a statement that is a sentence.
    let value: String?
    /// Which inspector established it.
    let source: AnatomyAnalyzer
    /// How firmly, where the domain derived a confidence. `nil` for coverage and for facts the
    /// domain states without one.
    let confidence: Confidence?
    /// The sentence that must be read with the statement for it to stay true. Never dropped,
    /// never collapsed into a footnote.
    let limitation: String?
    /// The pane that proves it. `nil` for a statement that is informational and has no deeper
    /// place to go — inventing a destination would send somebody somewhere that does not
    /// answer them.
    let destination: InspectionDestination?
    let standing: Standing

    init(_ text: String, value: String? = nil, source: AnatomyAnalyzer,
         confidence: Confidence? = nil, limitation: String? = nil,
         destination: InspectionDestination? = nil, standing: Standing = .plain) {
        id = "\(source.rawValue)\u{1}\(text)\u{1}\(value ?? "")"
        self.text = text
        self.value = value
        self.source = source
        self.confidence = confidence
        self.limitation = limitation
        self.destination = destination
        self.standing = standing
    }

    /// How the statement is spoken as one utterance.
    ///
    /// A statement read as five fragments — label, number, source, level, caveat — is a
    /// statement whose limitation can be missed, and the limitation is the part that keeps it
    /// honest. So it is part of the sentence rather than an aside.
    var accessibilityLabel: String {
        var parts = [text]
        if let value { parts.append(value) }
        if let confidence { parts.append(confidence.level.rawValue) }
        if let limitation { parts.append(limitation) }
        return parts.joined(separator: ". ")
    }
}

// MARK: - Band

/// One of the five questions the Overview answers.
struct OverviewBand: Identifiable, Sendable {
    enum Kind: String, Sendable, Equatable, CaseIterable {
        case identity = "Identity"
        case trust = "Trust"
        case reach = "Reach"
        case makeUp = "Make-up"
        case rightNow = "Right now"

        /// What the band is for, in the reader's words rather than the inspector's.
        var question: String {
            switch self {
            case .identity: "What is this?"
            case .trust: "Who made it, and what does macOS say about it?"
            case .reach: "What is it able to get at?"
            case .makeUp: "What is inside it?"
            case .rightNow: "What was observed while inspecting it?"
            }
        }

        var symbol: String {
            switch self {
            case .identity: "app.badge.checkmark"
            case .trust: "signature"
            case .reach: "hand.raised"
            case .makeUp: "shippingbox"
            case .rightNow: "bolt"
            }
        }
    }

    let id: String
    let kind: Kind
    let statements: [OverviewStatement]
    /// Present when the band has no subject at all — an application that is not running, a
    /// bundle that could not be read.
    ///
    /// This is what makes `Processes: 0` impossible to express. A band with an absence carries
    /// a sentence in place of its statements, so nothing can render a measurement of nothing.
    let absence: Absence?

    init(_ kind: Kind, statements: [OverviewStatement] = [], absence: Absence? = nil) {
        id = kind.rawValue
        self.kind = kind
        self.statements = statements
        self.absence = absence
    }

    var isEmpty: Bool { statements.isEmpty && absence == nil }
}

// MARK: - Overview

/// An application described in five answers, from what it is to what it was seen doing.
///
/// Composed from readings the inspectors already took. It runs no inspection of its own: every
/// value here was established somewhere else and is carried with the analyzer that established
/// it, so the Overview can always be asked "how do you know that" and always has an answer.
///
/// The band order is not cosmetic. It runs from what is certain and static towards what is
/// sampled and volatile — identity and trust do not change while you read them, and everything
/// under `rightNow` is a window with coverage attached.
struct ApplicationOverview: Sendable {
    let name: String
    let identifier: String?
    let version: String?
    let path: String
    let bands: [OverviewBand]

    var populatedBands: [OverviewBand] { bands.filter { !$0.isEmpty } }

    func band(_ kind: OverviewBand.Kind) -> OverviewBand? {
        bands.first { $0.kind == kind }
    }

    /// Every statement, for a caller that wants to audit what the Overview is claiming.
    var statements: [OverviewStatement] { bands.flatMap(\.statements) }
}

// MARK: - Where a statement leads, in the reader's words

extension InspectionDestination {
    /// How the Overview offers the pane that proves a statement.
    ///
    /// `title` names the inspector, which is the right thing for a title bar and the wrong thing
    /// on a summary: a reader who has not yet learned this app's furniture reads "Component
    /// Explorer" as a place they would have to understand first. These say what they will get
    /// instead of what the pane is called, and nothing is renamed — the destination, the section
    /// and the panes all keep their own names.
    var invitation: String {
        switch self {
        case .bundle: "View bundle details"
        case .contents: "Browse bundle contents"
        case .components: "Explore components"
        case .anatomy: "View how it fits together"
        case .security: "View signature details"
        case .privacy: "Inspect privacy access"
        case .entitlements: "View entitlements"
        case .network: "View network activity"
        case .live: "View live activity"
        case .files: "View open files"
        case .uninstall: "Find related files"
        }
    }
}
