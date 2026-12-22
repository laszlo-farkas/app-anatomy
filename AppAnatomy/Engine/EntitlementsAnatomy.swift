import Foundation

/// What a signature says this code is entitled to do, taken apart per component.
///
/// The model exists to answer one question — *what capabilities does this application have, and
/// which part of it has them* — without ever answering a different one by accident. Four ideas
/// are kept apart here and nothing in this file offers a way to collapse them:
///
///   CAPABILITY is not DECLARATION is not PERMISSION is not BEHAVIOUR
///
/// An entitlement is a capability sealed into a signature. A usage description in Info.plist is
/// a declaration a developer wrote. A permission is a decision the person using this Mac made.
/// Behaviour is something observed. "Apple Events: Allowed" means the signature carries the
/// entitlement — it does not mean the person granted automation access, and it does not mean the
/// application has ever controlled anything.
///
/// Entitlements differ between the parts of an application, which is why nothing here is stored
/// at application level alone. A sandboxed app can ship an unsandboxed helper; a main executable
/// with no network entitlement can ship an XPC service that has one. Every value below carries
/// the component it was read from.
///
/// There is no score. The vocabulary is Enabled, Disabled, Present, Not Present, Configured and
/// Unknown, and the observations are statements with their evidence attached — never Dangerous,
/// never Unsafe, and never a number that lets a reader skip the evidence.

// MARK: - State

/// What an entitlement is doing, in the one word that fits it.
///
/// Not a Boolean, because most entitlements are not Booleans. An App Group entitlement carries
/// a list; a team identifier carries a string; an environment carries a name. Forcing those into
/// yes-or-no is how an inspector ends up printing "Application Groups: No" beside two configured
/// groups.
enum EntitlementState: String, Sendable, Codable, CaseIterable {
    /// A Boolean entitlement set to true.
    case enabled = "Enabled"
    /// A Boolean entitlement set to false. Present and switched off is not the same as absent.
    case disabled = "Disabled"
    /// Present, with a value that is neither a yes nor a configuration — an empty list, say.
    case present = "Present"
    /// The key is not in the entitlements at all.
    case notPresent = "Not Present"
    /// Present and carrying values: identifiers, paths, services, domains.
    case configured = "Configured"
    /// Present with a value this build could not read.
    case unknown = "Unknown"

    /// The state of one value, read without assuming its type.
    init(_ value: PlistValue?) {
        switch value {
        case nil: self = .notPresent
        case .boolean(let enabled): self = enabled ? .enabled : .disabled
        case .array(let values): self = values.isEmpty ? .present : .configured
        case .dictionary(let values): self = values.isEmpty ? .present : .configured
        case .string(let text): self = text.isEmpty ? .present : .configured
        case .number, .date, .data: self = .configured
        case .unknown: self = .unknown
        }
    }

    /// Whether the capability is actually asked for. An entitlement set to false is not.
    var isRequested: Bool { self == .enabled || self == .configured || self == .present }

    var symbol: String {
        switch self {
        case .enabled: "checkmark.circle.fill"
        case .configured: "list.bullet.circle.fill"
        case .present: "circle.fill"
        case .disabled: "minus.circle"
        case .notPresent: "circle.dashed"
        case .unknown: "questionmark.circle"
        }
    }
}

// MARK: - Evidence

/// The fact behind one statement about a capability, and where it was read.
///
/// Every interpreted line on screen carries one of these, so "App Sandbox · Enabled" is never
/// shown without `com.apple.security.app-sandbox = true, from the code signature entitlements`
/// beside it. The source matters as much as the value: an entitlement is not an Info.plist key,
/// and a reader who confuses the two draws the wrong conclusion from both.
struct EntitlementEvidence: Sendable, Equatable, Identifiable, Codable {
    enum Source: String, Sendable, Codable {
        /// The entitlements sealed into the code signature. Where nearly everything here is read.
        case codeSignature = "Code Signature Entitlements"
        /// Read from the signature itself rather than from its entitlements — the team
        /// identifier the certificate names, for instance.
        case signature = "Code Signature"
        /// Derived by comparing components of the same application.
        case comparison = "Component Comparison"
    }

    let source: Source
    /// The component the fact was read from. "." is the application itself.
    let component: String
    let key: String?
    let value: String?
    let detail: String

    var id: String { "\(source.rawValue)\u{1}\(component)\u{1}\(key ?? "")\u{1}\(detail)" }
}

// MARK: - Observations

/// A statement about an application's capabilities with the reason attached, and without alarm.
///
/// Library validation disabled, JIT allowed, a debug entitlement in a distribution build: all
/// worth pointing out, none of them a finding against the application. The wording has to keep
/// being able to say so — `allow-jit` is how a browser runs JavaScript, and an inspector that
/// called it a vulnerability would be wrong about every browser ever shipped.
struct EntitlementObservation: Sendable, Equatable, Identifiable, Codable {
    enum Tone: String, Sendable, Codable {
        /// A property worth confirming out loud.
        case confirmed = "Confirmed"
        /// A fact with no judgement attached.
        case information = "Information"
        /// Worth a reader's attention. Never a verdict.
        case notable = "Worth knowing"
    }

    let tone: Tone
    let title: String
    let evidence: String
    /// The component this is about, where it is about one. Nil when it is about the whole app.
    let component: String?
    let category: EntitlementCategory?

    var id: String { "\(tone.rawValue)\u{1}\(title)\u{1}\(component ?? "")\u{1}\(evidence)" }

    init(_ tone: Tone, _ title: String, _ evidence: String,
         component: String? = nil, category: EntitlementCategory? = nil) {
        self.tone = tone
        self.title = title
        self.evidence = evidence
        self.component = component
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

// MARK: - One entitlement, interpreted

/// One entitlement as it was found, and what this build can say about it.
///
/// Both levels are always kept: the interpretation for a reader, and the raw key and value for
/// one who wants to check the interpretation. An entry with no catalog definition still appears,
/// with `isKnown` false and its raw value intact — dropping it would make the inspector quietly
/// wrong every time Apple adds a capability.
struct InspectedEntitlement: Sendable, Equatable, Identifiable, Codable {
    /// Bundle-relative path of the component that carries it. "." is the application itself.
    let component: String
    let key: String
    let value: PlistValue
    let state: EntitlementState
    let displayName: String
    let category: EntitlementCategory
    /// What it means. Nil where the catalog has no entry and nothing true can be said.
    let meaning: String?
    /// When carrying it is ordinary. Nil rather than filler.
    let securityContext: String?
    let classification: EntitlementClassification
    /// Worth a reader's attention. Never a fault.
    let securityRelevant: Bool
    /// The strings the value names, where it names any: groups, paths, containers, domains.
    let values: [String]
    /// Set where the value is not the shape the catalog expects, so the mismatch is reported
    /// rather than read as a false.
    let valueMismatch: String?
    let documentation: String?
    let evidence: EntitlementEvidence

    var id: String { "\(component)\u{1}\(key)" }

    var isKnown: Bool { classification == .known }
    /// The raw value as a reader would type it back in.
    var rawDisplay: String { value.display }
    var valueKind: String { value.typeName }

    /// Whether this row matches a search. Key, name and values, so searching "network" finds
    /// the client entitlement, the server entitlement and the network extension.
    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        let needle = query.lowercased()
        return key.lowercased().contains(needle)
            || displayName.lowercased().contains(needle)
            || category.rawValue.lowercased().contains(needle)
            || values.contains { $0.lowercased().contains(needle) }
            || (meaning?.lowercased().contains(needle) ?? false)
    }
}

// MARK: - Availability


// MARK: - Components

/// One separately signed piece of an application, with the entitlements it carries.
struct EntitlementsComponent: Sendable, Equatable, Identifiable, Codable {
    enum Kind: String, Sendable, Codable {
        case mainApplication = "Main App"
        case mainExecutable = "Main Executable"
        case framework = "Framework"
        case helperApplication = "Helper App"
        case xpcService = "XPC Service"
        case appExtension = "App Extension"
        case plugin = "Plug-in"
        case loginItem = "Login Item"
        case library = "Library"
        case tool = "Command Line Tool"
        case other = "Nested Code"

        init(_ type: NestedCodeSignature.ComponentType) {
            switch type {
            case .mainExecutable: self = .mainExecutable
            case .framework: self = .framework
            case .helperApplication: self = .helperApplication
            case .xpcService: self = .xpcService
            case .appExtension: self = .appExtension
            case .plugin: self = .plugin
            case .loginItem: self = .loginItem
            case .library: self = .library
            case .tool: self = .tool
            case .other: self = .other
            }
        }

        /// Whether this kind of component is something that runs as a process of its own.
        ///
        /// A framework, a library and a plug-in are loaded *into* somebody else's process and
        /// run in whatever sandbox that process has. Asking whether one is sandboxed is asking
        /// the wrong question, and a policy that did would flag every shipped framework.
        var isProcess: Bool {
            switch self {
            case .mainApplication, .mainExecutable, .helperApplication, .xpcService,
                 .appExtension, .loginItem, .tool: true
            case .framework, .library, .plugin, .other: false
            }
        }

        /// Whether this kind of component is a bundle, which is what can contain other code.
        var isBundle: Bool {
            switch self {
            case .mainApplication, .framework, .helperApplication, .xpcService,
                 .appExtension, .plugin, .loginItem: true
            case .mainExecutable, .library, .tool, .other: false
            }
        }

        var symbol: String {
            switch self {
            case .mainApplication: "macwindow"
            case .mainExecutable: "terminal"
            case .framework: "shippingbox"
            case .helperApplication, .loginItem: "app.badge"
            case .xpcService: "arrow.left.arrow.right.square"
            case .appExtension, .plugin: "puzzlepiece.extension"
            case .library: "books.vertical"
            case .tool: "wrench.and.screwdriver"
            case .other: "doc"
            }
        }
    }

    /// Bundle-relative, or "." for the application itself. Matches the node identifiers used
    /// everywhere else in App Anatomy.
    let path: String
    let name: String
    let kind: Kind
    /// What this component's signature was found to entitle it to.
    ///
    /// A determination rather than a list and a separate availability flag, because the two
    /// were always one answer: a component with no entitlements and a component whose signature
    /// could not be read both had an empty list, and only the flag beside it said which. Now the
    /// empty list means exactly one thing — read, and there are none.
    let determination: Determination<[InspectedEntitlement]>
    /// The entitlement dictionary as XML, for a reader who wants the bytes.
    let rawEntitlements: String?
    /// Read from this component's own signing flags, not from an entitlement, and not
    /// inherited from the application around it. A sandboxed app can ship a helper whose
    /// runtime is not hardened, and that difference is the reason components are read at all.
    let hardenedRuntime: EvidenceState
    /// The team this component's own signature names.
    let teamIdentifier: String?
    /// What went wrong, where something did. Never silently dropped.
    let issue: String?

    var id: String { path }
    var isMain: Bool { kind == .mainApplication }

    /// What was read, or nothing where there was no answer.
    ///
    /// Every interpretation below is a question about entitlements that exist, and none of them
    /// changes its answer between "there are none" and "we could not look" — they all yield
    /// nothing either way. Anything that has to tell those apart asks `determination`, and the
    /// interface always does.
    var entitlements: [InspectedEntitlement] { determination.value ?? [] }

    /// Whether the question was answered at all.
    var wasRead: Bool { determination.isKnown }

    /// What to show where one phrase has to stand for the answer.
    ///
    /// "None" and "Access Restricted" are both short, and they are not the same sentence. Every
    /// place that used to write its own version of this — three in the export alone — now asks
    /// here, which is how the wording stopped being able to drift.
    var summary: String {
        switch determination {
        case let .known(entitlements, _): entitlements.isEmpty ? "None" : "\(entitlements.count)"
        case let .absent(absence): absence.label
        }
    }

    /// Whether there is no signature to carry entitlements, so requiring any of this component
    /// is asking the wrong question rather than finding a fault.
    var carriesNoSignature: Bool { determination.absence?.reason == .notApplicable }

    /// Whether the question could not be answered — which is not the same as answered with
    /// nothing, and not the same as there being nothing to ask.
    var couldNotBeRead: Bool {
        determination.absence.map { $0.reason != .notApplicable } ?? false
    }

    /// The name alone, for a control too narrow to hold a bundle-relative path.
    var shortName: String {
        isMain ? name : (path.split(separator: "/").last.map(String.init) ?? path)
    }

    /// The entitlements by key, which is how every interpretation below reads them.
    var values: [String: PlistValue] {
        Dictionary(entitlements.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    func state(of key: String) -> EntitlementState { EntitlementState(values[key]) }

    func entitlement(_ key: String) -> InspectedEntitlement? { entitlements.first { $0.key == key } }

    /// The strings one entitlement names, or an empty list.
    func strings(_ key: String) -> [String] { entitlement(key)?.values ?? [] }

    var securityRelevant: [InspectedEntitlement] {
        entitlements.filter { $0.securityRelevant && $0.state.isRequested }
    }

    var unknownEntitlements: [InspectedEntitlement] { entitlements.filter { !$0.isKnown } }

    func entitlements(in category: EntitlementCategory) -> [InspectedEntitlement] {
        entitlements.filter { $0.category == category }
    }

    /// Every category this component actually has entitlements in, in catalog order.
    var categories: [EntitlementCategory] {
        EntitlementCategory.allCases.filter { category in
            entitlements.contains { $0.category == category }
        }
    }
}

// MARK: - The interpreted views of one component

/// The headline capabilities, for a reader who should not have to start with plist keys.
struct EntitlementsOverview: Sendable, Equatable, Codable {
    let sandbox: EntitlementState
    let networkClient: EntitlementState
    let networkServer: EntitlementState
    /// The strongest user-selected file grant, in words: "Read / Write", "Read Only", "None".
    let userSelectedFiles: String
    let applicationGroups: Int
    let keychainGroups: Int
    let appleEvents: EntitlementState
    let hardenedRuntimeExceptions: Int
    let temporaryExceptions: Int
    let total: Int
}

/// What a sandbox has been shaped to allow, when there is one.
///
/// Only meaningful where the sandbox entitlement is set. A file entitlement in code that is not
/// sandboxed grants nothing, and showing a sandbox profile for such code would imply a
/// restriction that is not there.
struct SandboxProfile: Sendable, Equatable, Codable {
    struct Grant: Sendable, Equatable, Identifiable, Codable {
        let name: String
        /// "Read / Write", "Read Only", "Allowed", "Not Granted" — the words a reader wants.
        let access: String
        let state: EntitlementState
        /// The key the access was read from, so the row can be checked.
        let key: String?
        var id: String { name }
    }

    let enabled: EntitlementState
    let inherited: Bool
    let fileAccess: [Grant]
    let devices: [Grant]
    let networkClient: EntitlementState
    let networkServer: EntitlementState
    let applicationGroups: [String]
    let keychainGroups: [String]
}

/// A sandbox exception naming things outside the container.
///
/// Reported as present with the paths or names it lists, and classified as security relevant —
/// which means worth reading, not wrong. Apple asks developers to justify these, and plenty of
/// them are justified.
struct TemporarySandboxException: Sendable, Equatable, Identifiable, Codable {
    let key: String
    let displayName: String
    let values: [String]
    let component: String
    var id: String { "\(component)\u{1}\(key)" }
}

/// The Hardened Runtime and the exceptions this signature asks for.
///
/// The exceptions are shown inside their runtime context on purpose. "JIT allowed" on its own
/// says nothing; "Hardened Runtime enabled, with a JIT exception" is the fact, and the
/// difference between the two is whether the reader can tell what was relaxed from what.
struct HardenedRuntimeProfile: Sendable, Equatable, Codable {
    struct Exception: Sendable, Equatable, Identifiable, Codable {
        let key: String
        let displayName: String
        let state: EntitlementState
        let meaning: String
        var id: String { key }
        var isRequested: Bool { state.isRequested }
    }

    /// Read from the signing flags rather than from an entitlement, and Unknown where the
    /// signature was not read.
    let enabled: EvidenceState
    let exceptions: [Exception]

    var requested: [Exception] { exceptions.filter(\.isRequested) }
    var requestedCount: Int { requested.count }

    /// The one-line summary §19 asks for: the runtime state and what it lets through.
    var summary: String {
        switch enabled {
        case .yes:
            requested.isEmpty
                ? "Hardened Runtime, with no exceptions requested"
                : "Hardened Runtime, with \(requested.count) exception\(requested.count == 1 ? "" : "s") requested"
        case .no:
            requested.isEmpty
                ? "Hardened Runtime not enabled"
                : "Hardened Runtime not enabled, and \(requested.count) runtime exception entitlement\(requested.count == 1 ? "" : "s") present"
        case .unknown:
            "Hardened Runtime could not be established"
        }
    }
}

/// System-level capabilities: the ones that extend the operating system rather than the app.
struct SystemCapabilities: Sendable, Equatable, Codable {
    let systemExtensionInstall: EntitlementState
    let endpointSecurity: EntitlementState
    let networkExtension: EntitlementState
    /// The provider types the network extension entitlement names, in words where known.
    let networkExtensionTypes: [String]
    /// The raw strings, kept beside the interpreted names.
    let networkExtensionRawTypes: [String]
    let driverKit: EntitlementState
    let driverKitFamilies: [String]
    let virtualization: EntitlementState

    var hasAny: Bool {
        [systemExtensionInstall, endpointSecurity, networkExtension, driverKit, virtualization]
            .contains { $0.isRequested }
    }
}

/// The iCloud configuration, as configured rather than as used.
///
/// Nothing here asks iCloud anything. No account is read, no container is contacted; these are
/// the identifiers the signature was provisioned with.
struct ICloudConfiguration: Sendable, Equatable, Codable {
    let state: EntitlementState
    let containers: [String]
    let documentContainers: [String]
    let services: [String]
    let keyValueStore: String?
    let environment: String?

    var usesCloudKit: Bool { services.contains { $0.caseInsensitiveCompare("CloudKit") == .orderedSame } }
    var hasAny: Bool {
        !containers.isEmpty || !documentContainers.isEmpty || !services.isEmpty || keyValueStore != nil
    }
}

/// The identifiers the provisioning gave this code, broken into their parts.
struct EntitlementIdentifiers: Sendable, Equatable, Codable {
    /// `ABCDE12345.com.example.app`, as it appears.
    let applicationIdentifier: String?
    /// The team prefix from the application identifier.
    let teamPrefix: String?
    /// The bundle identifier from the application identifier.
    let bundleIdentifier: String?
    /// `com.apple.developer.team-identifier`, which is a separate key.
    let teamIdentifier: String?
    /// The team the signature itself names, for the comparison §29 asks for.
    let signatureTeamIdentifier: String?
    let pushEnvironment: String?
    let associatedDomains: [String]

    /// Whether the entitlement and the signature name different teams.
    ///
    /// A fact, not a fault. Provisioning and signing are two steps and there are legitimate
    /// reasons for them to differ; the verification engine decides what that means, not this.
    var teamIdentifiersDiffer: Bool {
        guard let entitlement = teamIdentifier ?? teamPrefix, let signature = signatureTeamIdentifier else {
            return false
        }
        return entitlement != signature
    }

    var hasAny: Bool {
        applicationIdentifier != nil || teamIdentifier != nil || pushEnvironment != nil
            || !associatedDomains.isEmpty
    }
}

// MARK: - Relationships

/// A capability two or more components share, and the identifier that proves it.
///
/// This is where the entitlements feature stops being a list and becomes evidence for the rest
/// of App Anatomy. Two components naming the same App Group share a container on disk; two
/// naming the same Keychain group can read each other's secrets; two under the same team prefix
/// were provisioned together. The Uninstall inspector can use the first of those to prove that
/// `~/Library/Group Containers/group.com.example.shared` belongs to this application rather than
/// resembling it.
struct EntitlementRelationship: Sendable, Equatable, Identifiable, Codable {
    enum Kind: String, Sendable, Codable {
        case applicationGroup = "Application Group"
        case keychainGroup = "Keychain Access Group"
        case iCloudContainer = "iCloud Container"
        case teamPrefix = "Team Prefix"
        case identifierNamespace = "Identifier Namespace"

        var symbol: String {
            switch self {
            case .applicationGroup: "square.stack.3d.down.right"
            case .keychainGroup: "key"
            case .iCloudContainer: "icloud"
            case .teamPrefix: "person.badge.shield.checkmark"
            case .identifierNamespace: "at"
            }
        }

        /// What sharing this kind of identifier actually means.
        var meaning: String {
            switch self {
            case .applicationGroup:
                "Components naming the same group share a container under ~/Library/Group Containers."
            case .keychainGroup:
                "Components naming the same group can read and write the same keychain items."
            case .iCloudContainer:
                "Components naming the same container are configured against the same iCloud storage."
            case .teamPrefix:
                "Components provisioned under the same team prefix come from the same developer account."
            case .identifierNamespace:
                "Components whose identifiers share a namespace were built as parts of one application."
            }
        }
    }

    let kind: Kind
    /// The identifier itself: the group name, the container, the team prefix.
    let identifier: String
    /// Component paths that name it, in bundle order.
    let members: [String]
    let entitlementKey: String
    let evidence: EntitlementEvidence

    var id: String { "\(kind.rawValue)\u{1}\(identifier)" }
    /// Whether more than one component names it, which is what makes it a relationship rather
    /// than a fact about one component.
    var isShared: Bool { members.count > 1 }
}

// MARK: - Counts

/// The summary band. Counts, never a score.
struct EntitlementsSummary: Sendable, Equatable, Codable {
    let components: Int
    let componentsWithEntitlements: Int
    let totalEntitlements: Int
    let distinctKeys: Int
    let knownKeys: Int
    let unknownKeys: Int
    let securityRelevant: Int
    let applicationGroups: Int
    let keychainGroups: Int
    let temporaryExceptions: Int
    let sharedRelationships: Int
}

// MARK: - The whole thing

/// Every capability an application and everything it ships was signed with.
struct EntitlementsInspection: Sendable, Equatable {
    let url: URL
    let name: String
    let bundleIdentifier: String?
    let version: String?
    /// The team the main bundle's signature names, for the identifier comparison.
    let signatureTeamIdentifier: String?
    let hardenedRuntime: EvidenceState
    /// Main application first, then nested code in bundle order.
    let components: [EntitlementsComponent]
    let relationships: [EntitlementRelationship]
    let observations: [EntitlementObservation]
    /// What could not be read. Never silently dropped.
    let issues: [String]
    /// Components that bear no executable, and were therefore never asked what they are
    /// entitled to do.
    ///
    /// Counted rather than listed as results, because an entitlement row for a directory of
    /// images is an answer to a question nobody asked. Kept rather than dropped, because
    /// silently narrowing a scan is its own kind of dishonesty — a reader can see that six
    /// things were left out and why.
    var nonCodeComponents: [String] = []
    /// Set when the component scan hit its ceiling, so the counts are known to be partial.
    let truncated: Bool
    let inspectedAt: Date

    var main: EntitlementsComponent? { components.first { $0.isMain } ?? components.first }

    func component(_ path: String) -> EntitlementsComponent? { components.first { $0.path == path } }

    /// The name a component is shown under. "." is the application itself.
    func componentName(_ path: String) -> String {
        components.first { $0.path == path }?.name ?? path
    }

    var allEntitlements: [InspectedEntitlement] { components.flatMap(\.entitlements) }

    /// Every distinct key in the whole application, with the components that carry it.
    var keyMap: [(key: String, components: [String])] {
        var order: [String] = []
        var map: [String: [String]] = [:]
        for entitlement in allEntitlements {
            if map[entitlement.key] == nil { order.append(entitlement.key) }
            map[entitlement.key, default: []].append(entitlement.component)
        }
        return order.sorted().map { ($0, map[$0] ?? []) }
    }

    /// The relationships more than one component takes part in — the cross-component map.
    var sharedRelationships: [EntitlementRelationship] { relationships.filter(\.isShared) }

    var securityRelevant: [InspectedEntitlement] { components.flatMap(\.securityRelevant) }

    var unknownEntitlements: [InspectedEntitlement] { components.flatMap(\.unknownEntitlements) }

    /// Every temporary sandbox exception in the application, whichever component carries it.
    var temporaryExceptions: [TemporarySandboxException] {
        allEntitlements
            .filter { $0.key.hasPrefix(EntitlementCatalog.temporaryExceptionPrefix) && $0.state.isRequested }
            .map { TemporarySandboxException(key: $0.key, displayName: $0.displayName,
                                             values: $0.values, component: $0.component) }
    }

    var summary: EntitlementsSummary {
        let all = allEntitlements
        return EntitlementsSummary(
            components: components.count,
            componentsWithEntitlements: components.count { !$0.entitlements.isEmpty },
            totalEntitlements: all.count,
            distinctKeys: Set(all.map(\.key)).count,
            knownKeys: Set(all.filter(\.isKnown).map(\.key)).count,
            unknownKeys: Set(all.filter { !$0.isKnown }.map(\.key)).count,
            securityRelevant: securityRelevant.count,
            applicationGroups: relationships.count { $0.kind == .applicationGroup },
            keychainGroups: relationships.count { $0.kind == .keychainGroup },
            temporaryExceptions: temporaryExceptions.count,
            sharedRelationships: sharedRelationships.count)
    }
}

// MARK: - Derived views, computed from a component

extension EntitlementsComponent {
    /// The headline capabilities §2 puts at the top of the pane.
    var overview: EntitlementsOverview {
        EntitlementsOverview(
            sandbox: state(of: EntitlementCatalog.sandboxKey),
            networkClient: state(of: EntitlementCatalog.networkClientKey),
            networkServer: state(of: EntitlementCatalog.networkServerKey),
            userSelectedFiles: userSelectedFileAccess,
            applicationGroups: strings(EntitlementCatalog.applicationGroupsKey).count,
            keychainGroups: strings(EntitlementCatalog.keychainGroupsKey).count,
            appleEvents: state(of: EntitlementCatalog.appleEventsKey),
            hardenedRuntimeExceptions: EntitlementCatalog.hardenedRuntimeKeys
                .count { state(of: $0).isRequested },
            temporaryExceptions: entitlements
                .count { $0.key.hasPrefix(EntitlementCatalog.temporaryExceptionPrefix) && $0.state.isRequested },
            total: entitlements.count)
    }

    /// The strongest user-selected file grant, in words. Read / write implies read.
    var userSelectedFileAccess: String {
        if state(of: "com.apple.security.files.user-selected.read-write").isRequested { return "Read / Write" }
        if state(of: "com.apple.security.files.user-selected.read-only").isRequested { return "Read Only" }
        return "Not Granted"
    }

    /// What the sandbox has been shaped to allow.
    func sandboxProfile() -> SandboxProfile {
        let files = EntitlementCatalog.fileAccessAreas.map { area -> SandboxProfile.Grant in
            let readWrite = state(of: area.readWrite)
            let readOnly = state(of: area.readOnly)
            if readWrite.isRequested {
                return .init(name: area.name, access: "Read / Write", state: readWrite, key: area.readWrite)
            }
            if readOnly.isRequested {
                return .init(name: area.name, access: "Read Only", state: readOnly, key: area.readOnly)
            }
            return .init(name: area.name, access: "Not Granted", state: .notPresent, key: nil)
        }
        let devices = EntitlementCatalog.deviceAreas.map { area -> SandboxProfile.Grant in
            let state = state(of: area.key)
            return .init(name: area.name, access: state.isRequested ? "Allowed" : "Not Granted",
                         state: state, key: state == .notPresent ? nil : area.key)
        }
        return SandboxProfile(
            enabled: state(of: EntitlementCatalog.sandboxKey),
            inherited: state(of: EntitlementCatalog.inheritKey).isRequested,
            fileAccess: files,
            devices: devices,
            networkClient: state(of: EntitlementCatalog.networkClientKey),
            networkServer: state(of: EntitlementCatalog.networkServerKey),
            applicationGroups: strings(EntitlementCatalog.applicationGroupsKey),
            keychainGroups: strings(EntitlementCatalog.keychainGroupsKey))
    }

    /// The Hardened Runtime exceptions this component asks for, present and absent alike.
    ///
    /// The runtime state comes from the component's own signing flags rather than from an
    /// entitlement, which is why the two are shown together: an exception entitlement in code
    /// whose runtime is not hardened relaxes a restriction that was never applied.
    var hardenedRuntimeProfile: HardenedRuntimeProfile {
        let exceptions = EntitlementCatalog.hardenedRuntimeKeys.map { key -> HardenedRuntimeProfile.Exception in
            let definition = EntitlementCatalog.definition(for: key)
            return .init(key: key,
                         displayName: definition?.displayName ?? EntitlementCatalog.inferredName(of: key),
                         state: state(of: key),
                         meaning: definition?.meaning ?? "")
        }
        return HardenedRuntimeProfile(enabled: hardenedRuntime, exceptions: exceptions)
    }

    /// The system-level capabilities, with the network extension provider types read out.
    var systemCapabilities: SystemCapabilities {
        let rawTypes = strings(EntitlementCatalog.networkExtensionKey)
        let families = entitlements
            .filter { $0.key.hasPrefix("com.apple.developer.driverkit.family.") && $0.state.isRequested }
            .map(\.displayName)
        let driverKit: EntitlementState = {
            let direct = state(of: "com.apple.developer.driverkit")
            if direct.isRequested { return direct }
            let transports = entitlements.filter {
                $0.key.hasPrefix("com.apple.developer.driverkit") && $0.state.isRequested
            }
            return transports.isEmpty ? direct : .configured
        }()
        let virtualization: EntitlementState = {
            for key in ["com.apple.security.hypervisor", "com.apple.vm.hypervisor", "com.apple.security.virtualization"] {
                let state = state(of: key)
                if state.isRequested { return state }
            }
            return .notPresent
        }()
        return SystemCapabilities(
            systemExtensionInstall: state(of: EntitlementCatalog.systemExtensionKey),
            endpointSecurity: state(of: EntitlementCatalog.endpointSecurityKey),
            networkExtension: state(of: EntitlementCatalog.networkExtensionKey),
            networkExtensionTypes: rawTypes.map { EntitlementCatalog.networkExtensionProvider($0) ?? $0 },
            networkExtensionRawTypes: rawTypes,
            driverKit: driverKit,
            driverKitFamilies: families,
            virtualization: virtualization)
    }

    /// The iCloud configuration, as configured.
    var iCloud: ICloudConfiguration {
        let containers = strings(EntitlementCatalog.iCloudContainersKey)
        let documents = strings(EntitlementCatalog.ubiquityContainersKey)
        let services = strings(EntitlementCatalog.iCloudServicesKey)
        var keyValue: String?
        if case .string(let value)? = values["com.apple.developer.ubiquity-kvstore-identifier"] { keyValue = value }
        var environment: String?
        if case .string(let value)? = values["com.apple.developer.icloud-container-environment"] {
            environment = value
        } else if case .array(let list)? = values["com.apple.developer.icloud-container-environment"] {
            environment = list.compactMap { if case .string(let text) = $0 { text } else { nil } }
                .joined(separator: ", ")
        }
        let anything = !containers.isEmpty || !documents.isEmpty || !services.isEmpty || keyValue != nil
        return ICloudConfiguration(
            state: anything ? .configured : .notPresent,
            containers: containers, documentContainers: documents, services: services,
            keyValueStore: keyValue, environment: environment)
    }

    /// The provisioning identifiers, broken into their parts.
    ///
    /// - Parameter signatureTeam: the team the signature names, so the two can be compared.
    func identifiers(signatureTeam: String?) -> EntitlementIdentifiers {
        var applicationIdentifier: String?
        for key in EntitlementCatalog.applicationIdentifierKeys {
            if case .string(let value)? = values[key], !value.isEmpty { applicationIdentifier = value; break }
        }
        // `ABCDE12345.com.example.app` splits once into a team prefix and a bundle identifier
        // — but only when the leading segment is actually a team identifier. Apple's own system
        // applications are provisioned without one, so `com.apple.Notes` split at the first dot
        // would report a team called "com" and a bundle called "apple.Notes", both invented.
        var prefix: String?
        var bundle = applicationIdentifier
        if let applicationIdentifier, let dot = applicationIdentifier.firstIndex(of: ".") {
            let candidate = String(applicationIdentifier[..<dot])
            if Self.isTeamIdentifier(candidate) {
                prefix = candidate
                bundle = String(applicationIdentifier[applicationIdentifier.index(after: dot)...])
            }
        }
        var team: String?
        if case .string(let value)? = values[EntitlementCatalog.teamIdentifierKey], !value.isEmpty { team = value }
        var push: String?
        for key in EntitlementCatalog.pushEnvironmentKeys {
            if case .string(let value)? = values[key], !value.isEmpty {
                push = EntitlementCatalog.pushEnvironment(value) ?? value
                break
            }
        }
        return EntitlementIdentifiers(
            applicationIdentifier: applicationIdentifier,
            teamPrefix: prefix, bundleIdentifier: bundle,
            teamIdentifier: team, signatureTeamIdentifier: signatureTeam,
            pushEnvironment: push,
            associatedDomains: strings(EntitlementCatalog.associatedDomainsKey))
    }

    /// Whether a string has the shape of an Apple development team identifier.
    ///
    /// Ten characters, uppercase letters and digits. Shape is all that is checked, and all that
    /// is claimed: a string of the right shape is treated as a prefix, and anything else is left
    /// as part of the bundle identifier rather than guessed at.
    static func isTeamIdentifier(_ value: String) -> Bool {
        value.count == 10 && value.allSatisfy { $0.isUppercase && $0.isLetter || $0.isNumber }
    }

    /// Whether a debug entitlement is set, which is §32's question.
    var allowsDebuggerAttachment: Bool {
        EntitlementCatalog.debugKeys.contains { state(of: $0) == .enabled }
    }
}


extension EntitlementsInspection {
    func archivePresentation(memberPath: String) -> EntitlementsInspection {
        var address = URLComponents()
        address.scheme = "app-anatomy-archive"
        address.path = "/" + memberPath
        return EntitlementsInspection(url: address.url ?? URL(string: "app-anatomy-archive:unavailable")!,
            name: name, bundleIdentifier: bundleIdentifier, version: version,
            signatureTeamIdentifier: signatureTeamIdentifier, hardenedRuntime: hardenedRuntime,
            components: components, relationships: relationships, observations: observations,
            issues: issues.map { $0.replacingOccurrences(of: url.path, with: memberPath) },
            nonCodeComponents: nonCodeComponents, truncated: truncated, inspectedAt: inspectedAt)
    }
}
