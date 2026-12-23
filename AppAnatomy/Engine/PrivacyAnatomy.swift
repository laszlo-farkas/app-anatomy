import Foundation

/// What an application says about the private data it may reach, kept strictly apart from what
/// it is allowed to reach and from what it has been seen doing.
///
/// The whole model is built around one rule, and every type here exists to hold the line:
///
///   DECLARATION is not CAPABILITY is not PERMISSION is not ACTIVITY
///
/// A usage description in Info.plist is a sentence a developer wrote. An entitlement is a
/// capability the signature carries. A permission is a decision the person using the Mac made,
/// recorded by macOS where no application can read it. Activity is something observed. Collapsing
/// any of those into "Camera Access" would be the single most misleading thing this inspector
/// could print, so nothing here offers a way to do it.
///
/// Where an answer cannot be established, the answer is Unknown. That is not a gap in the
/// feature; it is the feature refusing to guess.

// MARK: - Evidence

/// The fact behind one privacy statement, and where it was read.
///
/// Every claim on screen carries one of these. "Camera · Declared" is never shown without
/// "NSCameraUsageDescription, in Contents/Info.plist" beside it.
struct PrivacyEvidence: Sendable, Equatable, Identifiable, Codable {
    enum Kind: String, Sendable, Codable {
        case declaration = "Declaration"
        case capability = "Capability"
        case permission = "Permission"
        case activity = "Activity"
        case manifest = "Privacy Manifest"
    }

    /// Where a fact came from. `unavailable` is a real source: it records that the question was
    /// asked and that macOS offers no supported way to answer it.
    enum Source: String, Sendable, Codable {
        case infoPlist = "Info.plist"
        case codeSignature = "Code Signature"
        case privacyManifest = "Privacy Manifest"
        case systemAPI = "Supported macOS privacy API"
        case runtimeObservation = "Runtime Observation"
        case unavailable = "Unavailable to App Anatomy"
    }

    let kind: Kind
    let source: Source
    /// Bundle-relative, where a file was read. Matches the node identifiers used elsewhere.
    let location: String?
    let key: String?
    let value: String?
    let detail: String

    var id: String {
        "\(kind.rawValue)\u{1}\(source.rawValue)\u{1}\(location ?? "")\u{1}\(key ?? "")\u{1}\(detail)"
    }
}

/// How sure App Anatomy is, shown beside the source and the evidence.
enum PrivacyCertainty: String, Sendable, Codable {
    /// Read directly out of a file or a signature.
    case established = "Established"
    /// Something the app states about itself. True as a declaration, whatever the app does.
    case declared = "Declared"
    /// Could not be established here.
    case unknown = "Unknown"
    /// There is no supported way for one application to answer this about another.
    case notObservable = "Not observable"
}

/// A statement about an application's privacy metadata, with the reason attached.
///
/// Flat on purpose. A declared tracking manifest, a capability without a matching declaration and
/// an embedded analytics SDK are all worth pointing out and none of them is a fault. There is no
/// privacy score here and there will not be one: a number would let a reader skip the evidence,
/// which is the only part that is actually true.
struct PrivacyObservation: Sendable, Equatable, Identifiable, Codable {
    enum Tone: String, Sendable, Codable {
        case confirmed = "Confirmed"
        case information = "Information"
        case notable = "Worth knowing"
    }

    let tone: Tone
    let title: String
    let evidence: String
    let category: PrivacyCategory?
    var id: String { "\(tone.rawValue)\u{1}\(title)\u{1}\(evidence)" }

    init(_ tone: Tone, _ title: String, _ evidence: String, category: PrivacyCategory? = nil) {
        self.tone = tone
        self.title = title
        self.evidence = evidence
        self.category = category
    }

    var symbol: String {
        switch tone {
        case .confirmed: "checkmark.circle"
        case .information: "info.circle"
        case .notable: "eye.circle"
        }
    }
}

// MARK: - Components

/// One piece of an application that carries privacy metadata of its own.
///
/// Embedded frameworks, extensions and helpers ship their own Info.plist and their own privacy
/// manifest. A declaration found in an analytics SDK is a fact about that SDK, and saying so is
/// the difference between describing an application and accusing it.
struct PrivacyComponent: Sendable, Equatable, Identifiable, Codable {
    enum Kind: String, Sendable, Codable {
        case mainApplication = "Main App"
        case framework = "Framework"
        case appExtension = "Extension"
        case xpcService = "XPC Service"
        case helperApplication = "Helper"
        case loginItem = "Login Item"
        case plugin = "Plug-in"
        case other = "Other"

        var symbol: String {
            switch self {
            case .mainApplication: "macwindow"
            case .framework: "square.stack.3d.up"
            case .appExtension, .plugin: "puzzlepiece.extension"
            case .xpcService: "point.3.connected.trianglepath.dotted"
            case .helperApplication, .loginItem: "app.badge"
            case .other: "shippingbox"
            }
        }
    }

    /// Bundle-relative, or "." for the application itself.
    let path: String
    let name: String
    let kind: Kind
    let bundleIdentifier: String?

    var id: String { path }
    var isMain: Bool { kind == .mainApplication }
}

// MARK: - The four layers

/// Layer one: what the app says about itself, in Info.plist.
struct PrivacyDeclaration: Sendable, Equatable, Identifiable, Codable {
    let category: PrivacyCategory
    let key: String
    /// The usage description as written, unlocalized and unedited.
    let usageDescription: String
    /// Set when the catalog recognises the key. A key it does not know is still reported.
    let displayName: String
    let variant: String?
    let availability: PrivacyDefinition.Availability
    let deprecated: Bool
    let replacementKey: String?
    let isKnown: Bool
    /// Which part of the application declared it.
    let component: String
    let evidence: PrivacyEvidence

    var id: String { "\(component)\u{1}\(key)" }
    var certainty: PrivacyCertainty { .declared }
}

/// Layer two: what the signature says the code is technically able to reach.
struct PrivacyCapability: Sendable, Equatable, Identifiable, Codable {
    let category: PrivacyCategory
    let key: String
    let displayName: String
    let meaning: String
    /// A capability whose value names things, such as the applications an Apple Events exception
    /// covers or the services a pre-grant entitlement names.
    let values: [String]
    let component: String
    let evidence: PrivacyEvidence

    var id: String { "\(component)\u{1}\(key)" }
    var certainty: PrivacyCertainty { .established }
}

/// Layer three: what the person using this Mac has actually allowed.
enum PrivacyPermissionState: String, Sendable, Codable, CaseIterable {
    case granted = "Granted"
    case denied = "Denied"
    case restricted = "Restricted"
    case notDetermined = "Not Determined"
    case unknown = "Unknown"
    case unavailable = "Unavailable to App Anatomy"

    var explanation: String {
        switch self {
        case .granted: "The person using this Mac has allowed this access."
        case .denied: "The person using this Mac has refused this access."
        case .restricted: "A profile or policy decides this, not the person using this Mac."
        case .notDetermined: "Nothing has been decided yet. The app has not asked, or the answer was cleared."
        case .unknown: "The answer could not be established, so nothing is claimed either way."
        case .unavailable: "macOS offers no supported way for one application to read another's privacy decisions."
        }
    }

    var symbol: String {
        switch self {
        case .granted: "checkmark.circle"
        case .denied: "xmark.circle"
        case .restricted: "lock.circle"
        case .notDetermined: "circle.dashed"
        case .unknown, .unavailable: "questionmark.circle"
        }
    }

    var certainty: PrivacyCertainty {
        switch self {
        case .granted, .denied, .restricted, .notDetermined: .established
        case .unknown: .unknown
        case .unavailable: .notObservable
        }
    }

    /// The short form, for a line that already names what is unavailable and to whom.
    var summaryLabel: String { self == .unavailable ? "Unavailable" : rawValue }
}

struct PrivacyPermission: Sendable, Equatable, Identifiable, Codable {
    let category: PrivacyCategory
    let state: PrivacyPermissionState
    let source: PrivacyEvidence.Source
    let checkedAt: Date
    let evidence: [PrivacyEvidence]

    var id: String { category.rawValue }
    var certainty: PrivacyCertainty { state.certainty }
}

/// Layer four: what has actually been seen.
/// What the Privacy Inspector can say about network activity: that another inspector owns it.
///
/// The first thing modelled with `Determination`, and the case that showed why the model needed
/// `availableElsewhere` at all. An earlier revision of the privacy pane wrote the words "Not
/// Monitored Here" into the view, which is three different mistakes in one string: it invented a
/// wording no other pane uses, it says *not monitored* when App Anatomy does monitor this, and it
/// leaves the reader to work out where to look. None of those is possible now — the destination
/// is a value, so the interface can navigate to it, and the sentence comes from one place.
///
/// Note what this is *not*: `notMonitored`. That would mean nothing is watching, which is untrue.
/// Whether a live session happens to be running at this moment is a different question again —
/// panel ownership and runtime state are separate, and this value answers only the first.
enum PrivacyNetworkActivity {
    /// The hosts an application was observed reaching. Never counted here.
    static let observedHosts: Determination<Int> = .absent(.availableElsewhere(.network))
}

enum PrivacyActivityState: String, Sendable, Codable {
    case active = "Currently Active"
    case inactive = "Inactive"
    case observed = "Observed"
    case notObserved = "Not Observed"
    /// The honest default. Nobody is watching, so nothing can be concluded from silence.
    case notMonitored = "Not Monitored"

    var explanation: String {
        switch self {
        case .active: "Use of this resource is happening now."
        case .inactive: "Monitoring is running and this resource is not in use."
        case .observed: "Use was seen while App Anatomy was watching."
        case .notObserved: "Monitoring ran and saw nothing. That is not evidence the app never uses it."
        case .notMonitored: "App Anatomy is not watching this resource. Nothing follows from that, in either direction."
        }
    }

    var symbol: String {
        switch self {
        case .active: "record.circle"
        case .inactive: "pause.circle"
        case .observed: "eye.circle"
        case .notObserved: "eye.slash.circle"
        case .notMonitored: "minus.circle"
        }
    }

    var certainty: PrivacyCertainty {
        switch self {
        case .active, .observed, .inactive, .notObserved: .established
        case .notMonitored: .notObservable
        }
    }
}

struct PrivacyActivity: Sendable, Equatable, Identifiable, Codable {
    let category: PrivacyCategory
    let state: PrivacyActivityState
    let source: PrivacyEvidence.Source
    let component: String?
    let observedAt: Date?

    var id: String { category.rawValue }
    var certainty: PrivacyCertainty { state.certainty }
}

/// A named fact that belongs to a category without being one of the four layers: the Bonjour
/// service types a local-network declaration lists, or the applications an automation exception
/// names.
struct PrivacyFact: Sendable, Equatable, Identifiable, Codable {
    let category: PrivacyCategory
    let label: String
    let values: [String]
    let component: String
    let evidence: PrivacyEvidence

    var id: String { "\(component)\u{1}\(category.rawValue)\u{1}\(label)" }
}

// MARK: - Privacy manifests

/// A data type a privacy manifest says is collected, and what for.
struct PrivacyDataType: Sendable, Equatable, Identifiable, Codable {
    let identifier: String
    let displayName: String
    let group: String
    let linkedToUser: Bool
    let usedForTracking: Bool
    let purposes: [String]
    let isKnown: Bool

    var id: String { identifier }
}

/// A required-reason API category a manifest declares, with the codes it gives.
struct RequiredReasonAPI: Sendable, Equatable, Identifiable, Codable {
    struct Reason: Sendable, Equatable, Identifiable, Codable {
        let code: String
        /// nil where the catalog has no entry. The code is shown alone rather than beside a guess.
        let explanation: String?
        var id: String { code }
    }

    let identifier: String
    let displayName: String
    let reasons: [Reason]
    let isKnown: Bool

    var id: String { identifier }
}

/// One `PrivacyInfo.xcprivacy`, parsed.
///
/// A manifest is a declaration and only a declaration. "Tracking: Yes" means the developer wrote
/// that down, not that anybody was tracked; "Tracking: No" means the same in the other direction.
struct PrivacyManifest: Sendable, Equatable, Identifiable, Codable {
    /// Bundle-relative path of the manifest file.
    let path: String
    /// The component that ships it.
    let component: String
    let componentKind: PrivacyComponent.Kind
    let tracking: Bool?
    let trackingDomains: [String]
    let collectedDataTypes: [PrivacyDataType]
    let requiredReasonAPIs: [RequiredReasonAPI]
    /// Keys in the file this build does not recognise, kept rather than dropped.
    let unknownKeys: [String]
    let issue: String?

    var id: String { path }
    var isMainApplication: Bool { componentKind == .mainApplication }
}

/// The manifests of an application and everything it embeds, added up.
///
/// Aggregation is reporting, never attribution: a tracking declaration inside an embedded SDK is
/// reported as a tracking declaration inside that SDK. The app is not said to track anybody.
struct PrivacyManifestAggregate: Sendable, Equatable, Codable {
    let manifestCount: Int
    let componentsWithoutManifest: [String]
    let trackingDeclaredBy: [String]
    let trackingDomains: [String: [String]]
    let collectedDataTypes: [String: [String]]
    let requiredReasonAPIs: [String: [String]]

    var declaresTracking: Bool { !trackingDeclaredBy.isEmpty }
    var trackingDomainCount: Int { trackingDomains.count }
    var collectedDataTypeCount: Int { collectedDataTypes.count }
    var requiredReasonAPICount: Int { requiredReasonAPIs.count }

    static let empty = PrivacyManifestAggregate(manifestCount: 0, componentsWithoutManifest: [],
                                                trackingDeclaredBy: [], trackingDomains: [:],
                                                collectedDataTypes: [:], requiredReasonAPIs: [:])
}

// MARK: - One category, all four layers

/// Everything known about one privacy area, with the layers kept visibly separate.
struct PrivacyCategorySummary: Sendable, Equatable, Identifiable, Codable {
    enum DeclarationState: String, Sendable, Codable {
        case present = "Present"
        case notPresent = "Not Present"
        /// macOS has no Info.plist key for this area at all.
        case notApplicable = "Not applicable"

        /// The one-word form the summary list uses.
        var summary: String {
            switch self {
            case .present: "Declared"
            case .notPresent: "Not Declared"
            case .notApplicable: "Not applicable"
            }
        }
    }

    enum CapabilityState: String, Sendable, Codable {
        case available = "Available"
        case notDetected = "No additional entitlement detected"
    }

    let category: PrivacyCategory
    let declarations: [PrivacyDeclaration]
    let capabilities: [PrivacyCapability]
    let permission: PrivacyPermission
    let activity: PrivacyActivity
    let facts: [PrivacyFact]
    /// Named parts of the area, each declared or not: Location's When In Use and Always,
    /// Photos' read and add-only.
    let variants: [Variant]

    struct Variant: Sendable, Equatable, Identifiable, Codable {
        let name: String
        let key: String
        let declared: Bool
        let deprecated: Bool
        var id: String { key }
        var state: String { declared ? "Declared" : "Not Declared" }
    }

    var id: String { category.rawValue }

    var declarationState: DeclarationState {
        if !declarations.isEmpty { return .present }
        return category.usesUsageDescriptions ? .notPresent : .notApplicable
    }

    var capabilityState: CapabilityState { capabilities.isEmpty ? .notDetected : .available }

    /// Whether this area is worth a reader's attention at all, which is what decides the order
    /// of the summary list. Nothing here is a ranking of risk.
    var hasAnything: Bool { !declarations.isEmpty || !capabilities.isEmpty || !facts.isEmpty }

    /// The usage description to show first: the main application's, where there is one.
    var primaryUsageDescription: String? {
        let described = declarations.filter { !$0.usageDescription.isEmpty }
        return (described.first { $0.component == "." } ?? described.first)?.usageDescription
    }
}

// MARK: - The whole thing

/// The counts in the summary band. Counts, never a score.
struct PrivacySummary: Sendable, Equatable, Codable {
    let declarations: Int
    let capabilities: Int
    let grantedPermissions: Int
    let deniedPermissions: Int
    let unknownPermissions: Int
    let observedActivity: Int
    let manifests: Int
    let trackingDomains: Int
    let collectedDataTypes: Int
    let requiredReasonAPIs: Int
    let components: Int
}

struct PrivacyInspection: Sendable, Equatable {
    let url: URL
    let name: String
    let bundleIdentifier: String?
    let version: String?
    /// Every category, always, in catalog order. An area with nothing in it is an answer.
    let categories: [PrivacyCategorySummary]
    let components: [PrivacyComponent]
    let manifests: [PrivacyManifest]
    let aggregate: PrivacyManifestAggregate
    let observations: [PrivacyObservation]
    let evidence: [PrivacyEvidence]
    /// What could not be read. Never silently dropped.
    let issues: [String]
    /// Set when the component scan hit its ceiling, so the counts are known to be partial.
    let truncated: Bool
    let inspectedAt: Date
    /// A declaration comparison needs a fully visited inventory, not merely a nontruncated count.
    var declarationInventoryComplete = false

    func category(_ category: PrivacyCategory) -> PrivacyCategorySummary? {
        categories.first { $0.category == category }
    }

    var declarations: [PrivacyDeclaration] { categories.flatMap(\.declarations) }
    var capabilities: [PrivacyCapability] { categories.flatMap(\.capabilities) }

    /// The areas with something in them, which is what the summary list leads with.
    var declaredCategories: [PrivacyCategorySummary] { categories.filter(\.hasAnything) }

    var summary: PrivacySummary {
        PrivacySummary(
            declarations: declarations.count,
            capabilities: capabilities.count,
            grantedPermissions: categories.count { $0.permission.state == .granted },
            deniedPermissions: categories.count { $0.permission.state == .denied },
            unknownPermissions: categories.count {
                $0.permission.state == .unknown || $0.permission.state == .unavailable
            },
            observedActivity: categories.count {
                $0.activity.state == .active || $0.activity.state == .observed
            },
            manifests: manifests.count,
            trackingDomains: aggregate.trackingDomainCount,
            collectedDataTypes: aggregate.collectedDataTypeCount,
            requiredReasonAPIs: aggregate.requiredReasonAPICount,
            components: components.count)
    }

    /// Which components declared a given area, for the cross-component map.
    func declaredBy(_ category: PrivacyCategory) -> [String] {
        var names: [String] = []
        for declaration in self.category(category)?.declarations ?? [] where !names.contains(declaration.component) {
            names.append(declaration.component)
        }
        return names
    }

    /// The name a component is shown under. "." is the application itself.
    func componentName(_ path: String) -> String {
        components.first { $0.path == path }?.name ?? path
    }
}


extension PrivacyInspection {
    func archivePresentation(memberPath: String) -> PrivacyInspection {
        var address = URLComponents()
        address.scheme = "app-anatomy-archive"
        address.path = "/" + memberPath
        return PrivacyInspection(url: address.url ?? URL(string: "app-anatomy-archive:unavailable")!,
            name: name, bundleIdentifier: bundleIdentifier, version: version, categories: categories,
            components: components, manifests: manifests, aggregate: aggregate, observations: observations,
            evidence: evidence, issues: issues.map { $0.replacingOccurrences(of: url.path, with: memberPath) },
            truncated: truncated, inspectedAt: inspectedAt, declarationInventoryComplete: declarationInventoryComplete)
    }
}
