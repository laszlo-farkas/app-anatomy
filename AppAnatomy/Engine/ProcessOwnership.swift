import Foundation

// MARK: - Classification

/// What a running process *is* to the application it belongs to.
///
/// The label is decided by where the executable sits and what the application itself declares,
/// never by what the process is called. "Example Helper" is a name anyone can choose; being the
/// executable of a bundle inside `Contents/XPCServices` is a fact about this application.
enum ProcessClassification: String, Sendable, Codable, CaseIterable {
    case main = "Main Process"
    case helper = "Helper Process"
    case xpcService = "XPC Service"
    case appExtension = "App Extension"
    case plugin = "Plug-in Process"
    case updater = "Updater"
    case loginItem = "Login Item"
    case privilegedHelper = "Privileged Helper"
    case backgroundService = "Background Service"
    case child = "Child Process"
    case external = "External Process"
    case unknown = "Unknown Related Process"

    var symbol: String {
        switch self {
        case .main: "macwindow"
        case .helper: "terminal"
        case .xpcService: "point.3.connected.trianglepath.dotted"
        case .appExtension: "puzzlepiece.extension"
        case .plugin: "puzzlepiece"
        case .updater: "arrow.down.circle"
        case .loginItem: "arrow.right.circle"
        case .privilegedHelper: "lock.shield"
        case .backgroundService: "gearshape.2"
        case .child: "arrow.turn.down.right"
        case .external: "arrow.up.forward.square"
        case .unknown: "questionmark.circle"
        }
    }

    /// Display order: the application first, then what it ships, then what it merely reaches.
    var rank: Int {
        switch self {
        case .main: 0
        case .helper: 1
        case .xpcService: 2
        case .appExtension: 3
        case .plugin: 4
        case .updater: 5
        case .loginItem: 6
        case .privilegedHelper: 7
        case .backgroundService: 8
        case .child: 9
        case .external: 10
        case .unknown: 11
        }
    }

    /// Whether the process keeps running with no main application process, which is what the
    /// "I closed the app and something is still going" summary counts.
    var isBackgroundComponent: Bool {
        switch self {
        case .updater, .loginItem, .privilegedHelper, .backgroundService: true
        default: false
        }
    }

    /// The anatomy entity type the executable of such a process belongs to, where the
    /// classification implies one. Used to describe an external component the bundle scan
    /// never saw, so the graph does not call a privileged helper simply an executable.
    var entityType: AnatomyEntityType {
        switch self {
        case .xpcService: .xpcService
        case .appExtension: .appExtension
        case .plugin: .plugin
        case .loginItem: .loginItem
        case .privilegedHelper: .privilegedHelper
        default: .executable
        }
    }

    /// Classifies by position inside the bundle: the structure macOS defines, not the name.
    ///
    /// `component` is the executable's path relative to the bundle. The main executable is the
    /// one `Info.plist` declares; without that declaration nothing may be called the main
    /// process, because then the label would be a guess about the most important process in
    /// the application.
    static func inBundle(component: String, executableName: String?) -> ProcessClassification {
        if let executableName, component == "Contents/MacOS/\(executableName)" { return .main }
        if component.contains("XPCServices/") { return .xpcService }
        if component.contains(".appex/") { return .appExtension }
        if component.contains("LoginItems/") { return .loginItem }
        if component.contains("PlugIns/") { return .plugin }
        if isUpdaterName((component as NSString).lastPathComponent) { return .updater }
        if component.contains(".app/") || component.contains("/Helpers/") { return .helper }
        if component.hasPrefix("Contents/MacOS/") { return .helper }
        return .unknown
    }

    /// Classifies a process running from outside the bundle, from where it lives, what the
    /// application declared about it, and who its parent is.
    ///
    /// `isApplicationItself` is set only when the signature identified the process as this
    /// application — an identifier nobody else can sign under — *and* it is running the
    /// executable the bundle declares. Both, because the same discipline applies here as in
    /// `inBundle(component:executableName:)`: without the declaration the label would be a guess
    /// about which process matters most. An application running from a copy of its own code is
    /// still that application, and calling it a background service because launchd started it
    /// would be the location deciding what the signature already settled.
    static func outsideBundle(executableURL: URL, declaredKind: ApplicationIdentity.Component.Kind?,
                              parentIsMember: Bool, parentIsLaunchd: Bool,
                              isApplicationItself: Bool = false) -> ProcessClassification {
        if isApplicationItself { return .main }
        let path = executableURL.path
        if path.hasPrefix("/Library/PrivilegedHelperTools/") { return .privilegedHelper }
        // A component's kind is settled by the bundle it runs from even when that bundle is
        // somebody else's: an extension hosted by another application is still an extension,
        // and calling it a background service because launchd started it would say less.
        if path.contains(".appex/") { return .appExtension }
        if path.contains(".xpc/") { return .xpcService }
        switch declaredKind {
        case .privilegedHelper: return .privilegedHelper
        case .loginItem: return .loginItem
        case .xpcService: return .xpcService
        case .appExtension: return .appExtension
        case .launchdJob: return .backgroundService
        case .helper, .none: break
        }
        if isUpdaterName(executableURL.lastPathComponent) { return .updater }
        if parentIsLaunchd { return .backgroundService }
        if parentIsMember { return .child }
        return .external
    }

    /// Whether a name follows the convention updaters are written with.
    ///
    /// This is a convention, not a declaration, which is why it only ever decides a *label*.
    /// Nothing about whether the process belongs to the application rests on it.
    static func isUpdaterName(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return ["update", "updater", "autoupdate", "sparkle", "sparkle-cli", "installer"]
            .contains { lowered.contains($0) }
    }
}

// MARK: - Ownership

/// Why App Anatomy believes a process belongs to an application.
///
/// The question §15 of the brief asks — "why is this process related?" — has to be answerable
/// for every row, or the list is just a filtered Activity Monitor with a stronger claim than it
/// can back. So the claim and its reasons travel together, and the confidence is *derived* from
/// the evidence rather than written next to it, which is what keeps the label and the reasoning
/// from drifting apart.
///
/// Two temptations are refused here deliberately:
///
/// - **A shared Team ID is not ownership.** One vendor signs every application it ships with
///   the same team identifier, so "same team" places a process with the *vendor*, never with
///   this app. It is supporting evidence and can never on its own produce more than `possible`.
/// - **A parent is not an owner.** A process started by `launchd` has `launchd` as its parent
///   and may still belong to the application; a process spawned by the app may be `/bin/sh`
///   running somebody else's script. Parentage is recorded as what it is — a spawning — and
///   the ownership claim is graded separately.
struct ProcessOwnership: Sendable, Equatable {
    /// A short phrase for the relationship, shown as the heading of the evidence list.
    let summary: String
    let evidence: [RelationshipEvidence]

    init(summary: String, evidence: [RelationshipEvidence]) {
        self.summary = summary
        self.evidence = evidence
    }

    /// Derived, never assigned: `confirmed` needs a decisive observation.
    var confidence: RelationshipConfidence { RelationshipConfidence(evidence: evidence) }

    /// Supporting reasons first, then whatever qualifies or contradicts them, each in
    /// strength order. Direction is the outer sort because a reader wants the argument before
    /// its objections, not a decisive objection buried among weak support.
    var orderedEvidence: [RelationshipEvidence] {
        evidence.sorted {
            $0.isAffirmative == $1.isAffirmative
                ? $0.strength.rank < $1.strength.rank
                : $0.isAffirmative
        }
    }

    /// For a process claimed by nothing at all, which the resolver never returns but the model
    /// has to be able to express.
    static let unexplained = ProcessOwnership(summary: "Unexplained", evidence: [])

    static func embedded(component: String, bundleName: String,
                         classification: ProcessClassification) -> ProcessOwnership {
        ProcessOwnership(
            summary: classification == .main ? "Main Executable" : "Embedded \(classification.rawValue)",
            evidence: [RelationshipEvidence(
                .physicalContainment, from: .runtime,
                detail: "Its executable is \(component), inside \(bundleName). A process running a file inside the bundle is running this application's code.",
                value: component, strength: .decisive)])
    }
}

// MARK: - Resolver

/// Decides which of the running processes belong to one application, and why.
///
/// The order of the work is the order of the argument. Everything running from inside the
/// bundle is settled first, by path, because that is the one thing nothing else can explain.
/// Only then are the processes *outside* the bundle examined, and only those with a reason to
/// be examined at all: a child of something already claimed, a file in a location this kind of
/// component is installed into, or a name that matches something the application declares. That
/// restraint is not only about honesty — reading a code signature costs real time, and doing it
/// for six hundred processes every two seconds would make App Anatomy the heaviest thing on the
/// Mac, which §22 of the brief specifically rules out.
struct ProcessOwnershipResolver: Sendable {
    let identity: ApplicationIdentity
    /// The executable `Info.plist` declares, which is the only thing that names a main process.
    let executableName: String?

    private var bundlePrefix: String { identity.bundleURL.canonicalPrefix }
    private var bundleName: String { identity.bundleURL.lastPathComponent }

    // MARK: In-bundle

    /// Whether a path is inside the inspected bundle, matching whole path components so a
    /// sibling bundle with a shared prefix is never absorbed.
    func componentPath(for executablePath: String) -> String? {
        guard executablePath.hasPrefix(bundlePrefix) else { return nil }
        return String(executablePath.dropFirst(bundlePrefix.count))
    }

    /// The claim for a process running from inside the bundle. Always decisive.
    func embedded(component: String) -> (ProcessClassification, ProcessOwnership) {
        let classification = ProcessClassification.inBundle(component: component,
                                                            executableName: executableName)
        var ownership = ProcessOwnership.embedded(component: component, bundleName: bundleName,
                                                  classification: classification)
        if classification == .main, let executableName {
            ownership = ProcessOwnership(
                summary: "Main Executable",
                evidence: ownership.evidence + [RelationshipEvidence(
                    .declaredExecutable, from: .runtime,
                    detail: "\(bundleName) declares \(executableName) as its executable, and this process is running it.",
                    value: executableName, strength: .decisive)])
        }
        return (classification, ownership)
    }

    // MARK: Outside the bundle

    /// Whether an external process is worth reading a signature for.
    ///
    /// Cheap string work only: a candidate is one whose parent is already claimed, or which
    /// carries a name this application would recognise. Apple's own system locations are
    /// excluded outright — nothing under `/System` or `/usr/libexec` is a third-party
    /// application's component, and a process there running with the app is the system doing
    /// its job.
    ///
    /// Where the executable *sits* is deliberately not asked. A list of the directories
    /// components are usually installed into is a statement about macOS conventions, not about
    /// this application, and macOS keeps adding places: a code-sign clone under the per-user
    /// temporary directory, a system extension under `/Library/SystemExtensions`, a service
    /// under `/Library/Developer`. Each one was a component the signature would have claimed
    /// decisively and that never reached the question, because a cost heuristic had already
    /// answered it. Cost is bounded here by resemblance and by the caller's candidate budget;
    /// whether the process belongs to the application is settled by `external(…)`, on evidence.
    func isCandidate(executablePath: String, parentIsMember: Bool) -> Bool {
        guard !Self.isSystemPath(executablePath) else { return false }
        if parentIsMember { return true }
        return resembles(path: executablePath)
    }

    static func isSystemPath(_ path: String) -> Bool {
        ["/System/", "/usr/libexec/", "/usr/bin/", "/usr/sbin/", "/bin/", "/sbin/",
         "/Library/Apple/"].contains { path.hasPrefix($0) }
    }

    /// Whether a path carries the application's name or one of its declared identifiers.
    ///
    /// Resemblance alone never confirms anything; it decides only whether the file is worth
    /// looking at properly.
    func resembles(path: String) -> Bool {
        let lowered = path.lowercased()
        if identity.names.contains(where: { lowered.contains($0.lowercased()) }) { return true }
        if let bundleIdentifier = identity.bundleIdentifier?.lowercased(),
           lowered.contains(bundleIdentifier) { return true }
        return identity.components.contains { lowered.contains($0.identifier.lowercased()) }
    }

    /// The claim for a process outside the bundle, from everything known about it.
    ///
    /// Returns `nil` when nothing affirmative was found, which is the answer for the great
    /// majority of what a candidate filter lets through. A process that resembles the
    /// application and proves nothing is not listed as the application's, because a list that
    /// includes it is a list nobody can trust.
    func external(executableURL: URL, signing: SigningOwnership.Identity?,
                  bundleIdentifier: String?, parent: RunningProcess?,
                  parentIsLaunchd: Bool) -> (ProcessClassification, ProcessOwnership)? {
        var evidence: [RelationshipEvidence] = []
        var declaredKind: ApplicationIdentity.Component.Kind?
        /// Set by the one case that identifies the process as this application rather than as
        /// something the application ships. Only the classification reads it; the claim itself
        /// is carried by the evidence below.
        var isApplicationItself = false

        // 1. The signature's own identifier. Nobody else can sign code under an identifier
        //    inside this application's namespace, which makes this the decisive statement.
        if let signed = signing?.signingIdentifier, !signed.isEmpty {
            if let component = identity.components.first(where: { $0.identifier == signed }) {
                declaredKind = component.kind
                evidence.append(RelationshipEvidence(
                    .componentIdentifier, from: .runtime,
                    detail: "Its code signature identifies it as \(signed), the \(component.kind.rawValue) this application ships.",
                    value: signed, strength: .decisive))
            } else if let ours = identity.bundleIdentifier, !ours.isEmpty {
                if signed == ours {
                    isApplicationItself = executableName.map {
                        executableURL.lastPathComponent == $0
                    } ?? false
                    evidence.append(RelationshipEvidence(
                        .bundleIdentifier, from: .runtime,
                        detail: "Its code signature identifies it as \(signed), this application itself.",
                        value: signed, strength: .decisive))
                } else if signed.hasPrefix(ours + ".") {
                    evidence.append(RelationshipEvidence(
                        .identifierNamespace, from: .runtime,
                        detail: "It is signed as \(signed), inside this application's identifier namespace. A signed identifier is the code's own claim rather than a filename.",
                        value: signed, strength: .strong))
                }
            }
        }

        // 2. The identifier of the bundle it runs from, where it has one. Weaker than the
        //    signature — an Info.plist is editable and a signature is not — but still the
        //    component's own declaration rather than an observer's guess.
        if let declared = bundleIdentifier, !declared.isEmpty {
            if let component = identity.components.first(where: { $0.identifier == declared }) {
                declaredKind = declaredKind ?? component.kind
                evidence.append(RelationshipEvidence(
                    .bundleIdentifier, from: .runtime,
                    detail: "It runs from a bundle identified as \(declared), the \(component.kind.rawValue) this application ships.",
                    value: declared, strength: .strong))
            } else if let ours = identity.bundleIdentifier, declared.hasPrefix(ours + ".") {
                evidence.append(RelationshipEvidence(
                    .identifierNamespace, from: .runtime,
                    detail: "It runs from a bundle identified as \(declared), inside this application's identifier namespace. A namespace is shared by everything a vendor puts in it, so this places the component with the application without proving it belongs to this copy.",
                    value: declared, strength: .moderate))
            }
        }

        // 3. Location, for the one place macOS reserves for a named privileged helper.
        if executableURL.path.hasPrefix("/Library/PrivilegedHelperTools/"),
           identity.components.contains(where: {
               $0.kind == .privilegedHelper && $0.identifier == executableURL.lastPathComponent
           }) {
            declaredKind = .privilegedHelper
            evidence.append(RelationshipEvidence(
                .plistReference, from: .runtime,
                detail: "It is the privileged helper \(executableURL.lastPathComponent), which this application's Info.plist declares under SMPrivilegedExecutables.",
                value: executableURL.lastPathComponent, strength: .decisive))
        }

        // 4. Team. A vendor, not an application — supporting at most, and a caveat when the
        //    teams differ, because a component signed by somebody else is worth knowing about
        //    rather than a reason to drop the process from the list.
        if let team = signing?.teamIdentifier, !team.isEmpty, let ours = identity.teamIdentifier,
           !ours.isEmpty {
            if team == ours {
                evidence.append(RelationshipEvidence(
                    .sameTeam, from: .runtime,
                    detail: "Signed by development team \(team), the team that signed this application. A team identifies a vendor rather than one application, so this shows who built it, not that this application alone uses it.",
                    value: team, strength: .moderate))
            } else if !evidence.isEmpty {
                evidence.append(RelationshipEvidence(
                    .differentTeam, from: .runtime,
                    detail: "Signed by development team \(team) rather than \(ours), which signed this application.",
                    value: team, strength: .strong, polarity: .contradicts))
            }
        }

        // 5. Parentage. A fact about the kernel, and only ever supporting about ownership.
        if let parent {
            evidence.append(RelationshipEvidence(
                .processParent, from: .runtime,
                detail: "It was spawned by \(parent.name) (PID \(parent.pid)), a process of this application. A parent is not an owner: what it started may be somebody else's code doing a job on this application's behalf.",
                value: "\(parent.pid)", strength: .moderate))
        }

        // 6. Name resemblance, last and weakest, and never alone: a process listed only
        //    because its name reads like the app's is a coincidence presented as a finding.
        if !evidence.isEmpty, resembles(path: executableURL.path),
           !evidence.contains(where: { $0.strength == .decisive }) {
            evidence.append(RelationshipEvidence(
                .nameResemblance, from: .runtime,
                detail: "Its path contains this application's name. A name is not a declaration and this alone would establish nothing.",
                value: executableURL.lastPathComponent, strength: .weak))
        }

        guard evidence.contains(where: { $0.isAffirmative }) else { return nil }
        let classification = ProcessClassification.outsideBundle(
            executableURL: executableURL, declaredKind: declaredKind,
            parentIsMember: parent != nil, parentIsLaunchd: parentIsLaunchd,
            isApplicationItself: isApplicationItself)
        return (classification, ProcessOwnership(summary: summary(for: classification, parent: parent),
                                                 evidence: evidence))
    }

    private func summary(for classification: ProcessClassification,
                         parent: RunningProcess?) -> String {
        switch classification {
        case .child: "Spawned by \(parent?.name ?? "this application")"
        case .external: "External Component"
        default: "External \(classification.rawValue)"
        }
    }
}
