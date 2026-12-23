import Foundation

/// One reason to believe a path belongs to an application.
///
/// Evidence is what separates this inspector from a cleaner: every claim of ownership is
/// made of parts the reader can examine and disagree with. A `caveat` is evidence too —
/// it records what the scan could *not* establish, so a weak conclusion looks weak.
/// The kinds of observation the uninstall scan makes.
///
/// A vocabulary rather than a model. The evidence itself is `EvidenceRecord`, shared with every
/// other inspector; this names the kinds of thing *this* one looks for. Three names differ from
/// the graph's for the same English words, because they are different claims — the graph's
/// `teamIdentifier` records which team signed something, while `teamIdentifierMatch` here says
/// two things were signed by the same one.
enum UninstallEvidenceKind: String, Sendable, Codable, Hashable, CaseIterable {
    case bundleIdentifier = "Exact bundle identifier match"
    case perHostPreferences = "Per-host preference domain"
    case bundleIdentifierNamespace = "Bundle identifier namespace"
    case applicationGroup = "Declared application group"
    case componentIdentifier = "Shipped component identifier"
    case applicationName = "Application name match"
    case nameResemblance = "Name resemblance"
    case identifierTail = "Last identifier component only"
    case vendorFolder = "Found inside the app's own folder"
    case containedReference = "Contents reference the application"
    case launchdRunsApplication = "Launchd job runs the application"
    case launchdLabel = "Launchd label in the app's namespace"
    case launchdReference = "Referenced by a launchd job"
    case linkedBinary = "Loaded by the application's executable"
    case sameBuild = "Same build as a binary the application ships"
    case teamIdentifierMatch = "Team identifier match"
    case signingIdentifier = "Code signature identifier"
    case signedByAnotherTeam = "Signed by a different team"
    case location = "Location"
    case applicationBundle = "The application bundle itself"
    case sharedUse = "May be used by other applications"
    case running = "Running now"
    case privilegedLocation = "System location"
    case noBundleIdentifierMatch = "No exact bundle identifier match"
}

/// Where the observation came from, so a reader can check it themselves.

/// How an observation was made, as opposed to who made it.
///
/// Provenance, shared rather than owned by the uninstall scan, because "read from a property
/// list" and "seen in the process table" are worth knowing wherever they happen.
/// `EvidenceRecord.source` says which analyzer looked; this says how it looked.
enum EvidenceOrigin: String, Sendable, Codable, Hashable, CaseIterable {
    case fileName = "File name"
    case location = "Location"
    case directoryContents = "Folder contents"
    case propertyList = "Property list contents"
    case signature = "Code signature"
    case bundleContents = "Application bundle"
    case processTable = "Running processes"
    case installedApplications = "Installed applications"
    case binaryAnalysis = "Mach-O analysis"
    /// Asked of the kernel directly, about a process that is running now. Distinct from the
    /// process table, which is the roster; this is what one process is holding.
    case kernel = "Kernel"
}

/// How a recognised copy of one of the application's binaries is described.

extension UninstallEvidenceKind {
    /// How a recognised copy of one of the application's binaries is described.
    static func copyDescription(_ match: MachOBuildIndex.Match) -> String {
        match.copy == match.original
            ? "Contains \(match.copy), the same build this application ships."
            : "Contains \(match.copy), the same build as \(match.original) inside the application."
    }
}


/// A file or directory that may belong to an inspected application.
///
/// A related file is evidence for a user's judgement, never an instruction. App Anatomy
/// does not delete anything, and `evidence` must always explain why the match was made so
/// that a name coincidence can be recognised as one.
struct RelatedFile: Identifiable, Sendable {
    /// How strongly the evidence ties this path to the application.
    ///
    /// Never set by hand: it is derived from the evidence actually gathered, so a label and
    /// the reasons behind it cannot drift apart. `confirmed` requires one decisive piece —
    /// the app's own bundle identifier, a group or component identifier it declares, or a
    /// launchd job running its executable. `possible` is resemblance only and is never
    /// sufficient on its own.
    enum Confidence: String, Sendable, CaseIterable, Comparable {
        case confirmed = "Confirmed", likely = "Likely", possible = "Possible"

        init(evidence: [Evidence]) {
            // Only evidence that argues *for* ownership counts. Before polarity existed this
            // was implicit, because anything arguing the other way was a `caveat` and a caveat
            // had no magnitude. Now a contradiction carries a real strength, and forgetting to
            // ask which way it points would let it raise the very claim it denies.
            let affirmative = evidence.filter(\.isAffirmative)
            if affirmative.contains(where: { $0.weight == .decisive }) { self = .confirmed }
            else if affirmative.contains(where: { $0.weight == .strong }) { self = .likely }
            else { self = .possible }
        }

        var symbol: String {
            switch self {
            case .confirmed: "checkmark.seal"
            case .likely: "questionmark.circle"
            case .possible: "exclamationmark.circle"
            }
        }

        private var rank: Int {
            switch self {
            case .confirmed: 0
            case .likely: 1
            case .possible: 2
            }
        }

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
    }

    enum Category: String, Sendable, CaseIterable {
        case application = "Application"
        case applicationSupport = "Application Support"
        case caches = "Caches"
        case preferences = "Preferences"
        case containers = "Containers"
        case groupContainers = "Group Containers"
        case logs = "Logs"
        case savedState = "Saved Application State"
        case httpStorage = "Cookies and HTTP Storage"
        case launchAgent = "Launch Agents"
        case launchDaemon = "Launch Daemons"
        case helperTool = "Helper Tools"
        case privilegedHelper = "Privileged Helpers"
        case updater = "Updater Components"

        var symbol: String {
            switch self {
            case .application: "macwindow"
            case .applicationSupport: "folder"
            case .caches: "arrow.clockwise.circle"
            case .preferences: "slider.horizontal.3"
            case .containers, .groupContainers: "shippingbox"
            case .logs: "doc.text"
            case .savedState: "macwindow.badge.plus"
            case .httpStorage: "globe"
            case .launchAgent, .launchDaemon: "gearshape.2"
            case .helperTool: "wrench.and.screwdriver"
            case .privilegedHelper: "lock.shield"
            case .updater: "arrow.down.circle"
            }
        }

        /// Components that keep running, or stay installed, after the app itself is gone.
        var isBackgroundComponent: Bool {
            switch self {
            case .launchAgent, .launchDaemon, .helperTool, .privilegedHelper, .updater: true
            default: false
            }
        }

        /// Sandbox stores, whose contents this inspector deliberately never reads.
        ///
        /// A container can hold anything the app was granted: music, photos, contacts,
        /// calendars. Merely walking into one to total its size makes the system attribute a
        /// private-data access attempt to whoever walked — which is how an inspector that
        /// wants none of it ends up listed under Media & Apple Music. The path is still
        /// reported; only its size is left unmeasured.
        var holdsPrivateData: Bool { self == .containers || self == .groupContainers }
    }

    /// What removing an item would involve. App Anatomy removes nothing; this is a label on
    /// the finding, and the conservative answer is always the one chosen.
    enum DeletionSafety: String, Sendable, CaseIterable {
        case safe = "Safe to Remove"
        case reviewRequired = "Review Required"
        case shared = "Shared Component"
        case unsafe = "Keep"
        case protected = "Protected by the System"
        case unknown = "Unknown"

        var explanation: String {
            switch self {
            case .safe:
                "Confirmed to belong to this application alone, in a place you can change without administrator rights."
            case .reviewRequired:
                "The evidence supports this application but is not decisive, or the item lives outside your library. Check it yourself before acting."
            case .shared:
                "Other applications may rely on this. Keeping it is the safe answer."
            case .unsafe:
                "Removing this would affect more than this application."
            case .protected:
                "The system protects this path. It cannot be removed, and should not be."
            case .unknown:
                "There is not enough evidence to say what removing this would affect."
            }
        }

        var symbol: String {
            switch self {
            case .safe: "checkmark.circle"
            case .reviewRequired: "eye"
            case .shared: "person.2"
            case .unsafe, .protected: "lock"
            case .unknown: "questionmark.circle"
            }
        }
    }

    let id: String
    let url: URL
    let name: String
    let category: Category
    /// Why this path matched. Never empty for a reported file.
    ///
    /// Mutable because a finding grows: the scanner establishes ownership, and the analyzer
    /// adds what it learns afterwards about sharing and running state.
    var evidence: [Evidence]
    let isDirectory: Bool
    /// Logical bytes, or `nil` when the size was not computed or the path was unreadable.
    let bytes: Int64?
    let modificationDate: Date?
    /// The application this was attributed to.
    var ownerBundleIdentifier: String?
    /// The helper, XPC service, group or launchd label this item belongs to, when known.
    var componentIdentifier: String?
    /// Whether something other than this application may also rely on it.
    var launchDeclaration: LaunchdDeclaration? = nil
    var isShared = false
    /// Whether a process is running from this path right now.
    var isRunning = false
    /// Whether touching it at all would need administrator rights.
    var requiresPrivileges = false
    var deletionSafety: DeletionSafety = .unknown

    /// Derived from the evidence, never stated independently of it.
    var confidence: Confidence { .init(evidence: evidence) }

    /// The strongest single reason, for a one-line summary. The full list is the real answer.
    var reason: String {
        let affirmative = evidence.filter { $0.isAffirmative }
        return (affirmative.min { $0.weight.rank < $1.weight.rank } ?? evidence.first)?.description ?? ""
    }

    /// Evidence in the order it should be read: what was established, then what was not.
    var orderedEvidence: [Evidence] {
        evidence.sorted { $0.weight.rank < $1.weight.rank }
    }
}

/// The outcome of one related-file scan.
///
/// `issues` records locations that exist but could not be read, so an empty result is
/// never silently mistaken for "this application leaves nothing behind".
struct RelatedFileReport: Sendable {
    let files: [RelatedFile]
    let issues: [String]
    let scannedAt: Date
    /// Locations the system refused to let this app read.
    ///
    /// Tracked separately from other issues because it is the one kind of gap the reader can
    /// close: these are real places an application's leftovers live, and the results are
    /// incomplete by exactly what they contain until access is granted.
    var deniedLocations: [URL] = []

    /// Whether the result is incomplete for want of permission rather than because nothing
    /// was found.
    var isIncompleteWithoutPermission: Bool { !deniedLocations.isEmpty }

    var backgroundComponents: [RelatedFile] { files.filter(\.category.isBackgroundComponent) }
    var storedData: [RelatedFile] { files.filter { !$0.category.isBackgroundComponent } }

    /// The sum of the sizes that are known, or `nil` when none is.
    var knownBytes: Int64? {
        let known = files.compactMap(\.bytes)
        return known.isEmpty ? nil : known.reduce(0, +)
    }

    /// True when at least one path's size could not be determined, so a total is a lower bound.
    var hasUnknownSizes: Bool { files.contains { $0.bytes == nil } }

    /// How many paths were found in one category, for a summary that adds up to the list.
    func count(in category: RelatedFile.Category) -> Int {
        files.count { $0.category == category }
    }

    /// Categories that actually matched, in the order the summary should present them.
    var populatedCategories: [RelatedFile.Category] {
        RelatedFile.Category.allCases.filter { count(in: $0) > 0 }
    }
}
