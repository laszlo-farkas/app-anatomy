import Foundation

// MARK: - Provenance

/// Which inspector established a fact.
///
/// Every attribute, every relationship and every piece of evidence in the anatomy records the
/// analyzer it came from. That is partly for the reader — "the Mach-O analyzer says these are
/// linked" is a different claim from "the names look alike" — and partly for whoever has to
/// work out why the graph says something surprising. A graph whose facts have no origin is a
/// graph nobody can check.
enum AnatomyAnalyzer: String, Sendable, Codable, CaseIterable {
    case bundle = "Bundle Inspector"
    case machO = "Mach-O Analyzer"
    case codeSignature = "Code Signature Inspector"
    case entitlements = "Entitlements Inspector"
    case privacy = "Privacy Inspector"
    case uninstall = "Uninstall Analyzer"
    case runtime = "Runtime Monitor"
    case network = "Network Inspector"
    case openFiles = "Open File Inspector"
    /// The unification layer itself, for facts that follow from combining two analyzers'
    /// results and belong to neither of them alone.
    case anatomy = "Application Anatomy"

    var symbol: String {
        switch self {
        case .bundle: "shippingbox"
        case .machO: "cpu"
        case .codeSignature: "signature"
        case .entitlements: "key"
        case .privacy: "hand.raised"
        case .uninstall: "trash.slash"
        case .runtime: "bolt"
        case .network: "network"
        case .openFiles: "doc"
        case .anatomy: "point.3.filled.connected.trianglepath.dotted"
        }
    }

    /// Whether this analyzer reports what is happening now rather than what is on disk.
    ///
    /// Runtime facts expire. Static ones are a property of the snapshot, so the two are kept
    /// apart everywhere they are shown or filtered.
    var isRuntime: Bool {
        switch self {
        case .runtime, .network, .openFiles: true
        default: false
        }
    }
}

/// How far one analyzer got.
///
/// A failed signature read must not cost the reader the bundle structure, the dependencies or
/// the entitlements. Each contribution carries its own state so the anatomy can be shown with
/// one part missing and say plainly which part that is.
enum AnatomyAnalysisState: String, Sendable, Codable, CaseIterable {
    case pending = "Pending"
    case analyzing = "Analyzing"
    case complete = "Complete"
    /// Ran, produced results, and knows they are not all of them — a budget was reached.
    case partial = "Partial"
    case failed = "Failed"
    /// Never attempted, because what it needs is not available on this Mac or was not asked for.
    case unavailable = "Unavailable"

    var symbol: String {
        switch self {
        case .pending: "clock"
        case .analyzing: "ellipsis.circle"
        case .complete: "checkmark.circle"
        case .partial: "circle.lefthalf.filled"
        case .failed: "exclamationmark.triangle"
        case .unavailable: "minus.circle"
        }
    }

    /// Whether the reader should treat counts from this analyzer as the whole answer.
    var isConclusive: Bool { self == .complete }
}

// MARK: - Clusters

/// The logical band an entity belongs to.
///
/// The clusters are the answer to "what kind of question does this part of the app belong
/// to", which is how the diagram groups a hundred entities into something a person can read,
/// and how the filter offers a choice worth making.
enum AnatomyCluster: String, Sendable, Codable, CaseIterable {
    case application = "Application"
    case code = "Code"
    case security = "Security"
    case capabilities = "Capabilities"
    case privacy = "Privacy"
    case data = "Data"
    case runtime = "Runtime"
    case network = "Network"

    var symbol: String {
        switch self {
        case .application: "macwindow"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .security: "lock.shield"
        case .capabilities: "key"
        case .privacy: "hand.raised"
        case .data: "internaldrive"
        case .runtime: "bolt"
        case .network: "network"
        }
    }

    /// The order the clusters are presented in: what the app is, then what it is made of,
    /// then who vouches for it, then what it may do, then what it keeps, then what it does.
    static let presentationOrder: [AnatomyCluster] = [
        .application, .code, .security, .capabilities, .privacy, .data, .runtime, .network,
    ]
}

// MARK: - Entity types

/// What an entity in the anatomy *is*.
///
/// The list is open on purpose. Adding a kind of thing the inspectors learn to recognise
/// should be adding a case here and a contributor that emits it, never a new parallel model.
enum AnatomyEntityType: String, Sendable, Codable, CaseIterable {
    case application = "Application"
    case executable = "Executable"
    case framework = "Framework"
    case dynamicLibrary = "Dynamic Library"
    case staticLibrary = "Static Library"
    case xpcService = "XPC Service"
    case appExtension = "App Extension"
    case helperApplication = "Helper Application"
    case plugin = "Plug-in"
    case loginItem = "Login Item"
    case launchAgent = "Launch Agent"
    case launchDaemon = "Launch Daemon"
    case privilegedHelper = "Privileged Helper"
    case resourceBundle = "Resource Bundle"
    case signingIdentity = "Signing Identity"
    case certificate = "Certificate"
    case team = "Team"
    case entitlement = "Entitlement"
    case applicationGroup = "Application Group"
    case keychainGroup = "Keychain Group"
    case iCloudContainer = "iCloud Container"
    case privacyDeclaration = "Privacy Declaration"
    case privacyManifest = "Privacy Manifest"
    case container = "Container"
    case groupContainer = "Group Container"
    case preferences = "Preferences"
    case cache = "Cache"
    case applicationSupport = "Application Support"
    case file = "File"
    case process = "Process"
    case networkEndpoint = "Network Endpoint"
    /// A destination gathered from the endpoints that share it: a hostname where one is
    /// known, an address where none is.
    case networkHost = "Network Host"
    /// Stands for many things of one kind that are not worth drawing individually — a
    /// bundle's resources, or the Apple frameworks every app links against.
    case cluster = "Group"
    case systemDependency = "System Dependency"
    case unresolvedDependency = "Unresolved Dependency"
    case unknown = "Unknown"

    var cluster: AnatomyCluster {
        switch self {
        case .application: .application
        case .executable, .framework, .dynamicLibrary, .staticLibrary, .xpcService,
             .appExtension, .helperApplication, .plugin, .loginItem, .launchAgent,
             .launchDaemon, .privilegedHelper, .resourceBundle, .systemDependency,
             .unresolvedDependency, .cluster, .unknown:
            .code
        case .signingIdentity, .certificate, .team: .security
        case .entitlement, .applicationGroup, .keychainGroup, .iCloudContainer: .capabilities
        case .privacyDeclaration, .privacyManifest: .privacy
        case .container, .groupContainer, .preferences, .cache, .applicationSupport, .file: .data
        case .process: .runtime
        case .networkEndpoint, .networkHost: .network
        }
    }

    var symbol: String {
        switch self {
        case .application, .helperApplication: "macwindow"
        case .executable: "terminal"
        case .framework: "square.stack.3d.up"
        case .dynamicLibrary, .staticLibrary: "building.columns"
        case .xpcService: "point.3.connected.trianglepath.dotted"
        case .appExtension: "puzzlepiece.extension"
        case .plugin: "puzzlepiece"
        case .loginItem: "arrow.right.circle"
        case .launchAgent, .launchDaemon: "gearshape.2"
        case .privilegedHelper: "lock.shield"
        case .resourceBundle: "shippingbox"
        case .signingIdentity: "signature"
        case .certificate: "seal"
        case .team: "person.2"
        case .entitlement: "key"
        case .applicationGroup: "rectangle.3.group"
        case .keychainGroup: "key.horizontal"
        case .iCloudContainer: "icloud"
        case .privacyDeclaration: "hand.raised"
        case .privacyManifest: "doc.badge.gearshape"
        case .container, .groupContainer: "shippingbox"
        case .preferences: "slider.horizontal.3"
        case .cache: "arrow.clockwise.circle"
        case .applicationSupport: "folder"
        case .file: "doc"
        case .process: "bolt"
        case .networkEndpoint: "point.topleft.down.to.point.bottomright.curvepath"
        case .networkHost: "globe"
        case .cluster: "square.stack"
        case .systemDependency: "apple.logo"
        case .unresolvedDependency: "questionmark.diamond"
        case .unknown: "questionmark.circle"
        }
    }

    var plural: String {
        switch self {
        case .application: "Applications"
        case .executable: "Executables"
        case .framework: "Frameworks"
        case .dynamicLibrary: "Dynamic Libraries"
        case .staticLibrary: "Static Libraries"
        case .xpcService: "XPC Services"
        case .appExtension: "Extensions"
        case .helperApplication: "Helper Applications"
        case .plugin: "Plug-ins"
        case .loginItem: "Login Items"
        case .launchAgent: "Launch Agents"
        case .launchDaemon: "Launch Daemons"
        case .privilegedHelper: "Privileged Helpers"
        case .resourceBundle: "Resource Bundles"
        case .signingIdentity: "Signing Identities"
        case .certificate: "Certificates"
        case .team: "Teams"
        case .entitlement: "Entitlements"
        case .applicationGroup: "Application Groups"
        case .keychainGroup: "Keychain Groups"
        case .iCloudContainer: "iCloud Containers"
        case .privacyDeclaration: "Privacy Declarations"
        case .privacyManifest: "Privacy Manifests"
        case .container: "Containers"
        case .groupContainer: "Group Containers"
        case .preferences: "Preferences"
        case .cache: "Caches"
        case .applicationSupport: "Application Support"
        case .file: "Files"
        case .process: "Processes"
        case .networkEndpoint: "Network Endpoints"
        case .networkHost: "Network Hosts"
        case .cluster: "Groups"
        case .systemDependency: "System Dependencies"
        case .unresolvedDependency: "Unresolved Dependencies"
        case .unknown: "Other"
        }
    }

    /// Whether this is a bundle with an Info.plist and an executable of its own, which is
    /// what lets a binary be attributed to the component that ships it.
    var isBundle: Bool {
        switch self {
        case .application, .framework, .xpcService, .appExtension, .helperApplication,
             .plugin, .loginItem, .resourceBundle:
            true
        default: false
        }
    }

    /// Whether the entity is a thing on disk that runs, as opposed to a container, an
    /// identifier or an observation.
    var isCode: Bool {
        switch self {
        case .executable, .framework, .dynamicLibrary, .staticLibrary, .systemDependency: true
        default: isBundle
        }
    }

    /// Collapsed by default in the diagram. Apple's frameworks and a bundle's resources are
    /// real, and drawing several hundred of them is how a diagram stops being readable.
    var isCollapsedByDefault: Bool {
        self == .systemDependency || self == .cluster
    }
}

// MARK: - Identity

/// The facts that say which thing an entity is, as opposed to what it looks like.
///
/// Identity is what entity resolution matches on. Display names are deliberately not part of
/// it: two analyzers that found the same framework will agree on its path long before they
/// agree on what to call it, and a graph that keyed on names would draw `Sparkle`,
/// `Sparkle.framework` and `@rpath/Sparkle.framework/Versions/B/Sparkle` as three components.
struct AnatomyIdentity: Sendable, Equatable, Hashable, Codable {
    /// The path with symlinks resolved, which is the strongest identity a file has.
    var canonicalPath: String?
    var bundleIdentifier: String?
    /// The LC_UUID of the binary, which identifies a *build* rather than a location.
    var machOUUID: String?
    /// A non-path identifier the entity is the thing itself: a group name, a team, an
    /// entitlement key, a host and port.
    ///
    /// Deliberately the *weak* slot. Anything with a domain identity of its own carries that
    /// identity in its own field instead, because a string here can only ever be compared with
    /// another string here.
    var identifier: String?
    /// The execution, not the number.
    ///
    /// A bare PID identifies a process only for as long as that process is alive; the kernel
    /// hands the same number out again afterwards. `ProcessIdentity` carries the start time
    /// that separates two executions, and carrying the whole value is what stops this graph
    /// from being able to say less than the domain model it summarises.
    var processIdentity: ProcessIdentity?
    /// The filesystem object the kernel reported, as device and inode rather than as text.
    ///
    /// Not folded into `identifier`: a dev:inode rendered as a string can be compared with a
    /// group name, and the only thing keeping those apart would be the entity type. This is a
    /// different kind of identity and it gets a different field.
    var filesystemObject: FileObjectIdentity?
    /// The bundle-relative component id, which is how the rest of App Anatomy addresses a
    /// component. Carrying it is what makes "reveal this in the Contents list" possible.
    var componentID: String?

    init(canonicalPath: String? = nil, bundleIdentifier: String? = nil, machOUUID: String? = nil,
         identifier: String? = nil, processIdentity: ProcessIdentity? = nil,
         filesystemObject: FileObjectIdentity? = nil, componentID: String? = nil) {
        self.canonicalPath = canonicalPath
        self.bundleIdentifier = bundleIdentifier
        self.machOUUID = machOUUID
        self.identifier = identifier
        self.processIdentity = processIdentity
        self.filesystemObject = filesystemObject
        self.componentID = componentID
    }

    var isEmpty: Bool {
        canonicalPath == nil && bundleIdentifier == nil && machOUUID == nil
            && identifier == nil && processIdentity == nil && filesystemObject == nil
    }

    /// Takes on anything the other identity knows and this one does not.
    ///
    /// Never overwrites: a value already established stays, and a disagreement is reported as
    /// an attribute conflict rather than settled silently by whichever analyzer ran last.
    mutating func absorb(_ other: AnatomyIdentity) {
        canonicalPath = canonicalPath ?? other.canonicalPath
        bundleIdentifier = bundleIdentifier ?? other.bundleIdentifier
        machOUUID = machOUUID ?? other.machOUUID
        identifier = identifier ?? other.identifier
        processIdentity = processIdentity ?? other.processIdentity
        filesystemObject = filesystemObject ?? other.filesystemObject
        componentID = componentID ?? other.componentID
    }
}

// MARK: - Attributes

/// One thing an analyzer established about an entity, with the analyzer's name on it.
///
/// Attributes are a flat list rather than a dictionary because two analyzers may answer the
/// same question differently, and both answers have to survive. `AnatomyEntity.conflicts`
/// finds those disagreements; nothing here resolves them.
struct AnatomyAttribute: Sendable, Equatable, Hashable, Codable, Identifiable {
    let name: String
    let value: String
    let source: AnatomyAnalyzer

    var id: String { "\(name)\u{1}\(value)\u{1}\(source.rawValue)" }

    init(_ name: String, _ value: String, from source: AnatomyAnalyzer) {
        self.name = name
        self.value = value
        self.source = source
    }
}

// MARK: - Entity

/// One thing the application is made of.
///
/// An entity is whatever the inspectors can point at and name: a framework, a signing
/// identity, an application group, a preference file, a running process. It is deliberately
/// not a tree node — the same framework is reached from the bundle that ships it and from
/// every binary that links it, and a tree could only record one of those.
///
/// The type is named `AnatomyEntity` rather than the obvious `AnatomyNode` because that name
/// already belongs to the bundle's file tree, which is a different thing: a file tree node is
/// a path, and an entity is a thing that several paths and several analyzers may describe.
struct AnatomyEntity: Identifiable, Sendable, Equatable, Codable {
    let id: String
    var type: AnatomyEntityType
    var title: String
    var subtitle: String?
    var identity: AnatomyIdentity
    var attributes: [AnatomyAttribute]
    /// Every analyzer that contributed something, in the order they contributed.
    var sources: [AnatomyAnalyzer]
    var analysisState: AnatomyAnalysisState
    var url: URL?
    var bytes: Int64?
    /// How many things this entity stands for. One for a real component; the count for a
    /// cluster entity that stands in for members not drawn individually.
    var memberCount: Int

    init(id: String, type: AnatomyEntityType, title: String, subtitle: String? = nil,
         identity: AnatomyIdentity = .init(), attributes: [AnatomyAttribute] = [],
         sources: [AnatomyAnalyzer] = [], analysisState: AnatomyAnalysisState = .complete,
         url: URL? = nil, bytes: Int64? = nil, memberCount: Int = 1) {
        self.id = id
        self.type = type
        self.title = title
        // An empty subtitle is not a subtitle. Contributors build them from optional fields
        // that are sometimes present and empty, and a row showing a blank second line reads as
        // a fact that could not be established rather than as one that was never asked for.
        self.subtitle = (subtitle?.isEmpty == true) ? nil : subtitle
        self.identity = identity
        self.attributes = attributes
        self.sources = sources
        self.analysisState = analysisState
        self.url = url
        self.bytes = bytes
        self.memberCount = memberCount
    }

    var cluster: AnatomyCluster { type.cluster }

    /// The bundle-relative id the Contents list, the Components list and the process list all
    /// address this component by, when the entity is one of them.
    var componentID: String? { identity.componentID }

    func attribute(_ name: String) -> String? {
        attributes.first { $0.name == name }?.value
    }

    func attributes(named name: String) -> [AnatomyAttribute] {
        attributes.filter { $0.name == name }
    }

    /// Attribute names two analyzers answered differently.
    ///
    /// Reported rather than resolved. A bundle identifier in the Info.plist that differs from
    /// the one the signature seals is a real thing worth seeing, and picking a winner would
    /// destroy the only evidence that there was a question.
    var conflicts: [String] {
        var seen: [String: String] = [:]
        var conflicting: [String] = []
        for attribute in attributes {
            if let existing = seen[attribute.name] {
                if existing != attribute.value, !conflicting.contains(attribute.name) {
                    conflicting.append(attribute.name)
                }
            } else {
                seen[attribute.name] = attribute.value
            }
        }
        return conflicting
    }

    /// Adds an attribute unless the same analyzer already said the same thing.
    mutating func add(_ attribute: AnatomyAttribute) {
        guard !attributes.contains(attribute) else { return }
        attributes.append(attribute)
        if !sources.contains(attribute.source) { sources.append(attribute.source) }
    }

    mutating func add(_ name: String, _ value: String?, from source: AnatomyAnalyzer) {
        guard let value, !value.isEmpty else { return }
        add(AnatomyAttribute(name, value, from: source))
    }

    /// Folds another description of the same thing into this one.
    ///
    /// Everything additive survives: both analyzers' attributes, both their names in
    /// `sources`, and whichever identity fields either of them knew. The type is upgraded
    /// only away from `unknown`, so a stub emitted by one analyzer never overwrites the real
    /// classification made by another.
    mutating func merge(_ other: AnatomyEntity) {
        if type == .unknown || (type == .executable && other.type.isBundle) { type = other.type }
        if title.isEmpty { title = other.title }
        subtitle = subtitle ?? other.subtitle
        url = url ?? other.url
        bytes = bytes ?? other.bytes
        memberCount = max(memberCount, other.memberCount)
        identity.absorb(other.identity)
        for attribute in other.attributes { add(attribute) }
        for source in other.sources where !sources.contains(source) { sources.append(source) }
        analysisState = Self.combine(analysisState, other.analysisState)
    }

    /// The weaker of two states, because an entity is only as complete as its least complete
    /// description of it.
    private static func combine(_ left: AnatomyAnalysisState, _ right: AnatomyAnalysisState) -> AnatomyAnalysisState {
        let order: [AnatomyAnalysisState] = [.failed, .unavailable, .pending, .analyzing, .partial, .complete]
        let leftRank = order.firstIndex(of: left) ?? 0
        let rightRank = order.firstIndex(of: right) ?? 0
        return leftRank <= rightRank ? left : right
    }
}

// MARK: - Stable identifiers

extension AnatomyEntity {
    /// A stable id built from what the entity *is*, never from what it is called.
    ///
    /// The same bundle inspected twice must produce the same id, or a snapshot comparison
    /// reports every component as both removed and added. The identity kind is part of the
    /// string so a path and a group name can never collide, however alike they look.
    static func identifier(type: AnatomyEntityType, identity: AnatomyIdentity, fallback: String) -> String {
        // Two scopes, because the two kinds of identity behave differently.
        //
        // A thing at a path is the same thing however two analyzers classify it, so path and
        // process identities are scoped to the cluster: a stub the Mach-O analyzer emits as an
        // executable and the framework the bundle inspector found at the same path have to
        // land on the same id, or resolution has nothing to merge.
        //
        // A thing that *is* an identifier is only the same thing when it is the same kind of
        // identifier. An application group and a keychain group can be spelled alike and are
        // not one entity, so those are scoped to the exact type.
        if let path = identity.canonicalPath {
            return "\(type.cluster.rawValue)\u{1}path:\(path)"
        }
        // The start time is part of the id, not decoration on it. Without it two executions
        // that happened to share a number produce one string, and every id in this graph is
        // built on the promise that the same string means the same thing.
        if let process = identity.processIdentity {
            return "\(type.cluster.rawValue)\u{1}process:\(process.token)"
        }
        if let object = identity.filesystemObject {
            return "\(type.rawValue)\u{1}fsobject:\(object.deviceID):\(object.inode)"
        }
        if let identifier = identity.identifier {
            return "\(type.rawValue)\u{1}id:\(identifier)"
        }
        if let bundleIdentifier = identity.bundleIdentifier {
            return "\(type.rawValue)\u{1}bundle:\(bundleIdentifier)"
        }
        if let uuid = identity.machOUUID {
            return "\(type.rawValue)\u{1}uuid:\(uuid)"
        }
        return "\(type.rawValue)\u{1}name:\(fallback)"
    }

    /// Builds an entity, deriving its id from its identity.
    static func make(type: AnatomyEntityType, title: String, subtitle: String? = nil,
                     identity: AnatomyIdentity = .init(), attributes: [AnatomyAttribute] = [],
                     source: AnatomyAnalyzer, analysisState: AnatomyAnalysisState = .complete,
                     url: URL? = nil, bytes: Int64? = nil, memberCount: Int = 1) -> AnatomyEntity {
        AnatomyEntity(id: identifier(type: type, identity: identity, fallback: title),
                      type: type, title: title, subtitle: subtitle, identity: identity,
                      attributes: attributes, sources: [source], analysisState: analysisState,
                      url: url, bytes: bytes, memberCount: memberCount)
    }
}
