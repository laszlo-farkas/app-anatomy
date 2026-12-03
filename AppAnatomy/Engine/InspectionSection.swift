import Foundation

/// A place to go inside one application.
///
/// The raw values are what a reader sees. They name the question each pane answers rather than
/// the inspector that answers it: an application is signed by somebody, made of something and
/// doing something, and none of that requires knowing which engine established it.
enum InspectionSection: String, CaseIterable {
    /// The application in five answers, composed from what the other inspectors established.
    /// First because it is the only section that does not require knowing which inspector
    /// answers which question.
    case summary = "Overview"
    /// How the parts connect. Named for the information rather than for the picture: the pane
    /// draws it as a tree, a graph or a structure, and the name must not pick one of them.
    case anatomy = "Relationships"
    case security = "Signature"
    case entitlements = "Entitlements"
    case privacy = "Privacy"
    case contents = "Contents"
    case components = "Components"
    /// What the bundle declares about itself, as opposed to what it is made of.
    case overview = "Bundle Details"
    case live = "Processes"
    /// Never "Files": the files inside the bundle are Contents, and the ability to reach files
    /// is a row inside Privacy. Three meanings, three names that cannot be confused.
    case openFiles = "Open Files"
    case network = "Network"
    /// Reached as an action rather than as a destination — everything else reads, and this one
    /// changes the disk. Kept in the enum so a domain destination still maps to something.
    case uninstall = "Uninstall"
}

/// The question a group of sections answers.
///
/// Three groups, named for what a reader is looking for. Deliberately not "static" and "runtime",
/// which describe which engine produced a fact, and deliberately not "trust", which would imply
/// the verdict this product refuses to give.
enum SectionGroup: String, CaseIterable {
    case identityAndCapabilities = "Identity & Capabilities"
    case makeUp = "Make-up"
    case activity = "Activity"
}

extension InspectionSection {
    /// The two whole-application surfaces: one in sentences, one as connections. They sit outside
    /// the groups because they are not about one aspect of the application.
    static let wholeApplication: [InspectionSection] = [.summary, .anatomy]

    /// Every place a reader can navigate to, in the order they are shown. Uninstall is absent on
    /// purpose: it is an action.
    static let navigable: [InspectionSection] =
        wholeApplication + SectionGroup.allCases.flatMap(\.sections)

    var group: SectionGroup? {
        switch self {
        case .summary, .anatomy, .uninstall: nil
        case .security, .entitlements, .privacy: .identityAndCapabilities
        case .contents, .components, .overview: .makeUp
        case .live, .openFiles, .network: .activity
        }
    }

    /// What a reader will find, in one line. This is how Privacy and Entitlements are told apart,
    /// and how the product says what it cannot read without spending a paragraph on it.
    var promise: String {
        switch self {
        case .summary: "The five answers"
        case .anatomy: "How its parts connect"
        case .security: "Who sealed this code"
        case .entitlements: "What the signature allows"
        case .privacy: "Declared, not granted"
        case .contents: "Every file it ships"
        case .components: "Its code, and each binary"
        case .overview: "What it declares about itself"
        case .live: "What is running, and its cost"
        case .openFiles: "Objects held open now"
        case .network: "Endpoints held now"
        case .uninstall: "What removing it leaves behind"
        }
    }

    var symbol: String {
        switch self {
        case .summary: "square.text.square"
        case .anatomy: "point.3.filled.connected.trianglepath.dotted"
        case .security: "signature"
        case .entitlements: "key"
        case .privacy: "hand.raised"
        case .contents: "folder"
        case .components: "shippingbox"
        case .overview: "doc.text"
        case .live: "bolt"
        case .openFiles: "doc.on.doc"
        case .network: "network"
        case .uninstall: "trash"
        }
    }

    /// The number that reaches this section, where it has one.
    ///
    /// Attached to the concept, not to a position: there are eleven destinations and nine digits,
    /// so Open Files and Network are reached by the Go menu and by ⌥⌘↓ instead. A section added
    /// later takes no number rather than renumbering what somebody already learned.
    var shortcut: Character? {
        switch self {
        case .summary: "1"
        case .anatomy: "2"
        case .security: "3"
        case .entitlements: "4"
        case .privacy: "5"
        case .contents: "6"
        case .components: "7"
        case .overview: "8"
        case .live: "9"
        case .openFiles, .network, .uninstall: nil
        }
    }

    /// Whether the pane has anything to observe only while the application is running.
    ///
    /// These sections stay selectable when it is not. Disabling them would hide the one thing a
    /// reader needs at that moment, which is why there is nothing to see.
    var needsRunningApplication: Bool { group == .activity }
}

extension SectionGroup {
    /// What the group appends to its name to say whether its destinations have anything to show.
    ///
    /// One sentence fragment, in one place: the list header and the compact menu both ask for it
    /// rather than each writing its own, which is how two copies of a wording drift apart.
    func state(isRunning: Bool) -> String? {
        guard self == .activity else { return nil }
        return isRunning ? "running" : "not running"
    }

    var sections: [InspectionSection] {
        switch self {
        case .identityAndCapabilities: [.security, .entitlements, .privacy]
        case .makeUp: [.contents, .components, .overview]
        case .activity: [.live, .openFiles, .network]
        }
    }
}

extension InspectionSection {
    /// The pane a domain destination names.
    ///
    /// The engine says which inspector owns an answer; this is the only place that knows what
    /// that is called in the interface. A view that navigated by matching strings would break
    /// the first time somebody renamed a tab.
    init(_ destination: InspectionDestination) {
        switch destination {
        case .bundle: self = .overview
        case .contents: self = .contents
        case .components: self = .components
        case .anatomy: self = .anatomy
        case .security: self = .security
        case .privacy: self = .privacy
        case .entitlements: self = .entitlements
        case .network: self = .network
        case .live: self = .live
        case .files: self = .openFiles
        case .uninstall: self = .uninstall
        }
    }
}


extension InspectionSection {
    /// The section before or after this one, in the order the navigation shows them.
    ///
    /// Stops at the ends rather than wrapping: somebody holding the shortcut down should not find
    /// themselves back at the top without noticing they went round.
    func stepped(by delta: Int) -> InspectionSection? {
        let order = InspectionSection.navigable
        guard let index = order.firstIndex(of: self) else { return order.first }
        let next = index + delta
        guard order.indices.contains(next) else { return nil }
        return order[next]
    }
}
