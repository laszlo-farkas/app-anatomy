import Foundation

/// What the entitlement keys macOS understands actually mean, written down in one place.
///
/// The catalog is the difference between printing a property list and explaining a capability.
/// Without it the feature can only say `com.apple.security.cs.disable-library-validation = true`,
/// which is exactly as much as `codesign -d --entitlements` already says; with it the same fact
/// reads as "Disable Library Validation — enabled — libraries signed by other teams may be
/// loaded", and a reader who is not a developer learns something true.
///
/// Three rules hold the whole thing together.
///
/// **Nothing is invented.** A key this build has never heard of is reported with its raw value
/// and marked unknown, never given a plausible-sounding explanation. Apple adds entitlements
/// every year, and a knowledge base that guesses is worse than one that admits the gap — a
/// wrong meaning is believed, an absent one is looked up.
///
/// **Nothing is a verdict.** `securityRelevant` marks a capability worth a reader's attention,
/// not a fault. JIT is how a browser runs JavaScript, a debugger entitlement is how a
/// development build gets debugged, and an inspector that called either one dangerous would be
/// wrong most of the time while sounding certain.
///
/// **Capability is not permission.** Every meaning here is written in the language of what the
/// code *may* be entitled to do. Whether the person using this Mac allowed it, and whether the
/// code ever did it, are two other questions this file has no way to answer and never pretends to.

// MARK: - Categories

/// The areas an entitlement can belong to.
///
/// One entitlement, one category. The alternative — filing `allow-jit` under both Hardened
/// Runtime and a Security Sensitive category — would either duplicate the row or take it out of
/// the runtime context that makes it make sense, and the context is the point. Security
/// relevance is therefore a property of an entitlement rather than a place to put it, and the
/// inspector gathers those into their own section across every category.
///
/// Personal Information is separate from Hardware for the same reason: the sandbox spells
/// Contacts and Location the same way it spells Camera, but a reader looking for "what devices
/// can this reach" is not asking about the address book.
enum EntitlementCategory: String, Sendable, Codable, CaseIterable, Comparable {
    case sandbox = "Sandbox"
    case fileAccess = "File Access"
    case network = "Network"
    case appGroups = "Application Groups"
    case keychain = "Keychain"
    case iCloud = "iCloud"
    case automation = "Apple Events / Automation"
    case hardware = "Hardware"
    case personalInformation = "Personal Information"
    case systemExtensions = "System Extensions"
    case hardenedRuntime = "Hardened Runtime"
    case developerTools = "Developer Tools"
    case distribution = "App Store / Distribution"
    case other = "Other"

    static func < (lhs: EntitlementCategory, rhs: EntitlementCategory) -> Bool {
        let order = EntitlementCategory.allCases
        return order.firstIndex(of: lhs)! < order.firstIndex(of: rhs)!
    }

    var symbol: String {
        switch self {
        case .sandbox: "shield.lefthalf.filled"
        case .fileAccess: "folder"
        case .network: "network"
        case .appGroups: "square.stack.3d.down.right"
        case .keychain: "key"
        case .iCloud: "icloud"
        case .automation: "wand.and.rays"
        case .hardware: "cable.connector"
        case .personalInformation: "person.crop.circle"
        case .systemExtensions: "puzzlepiece.extension"
        case .hardenedRuntime: "lock.shield"
        case .developerTools: "hammer"
        case .distribution: "shippingbox"
        case .other: "questionmark.folder"
        }
    }

    /// What the area covers, for a reader who has not met these keys before.
    var explanation: String {
        switch self {
        case .sandbox: "Whether the code runs inside the App Sandbox, and how that sandbox is shaped."
        case .fileAccess: "Which files and folders a sandboxed process may reach without asking each time."
        case .network: "Whether the code may make outgoing connections, or listen for incoming ones."
        case .appGroups: "Containers this code shares with other code signed by the same team."
        case .keychain: "Keychain items this code shares with other code signed by the same team."
        case .iCloud: "iCloud containers and services the code is configured to use."
        case .automation: "Whether the code may send Apple Events to control other applications."
        case .hardware: "Devices a sandboxed process may reach."
        case .personalInformation: "Personal data a sandboxed process may reach."
        case .systemExtensions: "Capabilities that extend the system itself: drivers, network extensions, security clients."
        case .hardenedRuntime: "Protections the Hardened Runtime applies, and the exceptions this signature asks for."
        case .developerTools: "Capabilities that belong to development and debugging."
        case .distribution: "Identifiers and services that come from how the code was provisioned and distributed."
        case .other: "Entitlements this build has no entry for. Shown with their raw values rather than dropped."
        }
    }
}

// MARK: - Value shape

/// The shape an entitlement's value is expected to take.
///
/// Recorded so the interpreter can say "this should be a Boolean and arrived as a string"
/// instead of silently reading `false`. An entitlement is not a Boolean; roughly a third of the
/// keys below carry arrays, strings or dictionaries, and code that assumes otherwise reports an
/// App Group list as "No".
enum EntitlementValueKind: String, Sendable, Codable {
    case boolean = "Boolean"
    case string = "String"
    case number = "Number"
    case stringArray = "Array of strings"
    case array = "Array"
    case dictionary = "Dictionary"
    case data = "Data"
    case any = "Any"

    /// Whether a value that arrived matches what the key is documented to carry.
    func accepts(_ value: PlistValue) -> Bool {
        switch (self, value) {
        case (.any, _): true
        case (.boolean, .boolean): true
        case (.string, .string): true
        case (.number, .number): true
        case (.data, .data): true
        case (.dictionary, .dictionary): true
        case (.array, .array): true
        case (.stringArray, .array(let values)): values.allSatisfy { if case .string = $0 { true } else { false } }
        default: false
        }
    }
}

// MARK: - Classification

/// How much is known about a key, and whose key it is.
///
/// Deliberately cautious. `com.apple.private.` is Apple's own namespace and saying so is a fact
/// about the name rather than a claim about what the code does; anything less certain than that
/// is reported as unknown rather than guessed at. §35 of the design brief is explicit that this
/// feature must not assert "private" when it does not know.
enum EntitlementClassification: String, Sendable, Codable {
    /// This build has an entry for the key.
    case known = "Known"
    /// In Apple's private namespace: only Apple can sign code that carries it.
    case appleRestricted = "Known Apple Restricted"
    /// An Apple-namespaced key this build has no entry for.
    case likelyPrivate = "Likely Private"
    /// A key this build has never seen, in nobody's namespace in particular.
    case unknown = "Unknown"

    var symbol: String {
        switch self {
        case .known: "checkmark.circle"
        case .appleRestricted: "lock.circle"
        case .likelyPrivate: "questionmark.circle"
        case .unknown: "questionmark.diamond"
        }
    }

    /// Why the key was classified this way, said out loud rather than implied by a badge.
    var basis: String {
        switch self {
        case .known: "This build has an entry for this key."
        case .appleRestricted: "The key is in Apple's private entitlement namespace, which only Apple can sign."
        case .likelyPrivate: "The key is in an Apple namespace and this build has no entry for it. It may be new, or it may be internal."
        case .unknown: "This build has no entry for this key. It is shown with its raw value so nothing is hidden."
        }
    }
}

// MARK: - One entitlement, described

/// What is known about one entitlement key.
///
/// `securityContext` is where the nuance goes, and it is optional on purpose: a key gets one
/// only where something true can be said about when carrying it is ordinary. Writing "commonly
/// used by browsers" beside every key would be filler, and filler is how a reader learns to
/// skip the part that matters.
struct EntitlementDefinition: Sendable, Equatable {
    let key: String
    let category: EntitlementCategory
    let displayName: String
    /// What the entitlement means, in one sentence.
    let meaning: String
    /// When carrying it is ordinary, and what it does not prove. Nil where nothing reliable
    /// can be added.
    let securityContext: String?
    let valueKind: EntitlementValueKind
    /// Worth a reader's attention. Never a fault, and never a score.
    let securityRelevant: Bool
    /// Apple's documentation for the capability, where a stable page exists.
    let documentation: String?

    init(_ key: String, _ category: EntitlementCategory, _ displayName: String, _ meaning: String,
         context securityContext: String? = nil, value valueKind: EntitlementValueKind = .boolean,
         securityRelevant: Bool = false, documentation: String? = nil) {
        self.key = key
        self.category = category
        self.displayName = displayName
        self.meaning = meaning
        self.securityContext = securityContext
        self.valueKind = valueKind
        self.securityRelevant = securityRelevant
        self.documentation = documentation
    }
}

// MARK: - The catalog

enum EntitlementCatalog {
    private enum Documentation {
        static let sandbox = "https://developer.apple.com/documentation/security/app-sandbox"
        static let hardenedRuntime = "https://developer.apple.com/documentation/security/hardened-runtime"
        static let networkExtension = "https://developer.apple.com/documentation/networkextension"
        static let systemExtension = "https://developer.apple.com/documentation/systemextensions"
        static let endpointSecurity = "https://developer.apple.com/documentation/endpointsecurity"
        static let driverKit = "https://developer.apple.com/documentation/driverkit"
        static let cloudKit = "https://developer.apple.com/documentation/cloudkit"
    }

    /// Every entitlement this build recognises.
    ///
    /// Ordered by category rather than alphabetically, because the order here is the order a
    /// person reads them in and "what is this app allowed to reach" is not an alphabetical
    /// question.
    static let definitions: [EntitlementDefinition] = [
        // MARK: Sandbox
        .init("com.apple.security.app-sandbox", .sandbox, "App Sandbox",
              "The application runs inside the macOS App Sandbox.",
              context: "Required for the Mac App Store. Its absence is ordinary for code distributed outside the store, and is not a fault.",
              documentation: Documentation.sandbox),
        .init("com.apple.security.inherit", .sandbox, "Inherit Sandbox",
              "The process inherits the sandbox of the process that launched it, rather than having one of its own.",
              context: "Usual for XPC services and helper tools that a sandboxed application spawns."),

        // MARK: Network
        .init("com.apple.security.network.client", .network, "Outgoing Connections",
              "The sandboxed code may open outgoing network connections.",
              context: "Carried by almost anything that loads a web page, checks for an update or talks to a server."),
        .init("com.apple.security.network.server", .network, "Incoming Connections",
              "The sandboxed code may listen for incoming network connections.",
              context: "Needed by anything that runs a local server or accepts connections from other devices.",
              securityRelevant: true),

        // MARK: File access
        .init("com.apple.security.files.user-selected.read-only", .fileAccess, "User Selected Files · Read Only",
              "Files the person opens through an open panel or a drag may be read.",
              value: .boolean),
        .init("com.apple.security.files.user-selected.read-write", .fileAccess, "User Selected Files · Read / Write",
              "Files the person opens or saves through a panel or a drag may be read and written."),
        .init("com.apple.security.files.user-selected.executable", .fileAccess, "User Selected Files · Executable",
              "Code the person chooses through a panel may be launched.", securityRelevant: true),
        .init("com.apple.security.files.downloads.read-only", .fileAccess, "Downloads · Read Only",
              "The Downloads folder may be read without a prompt."),
        .init("com.apple.security.files.downloads.read-write", .fileAccess, "Downloads · Read / Write",
              "The Downloads folder may be read and written without a prompt."),
        .init("com.apple.security.files.pictures.read-only", .fileAccess, "Pictures · Read Only",
              "The Pictures folder may be read without a prompt."),
        .init("com.apple.security.files.pictures.read-write", .fileAccess, "Pictures · Read / Write",
              "The Pictures folder may be read and written without a prompt."),
        .init("com.apple.security.files.music.read-only", .fileAccess, "Music · Read Only",
              "The Music folder may be read without a prompt."),
        .init("com.apple.security.files.music.read-write", .fileAccess, "Music · Read / Write",
              "The Music folder may be read and written without a prompt."),
        .init("com.apple.security.files.movies.read-only", .fileAccess, "Movies · Read Only",
              "The Movies folder may be read without a prompt."),
        .init("com.apple.security.files.movies.read-write", .fileAccess, "Movies · Read / Write",
              "The Movies folder may be read and written without a prompt."),
        .init("com.apple.security.assets.pictures.read-only", .fileAccess, "Pictures Asset Folder · Read Only",
              "The Pictures asset folder may be read without a prompt."),
        .init("com.apple.security.assets.pictures.read-write", .fileAccess, "Pictures Asset Folder · Read / Write",
              "The Pictures asset folder may be read and written without a prompt."),
        .init("com.apple.security.assets.music.read-only", .fileAccess, "Music Asset Folder · Read Only",
              "The Music asset folder may be read without a prompt."),
        .init("com.apple.security.assets.music.read-write", .fileAccess, "Music Asset Folder · Read / Write",
              "The Music asset folder may be read and written without a prompt."),
        .init("com.apple.security.assets.movies.read-only", .fileAccess, "Movies Asset Folder · Read Only",
              "The Movies asset folder may be read without a prompt."),
        .init("com.apple.security.assets.movies.read-write", .fileAccess, "Movies Asset Folder · Read / Write",
              "The Movies asset folder may be read and written without a prompt."),
        .init("com.apple.security.files.bookmarks.app-scope", .fileAccess, "App-scoped Bookmarks",
              "The code may keep security-scoped bookmarks, so access the person granted once survives a relaunch."),
        .init("com.apple.security.files.bookmarks.document-scope", .fileAccess, "Document-scoped Bookmarks",
              "The code may keep security-scoped bookmarks inside its own documents."),

        // MARK: Temporary exceptions
        .init("com.apple.security.temporary-exception.files.absolute-path.read-only", .fileAccess,
              "Absolute Path Exception · Read Only",
              "A sandbox exception naming absolute paths this code may read.",
              context: "A temporary exception widens the sandbox beyond what the ordinary file entitlements allow. Apple asks developers to justify these during App Store review.",
              value: .stringArray, securityRelevant: true),
        .init("com.apple.security.temporary-exception.files.absolute-path.read-write", .fileAccess,
              "Absolute Path Exception · Read / Write",
              "A sandbox exception naming absolute paths this code may read and write.",
              context: "A temporary exception widens the sandbox beyond what the ordinary file entitlements allow.",
              value: .stringArray, securityRelevant: true),
        .init("com.apple.security.temporary-exception.files.home-relative-path.read-only", .fileAccess,
              "Home-relative Path Exception · Read Only",
              "A sandbox exception naming paths inside the home folder this code may read.",
              value: .stringArray, securityRelevant: true),
        .init("com.apple.security.temporary-exception.files.home-relative-path.read-write", .fileAccess,
              "Home-relative Path Exception · Read / Write",
              "A sandbox exception naming paths inside the home folder this code may read and write.",
              value: .stringArray, securityRelevant: true),
        .init("com.apple.security.temporary-exception.apple-events", .automation, "Apple Events Exception",
              "A sandbox exception naming the applications this code may send Apple Events to.",
              context: "Names targets. It is still subject to the automation permission macOS asks the person for.",
              value: .stringArray, securityRelevant: true),
        .init("com.apple.security.temporary-exception.mach-lookup.global-name", .sandbox,
              "Mach Lookup Exception",
              "A sandbox exception naming Mach services this code may connect to.",
              value: .stringArray, securityRelevant: true),
        .init("com.apple.security.temporary-exception.mach-register.global-name", .sandbox,
              "Mach Register Exception",
              "A sandbox exception naming Mach services this code may register.",
              value: .stringArray, securityRelevant: true),
        .init("com.apple.security.temporary-exception.shared-preference.read-only", .sandbox,
              "Shared Preference Exception · Read Only",
              "A sandbox exception naming preference domains belonging to other code this one may read.",
              value: .stringArray, securityRelevant: true),
        .init("com.apple.security.temporary-exception.shared-preference.read-write", .sandbox,
              "Shared Preference Exception · Read / Write",
              "A sandbox exception naming preference domains belonging to other code this one may read and write.",
              value: .stringArray, securityRelevant: true),
        .init("com.apple.security.temporary-exception.iokit-user-client-class", .hardware,
              "IOKit User Client Exception",
              "A sandbox exception naming IOKit user client classes this code may open.",
              value: .stringArray, securityRelevant: true),
        .init("com.apple.security.temporary-exception.sbpl", .sandbox, "Sandbox Profile Exception",
              "A sandbox exception written directly in the sandbox profile language.",
              value: .stringArray, securityRelevant: true),

        // MARK: Application groups
        .init("com.apple.security.application-groups", .appGroups, "Application Groups",
              "Group containers this code shares with other code signed by the same team.",
              context: "Each group names a container under ~/Library/Group Containers. It is how an app, its helper and its extensions share data.",
              value: .stringArray),

        // MARK: Keychain
        .init("keychain-access-groups", .keychain, "Keychain Access Groups",
              "Keychain groups whose items this code may read and write.",
              context: "Shared with other code signed by the same team that names the same group. Items are the person's secrets; App Anatomy reads the group names only.",
              value: .stringArray),
        .init("com.apple.developer.associated-domains.applinks.read-write", .distribution,
              "Associated Domains · Shared Web Credentials",
              "Shared web credential access for the associated domains this code declares."),

        // MARK: iCloud
        .init("com.apple.developer.icloud-container-identifiers", .iCloud, "iCloud Containers",
              "The iCloud containers this code is configured to use.",
              value: .stringArray, documentation: Documentation.cloudKit),
        .init("com.apple.developer.icloud-container-development-container-identifiers", .iCloud,
              "iCloud Development Containers",
              "The iCloud containers this code uses in a development environment.",
              value: .stringArray),
        .init("com.apple.developer.icloud-container-environment", .iCloud, "iCloud Environment",
              "Whether the code is configured against the development or production iCloud environment.",
              value: .any),
        .init("com.apple.developer.icloud-services", .iCloud, "iCloud Services",
              "The iCloud services the code is configured for, such as CloudKit or CloudDocuments.",
              value: .stringArray, documentation: Documentation.cloudKit),
        .init("com.apple.developer.ubiquity-container-identifiers", .iCloud, "iCloud Document Containers",
              "The iCloud document containers this code is configured to use.",
              value: .stringArray),
        .init("com.apple.developer.ubiquity-kvstore-identifier", .iCloud, "iCloud Key-Value Store",
              "The key-value store this code shares through iCloud.",
              value: .string),

        // MARK: Automation
        .init("com.apple.security.automation.apple-events", .automation, "Apple Events",
              "The code may ask to control other applications through Apple Events.",
              context: "A capability, not a permission. macOS still asks the person the first time the code tries to control something.",
              securityRelevant: true),
        .init("com.apple.security.scripting-targets", .automation, "Scripting Targets",
              "Named scripting access groups in other applications this code may address.",
              value: .dictionary),

        // MARK: Hardware
        .init("com.apple.security.device.camera", .hardware, "Camera",
              "A sandboxed process may reach a camera.",
              context: "Without this a sandboxed app cannot reach one at all. It is not the camera permission, which macOS asks the person for separately."),
        .init("com.apple.security.device.audio-input", .hardware, "Audio Input",
              "A sandboxed process may reach an audio input device."),
        .init("com.apple.security.device.microphone", .hardware, "Microphone",
              "The older spelling of the audio-input entitlement."),
        .init("com.apple.security.device.usb", .hardware, "USB",
              "A sandboxed process may reach USB devices.", securityRelevant: true),
        .init("com.apple.security.device.bluetooth", .hardware, "Bluetooth",
              "A sandboxed process may reach Bluetooth devices."),
        .init("com.apple.security.device.serial", .hardware, "Serial",
              "A sandboxed process may reach serial devices.", securityRelevant: true),
        .init("com.apple.security.device.firewire", .hardware, "FireWire",
              "A sandboxed process may reach FireWire devices.", securityRelevant: true),
        .init("com.apple.security.device.audio-video-bridging", .hardware, "Audio Video Bridging",
              "A sandboxed process may use Audio Video Bridging."),
        .init("com.apple.security.print", .hardware, "Printing",
              "A sandboxed process may print."),
        .init("com.apple.security.smartcard", .hardware, "Smart Card",
              "A sandboxed process may reach smart card readers."),

        // MARK: Personal information
        .init("com.apple.security.personal-information.location", .personalInformation, "Location",
              "A sandboxed process may reach Location Services."),
        .init("com.apple.security.personal-information.addressbook", .personalInformation, "Contacts",
              "A sandboxed process may reach Contacts."),
        .init("com.apple.security.personal-information.calendars", .personalInformation, "Calendars",
              "A sandboxed process may reach Calendar."),
        .init("com.apple.security.personal-information.photos-library", .personalInformation, "Photo Library",
              "A sandboxed process may reach the Photos library."),
        .init("com.apple.developer.contacts.notes", .personalInformation, "Contact Notes",
              "The notes field of a contact may be read. Apple approves this one individually.",
              securityRelevant: true),
        .init("com.apple.developer.speech-recognition", .personalInformation, "Speech Recognition",
              "The code may use the speech recognition service."),
        .init("com.apple.developer.homekit", .personalInformation, "HomeKit",
              "The code may use HomeKit."),
        .init("com.apple.developer.healthkit", .personalInformation, "HealthKit",
              "The code may use HealthKit."),

        // MARK: Hardened Runtime
        .init("com.apple.security.cs.allow-jit", .hardenedRuntime, "Allow JIT",
              "The code may map memory that is both writable and executable, through the JIT interface.",
              context: "Ordinary in browsers, JavaScript and other language runtimes, and development tools. Under the Hardened Runtime this memory is still allocated through a controlled interface.",
              securityRelevant: true, documentation: Documentation.hardenedRuntime),
        .init("com.apple.security.cs.allow-unsigned-executable-memory", .hardenedRuntime,
              "Unsigned Executable Memory",
              "The code may create executable memory that no signature covers.",
              context: "Broader than the JIT entitlement. Carried by runtimes that generate code without using the JIT interface.",
              securityRelevant: true, documentation: Documentation.hardenedRuntime),
        .init("com.apple.security.cs.disable-library-validation", .hardenedRuntime,
              "Disable Library Validation",
              "The code may load libraries signed by other teams, or unsigned ones.",
              context: "Carried by applications with a plug-in model, where the plug-ins come from somebody else. It waives the rule that a process only loads code from its own team or from Apple.",
              securityRelevant: true, documentation: Documentation.hardenedRuntime),
        .init("com.apple.security.cs.disable-executable-page-protection", .hardenedRuntime,
              "Disable Executable Page Protection",
              "Executable pages in this process may be written to.",
              context: "The broadest of the memory exceptions.",
              securityRelevant: true, documentation: Documentation.hardenedRuntime),
        .init("com.apple.security.cs.allow-dyld-environment-variables", .hardenedRuntime,
              "Allow dyld Environment Variables",
              "The loader honours DYLD_* environment variables in this process.",
              context: "Used by tools that need to inject or interpose libraries at launch.",
              securityRelevant: true, documentation: Documentation.hardenedRuntime),
        .init("com.apple.security.cs.allow-relative-library-loads", .hardenedRuntime,
              "Allow Relative Library Loads",
              "The code may load libraries by a path relative to itself.",
              securityRelevant: true, documentation: Documentation.hardenedRuntime),
        .init("com.apple.security.cs.debugger", .hardenedRuntime, "Debugger",
              "The code may attach to and inspect other processes as a debugger.",
              context: "Carried by debuggers and development tools. macOS still requires the person to authorise taking control of another process.",
              securityRelevant: true, documentation: Documentation.hardenedRuntime),

        // MARK: Developer tools and debugging
        .init("com.apple.security.get-task-allow", .developerTools, "Debugger Attachment",
              "Other processes may attach to this one and inspect its memory.",
              context: "Ordinary in a development build, which is how Xcode debugs it. Worth noticing in code signed for distribution.",
              securityRelevant: true),
        .init("get-task-allow", .developerTools, "Debugger Attachment",
              "Other processes may attach to this one and inspect its memory.",
              context: "The unprefixed spelling, usually seen in code provisioned for development.",
              securityRelevant: true),
        .init("com.apple.private.cs.debugger", .developerTools, "Private Debugger",
              "An Apple-internal debugging capability.",
              securityRelevant: true),
        .init("com.apple.security.cs.single-threaded", .developerTools, "Single Threaded",
              "The code declares that it is single threaded."),

        // MARK: System extensions and drivers
        .init("com.apple.developer.system-extension.install", .systemExtensions, "Install System Extensions",
              "The application may install system extensions.",
              context: "How drivers, network extensions and endpoint security clients get onto a Mac without a kernel extension. Installing one still asks the person for approval.",
              securityRelevant: true, documentation: Documentation.systemExtension),
        .init("com.apple.developer.endpoint-security.client", .systemExtensions, "Endpoint Security Client",
              "The code may use the Endpoint Security APIs when the system authorises it.",
              context: "Apple grants this individually. It is how security products observe process, file and kernel events. Carrying it is not evidence that the code is doing so.",
              securityRelevant: true, documentation: Documentation.endpointSecurity),
        .init("com.apple.developer.networking.networkextension", .systemExtensions, "Network Extension",
              "The network extension provider types this code is configured for.",
              context: "Names which kind of provider — a VPN tunnel, a proxy, a content filter, a DNS provider. A provider only runs once the person approves the configuration.",
              value: .stringArray, securityRelevant: true, documentation: Documentation.networkExtension),
        .init("com.apple.developer.networking.vpn.api", .systemExtensions, "Personal VPN",
              "The code may configure and control a personal VPN.",
              value: .stringArray, securityRelevant: true, documentation: Documentation.networkExtension),
        .init("com.apple.developer.networking.multicast", .network, "Multicast Networking",
              "The code may send and receive multicast and broadcast traffic on the local network.",
              context: "Apple approves this one individually."),
        .init("com.apple.developer.networking.custom-protocol", .network, "Custom Network Protocol",
              "The code may register a custom network protocol."),
        .init("com.apple.developer.networking.wifi-info", .network, "Wi-Fi Information",
              "The code may read the name of the Wi-Fi network this Mac is joined to."),
        .init("com.apple.developer.driverkit", .systemExtensions, "DriverKit",
              "The code is a DriverKit driver, which runs in user space rather than in the kernel.",
              securityRelevant: true, documentation: Documentation.driverKit),
        .init("com.apple.developer.driverkit.transport.usb", .systemExtensions, "DriverKit · USB Transport",
              "A DriverKit driver for USB devices, named by the device identifiers it matches.",
              value: .any, securityRelevant: true, documentation: Documentation.driverKit),
        .init("com.apple.developer.driverkit.transport.hid", .systemExtensions, "DriverKit · HID Transport",
              "A DriverKit driver for human interface devices.",
              value: .any, securityRelevant: true, documentation: Documentation.driverKit),
        .init("com.apple.developer.driverkit.transport.pci", .systemExtensions, "DriverKit · PCI Transport",
              "A DriverKit driver for PCI devices.",
              value: .any, securityRelevant: true, documentation: Documentation.driverKit),
        .init("com.apple.developer.driverkit.allow-any-userclient-access", .systemExtensions,
              "DriverKit · Any User Client Access",
              "Any application may open a user client connection to this driver.",
              context: "Widens who may talk to the driver beyond code from the same team.",
              securityRelevant: true, documentation: Documentation.driverKit),
        .init("com.apple.developer.driverkit.family.networking", .systemExtensions, "DriverKit · Networking Family",
              "A DriverKit driver in the networking family.", securityRelevant: true),
        .init("com.apple.developer.driverkit.family.serial", .systemExtensions, "DriverKit · Serial Family",
              "A DriverKit driver in the serial family.", securityRelevant: true),
        .init("com.apple.developer.driverkit.family.hid.device", .systemExtensions, "DriverKit · HID Device Family",
              "A DriverKit driver in the HID device family.", securityRelevant: true),
        .init("com.apple.developer.driverkit.family.scsicontroller", .systemExtensions,
              "DriverKit · SCSI Controller Family",
              "A DriverKit driver in the SCSI controller family.", securityRelevant: true),
        .init("com.apple.developer.driverkit.family.audio", .systemExtensions, "DriverKit · Audio Family",
              "A DriverKit driver in the audio family.", securityRelevant: true),
        .init("com.apple.developer.driverkit.family.block-storage-device", .systemExtensions,
              "DriverKit · Block Storage Family",
              "A DriverKit driver in the block storage family.", securityRelevant: true),
        .init("com.apple.developer.hid.virtual.device", .systemExtensions, "Virtual HID Device",
              "The code may create a virtual human interface device, such as a synthetic keyboard or pointer.",
              securityRelevant: true),
        .init("com.apple.developer.kernel.extended-virtual-addressing", .systemExtensions,
              "Extended Virtual Addressing",
              "The process may use an extended virtual address space."),
        .init("com.apple.vm.hypervisor", .systemExtensions, "Hypervisor",
              "The code may use the Hypervisor framework to run virtual machines.",
              securityRelevant: true),
        .init("com.apple.security.hypervisor", .systemExtensions, "Hypervisor",
              "The code may use the Hypervisor framework to run virtual machines.",
              securityRelevant: true),
        .init("com.apple.security.virtualization", .systemExtensions, "Virtualization",
              "The code may use the Virtualization framework.",
              securityRelevant: true),

        // MARK: Distribution and identity
        .init("application-identifier", .distribution, "Application Identifier",
              "The team prefix and bundle identifier this code was provisioned under.",
              value: .string),
        .init("com.apple.application-identifier", .distribution, "Application Identifier",
              "The team prefix and bundle identifier this code was provisioned under.",
              value: .string),
        .init("com.apple.developer.team-identifier", .distribution, "Developer Team",
              "The development team this code was provisioned under.",
              context: "Compare it with the team identifier in the code signature. A difference is worth reading, and is not by itself a fault.",
              value: .string),
        .init("aps-environment", .distribution, "Push Notifications",
              "The Apple Push Notification environment this code is configured for.",
              value: .string),
        .init("com.apple.developer.aps-environment", .distribution, "Push Notifications",
              "The Apple Push Notification environment this code is configured for.",
              value: .string),
        .init("com.apple.developer.associated-domains", .distribution, "Associated Domains",
              "Web domains this code is associated with, for universal links and shared credentials.",
              context: "Each entry names a service and a domain, such as applinks: or webcredentials:. The association is only real if the domain serves a matching file.",
              value: .stringArray),
        .init("beta-reports-active", .distribution, "TestFlight Beta Reports",
              "The build takes part in TestFlight beta reporting."),
        .init("com.apple.developer.applesignin", .distribution, "Sign in with Apple",
              "The code may use Sign in with Apple.", value: .stringArray),
        .init("com.apple.developer.in-app-payments", .distribution, "Apple Pay Merchant Identifiers",
              "The Apple Pay merchant identifiers this code is configured for.", value: .stringArray),
        .init("com.apple.developer.siri", .distribution, "SiriKit",
              "The code may use SiriKit."),
        .init("com.apple.developer.usernotifications.communication", .distribution,
              "Communication Notifications",
              "The code may post communication notifications."),
        .init("com.apple.developer.usernotifications.time-sensitive", .distribution,
              "Time Sensitive Notifications",
              "The code may post time-sensitive notifications."),
        .init("com.apple.developer.weatherkit", .distribution, "WeatherKit",
              "The code may use WeatherKit."),
        .init("com.apple.developer.devicecheck.appattest-environment", .distribution, "App Attest Environment",
              "The App Attest environment this code is configured for.", value: .string),
        .init("com.apple.developer.web-browser", .distribution, "Default Web Browser",
              "The application may be set as the default web browser."),
        .init("com.apple.developer.web-browser.public-key-credential", .distribution,
              "Browser Passkey Support",
              "A default browser may use public key credentials on a site's behalf.",
              securityRelevant: true),
        .init("com.apple.developer.group-session", .distribution, "SharePlay",
              "The code may use group sessions."),
        .init("com.apple.developer.media-device-discovery-extension", .distribution,
              "Media Device Discovery",
              "The code ships a media device discovery extension."),
        .init("com.apple.developer.screen-capture.include-passthrough", .distribution,
              "Screen Capture Passthrough",
              "Captured screen content may include passthrough video.", securityRelevant: true),

        // MARK: Other well-known keys
        .init("com.apple.security.cs.allow-software-updates", .other, "Allow Software Updates",
              "The code may install its own updates under the Hardened Runtime."),
        .init("com.apple.security.device.print", .hardware, "Printing",
              "A sandboxed process may print."),
        .init("com.apple.security.automation.apple-events.read-only", .automation,
              "Apple Events · Read Only",
              "The code may send Apple Events that read from other applications.",
              securityRelevant: true)
    ]

    private static let definitionsByKey: [String: EntitlementDefinition] =
        Dictionary(definitions.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

    static func definition(for key: String) -> EntitlementDefinition? { definitionsByKey[key] }

    static func isKnown(_ key: String) -> Bool { definitionsByKey[key] != nil }

    /// Every key in one category, for the map and the filters.
    static func keys(in category: EntitlementCategory) -> [String] {
        definitions.filter { $0.category == category }.map(\.key)
    }

    // MARK: Classification of keys with no entry

    /// What can be said about a key the catalog has no entry for.
    ///
    /// Only the namespace is read, and only what the namespace reliably shows is claimed.
    /// `com.apple.private.` is Apple's internal namespace and nothing else is allowed to use it;
    /// beyond that, an Apple-shaped key this build has not been taught about is reported as
    /// likely private rather than asserted to be, and a vendor key is simply unknown.
    static func classification(of key: String) -> EntitlementClassification {
        if definitionsByKey[key] != nil { return .known }
        if key.hasPrefix("com.apple.private.") { return .appleRestricted }
        if key.hasPrefix("com.apple.") { return .likelyPrivate }
        return .unknown
    }

    /// The category a key with no entry belongs to, read from its shape.
    ///
    /// Only patterns Apple has kept stable are used, and everything else lands in Other. A
    /// wrong category hides an entitlement from the reader who went looking for it, which is
    /// worse than an honest "Other".
    static func inferredCategory(of key: String) -> EntitlementCategory {
        switch true {
        case key.hasPrefix("com.apple.security.cs."): .hardenedRuntime
        case key.hasPrefix("com.apple.security.temporary-exception."): .sandbox
        case key.hasPrefix("com.apple.security.files."), key.hasPrefix("com.apple.security.assets."): .fileAccess
        case key.hasPrefix("com.apple.security.network."): .network
        case key.hasPrefix("com.apple.security.device."): .hardware
        case key.hasPrefix("com.apple.security.personal-information."): .personalInformation
        case key.hasPrefix("com.apple.security.application-groups"): .appGroups
        case key.contains("keychain-access-group"): .keychain
        case key.hasPrefix("com.apple.developer.icloud"), key.hasPrefix("com.apple.developer.ubiquity"): .iCloud
        case key.hasPrefix("com.apple.developer.driverkit"), key.hasPrefix("com.apple.developer.system-extension"),
             key.hasPrefix("com.apple.developer.endpoint-security"): .systemExtensions
        case key.hasPrefix("com.apple.developer.networking"): .network
        case key.contains("apple-events"), key.contains("automation"): .automation
        default: .other
        }
    }

    /// A readable name for a key with no entry.
    ///
    /// The last meaningful component, title-cased — `com.vendor.special-capability` reads as
    /// "Special Capability". Where that leaves one bare word, the component before it is kept
    /// too: `com.apple.private.tcc.allow` and `com.apple.private.dprivacyd.allow` both end in
    /// "allow", and two rows reading "Allow" would be worse than none. The full key is always
    /// shown beside the name, so one derived this way can never be mistaken for one the catalog
    /// vouches for.
    static func inferredName(of key: String) -> String {
        /// Namespace, not meaning. Nothing is learned from "com" or "private".
        let noise: Set<String> = ["com", "apple", "private", "developer", "security", "vm"]
        let parts = key.split(separator: ".").map(String.init)
        guard var tail = parts.last else { return key }
        if tail.split(whereSeparator: { $0 == "-" || $0 == "_" }).count == 1, parts.count >= 2 {
            let previous = parts[parts.count - 2]
            if !noise.contains(previous.lowercased()) { tail = "\(previous)-\(tail)" }
        }
        let words = tail.split(whereSeparator: { $0 == "-" || $0 == "_" })
        guard !words.isEmpty else { return key }
        return words.map { word -> String in
            let text = String(word)
            if let known = Self.spellings[text.lowercased()] { return known }
            return text.prefix(1).uppercased() + text.dropFirst()
        }.joined(separator: " ")
    }

    /// Words whose ordinary title-casing would read as a typo.
    private static let spellings: [String: String] = [
        "usb": "USB", "hid": "HID", "pci": "PCI", "api": "API", "jit": "JIT", "vpn": "VPN",
        "dns": "DNS", "url": "URL", "xpc": "XPC", "tcc": "TCC", "spi": "SPI", "ind": "IND",
        "ckks": "CKKS", "icloud": "iCloud", "cloudkit": "CloudKit", "id": "ID", "ids": "IDs",
        "os": "OS", "ui": "UI", "sbpl": "SBPL", "iokit": "IOKit", "mach": "Mach"
    ]

    // MARK: Named value vocabularies

    /// Network extension provider types, as they appear in the entitlement's array.
    ///
    /// Returns nil for a value this build does not recognise, and the caller shows the raw
    /// string. A provider type Apple adds next year is not going to be renamed into something
    /// wrong here.
    static func networkExtensionProvider(_ value: String) -> String? {
        switch value {
        case "packet-tunnel-provider", "packet-tunnel-provider-systemextension": "Packet Tunnel Provider"
        case "app-proxy-provider", "app-proxy-provider-systemextension": "App Proxy Provider"
        case "content-filter-provider", "content-filter-provider-systemextension": "Content Filter Provider"
        case "dns-proxy", "dns-proxy-systemextension": "DNS Proxy Provider"
        case "dns-settings": "DNS Settings"
        case "app-push-provider": "App Push Provider"
        case "relay": "Relay"
        case "transparent-proxy", "transparent-proxy-systemextension": "Transparent Proxy Provider"
        default: nil
        }
    }

    /// iCloud service names, as they appear in the entitlement's array.
    static func iCloudService(_ value: String) -> String? {
        switch value {
        case "CloudKit": "CloudKit"
        case "CloudDocuments": "iCloud Documents"
        default: nil
        }
    }

    /// The push notification environment, in words.
    static func pushEnvironment(_ value: String) -> String? {
        switch value {
        case "production": "Production"
        case "development": "Development"
        default: nil
        }
    }

    // MARK: Keys the interpreter needs by name

    static let sandboxKey = "com.apple.security.app-sandbox"
    static let inheritKey = "com.apple.security.inherit"
    static let networkClientKey = "com.apple.security.network.client"
    static let networkServerKey = "com.apple.security.network.server"
    static let applicationGroupsKey = "com.apple.security.application-groups"
    static let keychainGroupsKey = "keychain-access-groups"
    static let appleEventsKey = "com.apple.security.automation.apple-events"
    static let appleEventsExceptionKey = "com.apple.security.temporary-exception.apple-events"
    static let teamIdentifierKey = "com.apple.developer.team-identifier"
    static let applicationIdentifierKeys = ["application-identifier", "com.apple.application-identifier"]
    static let debugKeys = ["com.apple.security.get-task-allow", "get-task-allow"]
    static let libraryValidationKey = "com.apple.security.cs.disable-library-validation"
    static let jitKey = "com.apple.security.cs.allow-jit"
    static let networkExtensionKey = "com.apple.developer.networking.networkextension"
    static let endpointSecurityKey = "com.apple.developer.endpoint-security.client"
    static let systemExtensionKey = "com.apple.developer.system-extension.install"
    static let iCloudContainersKey = "com.apple.developer.icloud-container-identifiers"
    static let ubiquityContainersKey = "com.apple.developer.ubiquity-container-identifiers"
    static let iCloudServicesKey = "com.apple.developer.icloud-services"
    static let associatedDomainsKey = "com.apple.developer.associated-domains"
    static let pushEnvironmentKeys = ["aps-environment", "com.apple.developer.aps-environment"]

    /// The Hardened Runtime exceptions worth naming, whether or not the code asks for them.
    ///
    /// Shown even when absent, because "not requested" is an answer somebody came for and an
    /// empty list would read as "not checked".
    static let hardenedRuntimeKeys = [
        "com.apple.security.cs.allow-jit",
        "com.apple.security.cs.allow-unsigned-executable-memory",
        "com.apple.security.cs.disable-library-validation",
        "com.apple.security.cs.disable-executable-page-protection",
        "com.apple.security.cs.allow-dyld-environment-variables",
        "com.apple.security.cs.allow-relative-library-loads",
        "com.apple.security.cs.debugger"
    ]

    /// The sandbox file-access areas, in the order the file section reads them.
    static let fileAccessAreas: [(name: String, readOnly: String, readWrite: String)] = [
        ("User Selected Files", "com.apple.security.files.user-selected.read-only",
         "com.apple.security.files.user-selected.read-write"),
        ("Downloads", "com.apple.security.files.downloads.read-only",
         "com.apple.security.files.downloads.read-write"),
        ("Pictures", "com.apple.security.files.pictures.read-only",
         "com.apple.security.files.pictures.read-write"),
        ("Music", "com.apple.security.files.music.read-only",
         "com.apple.security.files.music.read-write"),
        ("Movies", "com.apple.security.files.movies.read-only",
         "com.apple.security.files.movies.read-write")
    ]

    /// The sandbox hardware and personal-information areas, for the sandbox summary.
    static let deviceAreas: [(name: String, key: String)] = [
        ("Camera", "com.apple.security.device.camera"),
        ("Microphone", "com.apple.security.device.audio-input"),
        ("USB", "com.apple.security.device.usb"),
        ("Bluetooth", "com.apple.security.device.bluetooth"),
        ("Printing", "com.apple.security.print"),
        ("Location", "com.apple.security.personal-information.location"),
        ("Contacts", "com.apple.security.personal-information.addressbook"),
        ("Calendars", "com.apple.security.personal-information.calendars"),
        ("Photo Library", "com.apple.security.personal-information.photos-library")
    ]

    /// The temporary-exception keys, which are reported as a group of their own.
    static let temporaryExceptionPrefix = "com.apple.security.temporary-exception."
}
