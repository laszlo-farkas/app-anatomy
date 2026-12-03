import Foundation

/// What macOS asks an application to declare, what a signature can carry, and what Apple's
/// privacy manifest vocabulary means — written down in one place.
///
/// The catalog exists so the rest of the feature never has to guess. A key it does not know is
/// still reported, with its raw name and value, rather than dropped: Apple adds privacy metadata
/// every year, and an inspector that silently discards what it has not been taught about is
/// worse than one that says "unknown declaration" out loud.
///
/// Nothing here is a judgement. A legacy key is recorded as legacy and not as a fault; a key
/// that means nothing on macOS is marked as such rather than reported as missing something.

// MARK: - Categories

/// The privacy-sensitive areas a macOS application can touch.
///
/// These are areas, not permissions. Whether a category is *declared*, whether the code carries
/// a matching *capability*, whether the person using the Mac has *granted* it, and whether
/// anything has been *observed* are four separate questions, and the whole feature exists to
/// keep them apart.
enum PrivacyCategory: String, Sendable, Codable, CaseIterable, Comparable {
    case camera = "Camera"
    case microphone = "Microphone"
    case location = "Location"
    case contacts = "Contacts"
    case calendars = "Calendars"
    case reminders = "Reminders"
    case photos = "Photos"
    case bluetooth = "Bluetooth"
    case localNetwork = "Local Network"
    case automation = "Automation"
    case accessibility = "Accessibility"
    case screenRecording = "Screen Recording"
    case inputMonitoring = "Input Monitoring"
    case fullDiskAccess = "Full Disk Access"
    case filesAndFolders = "Files and Folders"
    case speechRecognition = "Speech Recognition"
    case developerTools = "Developer Tools"
    case systemAdministration = "System Administration"
    case other = "Other"

    static func < (lhs: PrivacyCategory, rhs: PrivacyCategory) -> Bool {
        let order = PrivacyCategory.allCases
        return order.firstIndex(of: lhs)! < order.firstIndex(of: rhs)!
    }

    var symbol: String {
        switch self {
        case .camera: "camera"
        case .microphone: "mic"
        case .location: "location"
        case .contacts: "person.crop.circle"
        case .calendars: "calendar"
        case .reminders: "checklist"
        case .photos: "photo.on.rectangle"
        case .bluetooth: "dot.radiowaves.right"
        case .localNetwork: "network"
        case .automation: "wand.and.rays"
        case .accessibility: "accessibility"
        case .screenRecording: "rectangle.dashed.badge.record"
        case .inputMonitoring: "keyboard"
        case .fullDiskAccess: "externaldrive.badge.person.crop"
        case .filesAndFolders: "folder.badge.person.crop"
        case .speechRecognition: "waveform"
        case .developerTools: "hammer"
        case .systemAdministration: "gearshape.2"
        case .other: "hand.raised"
        }
    }

    /// Whether macOS expects this area to be declared in Info.plist at all.
    ///
    /// Accessibility, Input Monitoring, Full Disk Access and Developer Tools are granted in
    /// System Settings and have no usage-description key. Forcing them into the declaration
    /// model would print "Not Declared" beside four categories that nothing could ever declare,
    /// which reads as a finding and is not one.
    var usesUsageDescriptions: Bool {
        switch self {
        case .accessibility, .inputMonitoring, .fullDiskAccess, .developerTools: false
        default: true
        }
    }

    /// What the area is, in one sentence, for a reader who is not a developer.
    var explanation: String {
        switch self {
        case .camera: "Capturing video or stills from a camera attached to this Mac."
        case .microphone: "Capturing audio from a microphone or other audio input."
        case .location: "Reading where this Mac is, from Location Services."
        case .contacts: "Reading or changing the entries in Contacts."
        case .calendars: "Reading or changing events in Calendar."
        case .reminders: "Reading or changing lists in Reminders."
        case .photos: "Reading the Photos library, or adding to it."
        case .bluetooth: "Talking to Bluetooth devices around this Mac."
        case .localNetwork: "Finding and talking to devices on the network this Mac is joined to."
        case .automation: "Controlling other applications through Apple Events."
        case .accessibility: "Controlling this Mac the way assistive software does: reading and driving other apps' windows."
        case .screenRecording: "Reading what is on screen, including other applications' windows."
        case .inputMonitoring: "Reading keyboard and pointer input while another application is in front."
        case .fullDiskAccess: "Reading files macOS otherwise keeps from applications, including other apps' data."
        case .filesAndFolders: "Reading protected folders such as Desktop, Documents, Downloads and attached volumes."
        case .speechRecognition: "Sending speech for recognition."
        case .developerTools: "Running software that macOS treats as developer tooling."
        case .systemAdministration: "Changing system-wide settings that need administrative rights."
        case .other: "Privacy metadata that does not belong to one of the areas above."
        }
    }

    /// §53: what the four layers mean *for this category*, so the wording on screen never
    /// implies that a declaration is an access.
    var declarationExplanation: String {
        switch self {
        // Half of this area has a key and half does not. Capturing what the Mac plays needs
        // NSAudioCaptureUsageDescription; capturing the screen itself is granted in System
        // Settings and declared nowhere.
        case .screenRecording:
            "Recording system audio is declared with a usage description. Recording the screen is not declared at all: macOS grants it in System Settings."
        case _ where usesUsageDescriptions:
            "The app includes a usage description explaining why it may ask for \(rawValue.lowercased()) access. That is a statement of intent, not an access."
        default:
            "macOS has no Info.plist key for \(rawValue). It is granted in System Settings, so there is nothing here for an app to declare."
        }
    }

    var permissionExplanation: String {
        "macOS decides whether \(rawValue.lowercased()) access has been granted, and records that decision outside the app."
    }

    var activityExplanation: String {
        "App Anatomy does not watch whether this app is using \(rawValue.lowercased()). Nothing observed is not the same as never used."
    }
}

// MARK: - Declarations

/// One privacy key macOS knows about, and what it is for.
struct PrivacyDefinition: Sendable, Equatable {
    /// Where the key means anything. A key that belongs to another platform is recorded as such
    /// rather than reported as a mistake: shared codebases ship iOS keys in macOS bundles every
    /// day, and that is not a finding.
    enum Availability: String, Sendable, Codable {
        case macOS = "Used on macOS"
        case otherPlatform = "Not used on macOS"
        case unknown = "Unknown"
    }

    let key: String
    let category: PrivacyCategory
    /// A named part of a category, where macOS asks for one area in more than one way:
    /// Location's When In Use and Always, Photos' read access and add-only.
    let variant: String?
    let displayName: String
    let explanation: String
    let availability: Availability
    let deprecated: Bool
    let replacementKey: String?

    init(_ key: String, _ category: PrivacyCategory, variant: String? = nil, _ displayName: String,
         _ explanation: String, availability: Availability = .macOS,
         deprecated: Bool = false, replacedBy replacementKey: String? = nil) {
        self.key = key
        self.category = category
        self.variant = variant
        self.displayName = displayName
        self.explanation = explanation
        self.availability = availability
        self.deprecated = deprecated
        self.replacementKey = replacementKey
    }
}

/// One entitlement that supports a privacy-sensitive area, and what carrying it means.
///
/// An entitlement is a signed capability. It is not permission and it is not use: a sandboxed
/// app cannot reach the camera without `com.apple.security.device.camera`, and carrying that
/// entitlement still tells you nothing about whether the camera was ever switched on.
struct PrivacyCapabilityDefinition: Sendable, Equatable {
    let key: String
    let category: PrivacyCategory
    let displayName: String
    let meaning: String

    init(_ key: String, _ category: PrivacyCategory, _ displayName: String, _ meaning: String) {
        self.key = key
        self.category = category
        self.displayName = displayName
        self.meaning = meaning
    }
}

enum PrivacyCatalog {
    // MARK: Usage descriptions

    /// Every usage-description key this build knows, macOS-relevant ones first in intent.
    static let definitions: [PrivacyDefinition] = [
        .init("NSCameraUsageDescription", .camera, "Camera",
              "Why the app may ask to use a camera."),
        .init("NSMicrophoneUsageDescription", .microphone, "Microphone",
              "Why the app may ask to use an audio input."),
        // Capturing what the Mac is playing is a different permission from listening to a
        // microphone, and macOS files it with screen recording — the System Settings pane is
        // called Screen & System Audio Recording.
        .init("NSAudioCaptureUsageDescription", .screenRecording, variant: "System Audio", "System Audio Capture",
              "Why the app may ask to record the audio this Mac is playing."),

        .init("NSLocationUsageDescription", .location, variant: "Location (legacy)", "Location",
              "The original macOS location key, still honoured.",
              deprecated: true, replacedBy: "NSLocationWhenInUseUsageDescription"),
        .init("NSLocationWhenInUseUsageDescription", .location, variant: "When In Use", "Location When In Use",
              "Why the app may ask for location while it is being used."),
        .init("NSLocationAlwaysAndWhenInUseUsageDescription", .location, variant: "Always and When In Use",
              "Location Always and When In Use",
              "Why the app may ask for location whether or not it is in front."),
        .init("NSLocationAlwaysUsageDescription", .location, variant: "Always", "Location Always",
              "The older always-on location key.",
              deprecated: true, replacedBy: "NSLocationAlwaysAndWhenInUseUsageDescription"),

        .init("NSContactsUsageDescription", .contacts, "Contacts",
              "Why the app may ask to read or change Contacts."),

        .init("NSCalendarsUsageDescription", .calendars, variant: "Calendars", "Calendars",
              "Why the app may ask to read or change Calendar."),
        .init("NSCalendarsFullAccessUsageDescription", .calendars, variant: "Full Access", "Calendars Full Access",
              "Why the app may ask to read as well as write calendar events."),
        .init("NSCalendarsWriteOnlyAccessUsageDescription", .calendars, variant: "Write Only", "Calendars Write Only",
              "Why the app may ask to add events without reading existing ones."),

        .init("NSRemindersUsageDescription", .reminders, variant: "Reminders", "Reminders",
              "Why the app may ask to read or change Reminders."),
        .init("NSRemindersFullAccessUsageDescription", .reminders, variant: "Full Access", "Reminders Full Access",
              "Why the app may ask for full access to Reminders."),

        .init("NSPhotoLibraryUsageDescription", .photos, variant: "Read Access", "Photo Library",
              "Why the app may ask to read the Photos library."),
        .init("NSPhotoLibraryAddUsageDescription", .photos, variant: "Add Only", "Photo Library Additions",
              "Why the app may ask to add to the Photos library without reading it."),

        .init("NSBluetoothAlwaysUsageDescription", .bluetooth, variant: "Bluetooth", "Bluetooth",
              "Why the app may ask to use Bluetooth."),
        .init("NSBluetoothPeripheralUsageDescription", .bluetooth, variant: "Bluetooth (legacy)",
              "Bluetooth Peripheral",
              "The older Bluetooth key, superseded but still read.",
              deprecated: true, replacedBy: "NSBluetoothAlwaysUsageDescription"),

        .init("NSLocalNetworkUsageDescription", .localNetwork, "Local Network",
              "Why the app may ask to find and talk to devices on the local network."),

        .init("NSAppleEventsUsageDescription", .automation, "Apple Events",
              "Why the app may ask to control other applications."),

        .init("NSSpeechRecognitionUsageDescription", .speechRecognition, "Speech Recognition",
              "Why the app may ask to send speech for recognition."),

        .init("NSSystemAdministrationUsageDescription", .systemAdministration, "System Administration",
              "Why the app may ask for administrative rights over system settings."),

        .init("NSDesktopFolderUsageDescription", .filesAndFolders, variant: "Desktop", "Desktop Folder",
              "Why the app may ask to read the Desktop folder."),
        .init("NSDocumentsFolderUsageDescription", .filesAndFolders, variant: "Documents", "Documents Folder",
              "Why the app may ask to read the Documents folder."),
        .init("NSDownloadsFolderUsageDescription", .filesAndFolders, variant: "Downloads", "Downloads Folder",
              "Why the app may ask to read the Downloads folder."),
        .init("NSNetworkVolumesUsageDescription", .filesAndFolders, variant: "Network Volumes", "Network Volumes",
              "Why the app may ask to read files on network volumes."),
        .init("NSRemovableVolumesUsageDescription", .filesAndFolders, variant: "Removable Volumes", "Removable Volumes",
              "Why the app may ask to read files on removable volumes."),
        .init("NSFileProviderDomainUsageDescription", .filesAndFolders, variant: "File Provider Domains",
              "File Provider Domains",
              "Why the app may ask to read files managed by a file provider."),
        .init("NSFileProviderPresenceUsageDescription", .filesAndFolders, variant: "File Provider Presence",
              "File Provider Presence",
              "Why the app may ask which file providers are present."),

        .init("NSMediaLibraryUsageDescription", .other, "Media Library",
              "Why the app may ask to read the Apple Music library."),
        .init("NSFocusStatusUsageDescription", .other, "Focus Status",
              "Why the app may ask whether a Focus is switched on."),
        .init("NSSiriUsageDescription", .other, "Siri",
              "Why the app may ask to send data to Siri."),
        .init("NSUserTrackingUsageDescription", .other, "Tracking",
              "App Tracking Transparency, which macOS does not present.",
              availability: .otherPlatform),
        .init("NSMotionUsageDescription", .other, "Motion",
              "Motion and fitness data, which macOS does not collect.",
              availability: .otherPlatform),
        .init("NSHealthShareUsageDescription", .other, "Health (Read)",
              "HealthKit reads. HealthKit is not available on macOS.",
              availability: .otherPlatform),
        .init("NSHealthUpdateUsageDescription", .other, "Health (Write)",
              "HealthKit writes. HealthKit is not available on macOS.",
              availability: .otherPlatform),
        .init("NSHomeKitUsageDescription", .other, "HomeKit",
              "HomeKit accessories. HomeKit is not available on macOS.",
              availability: .otherPlatform),
        .init("NSFaceIDUsageDescription", .other, "Face ID",
              "Face ID, which macOS does not provide.",
              availability: .otherPlatform),
        .init("NSNearbyInteractionUsageDescription", .other, "Nearby Interaction",
              "Ultra-wideband distance measurement between devices.",
              availability: .otherPlatform)
    ]

    private static let definitionsByKey: [String: PrivacyDefinition] =
        Dictionary(definitions.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

    static func definition(for key: String) -> PrivacyDefinition? { definitionsByKey[key] }

    /// The named parts of a category, in declaration order, so Location can show When In Use and
    /// Always separately instead of collapsing them into one "declared".
    static func variants(of category: PrivacyCategory) -> [PrivacyDefinition] {
        definitions.filter { $0.category == category && $0.variant != nil }
    }

    /// Whether a key is one macOS would read as a privacy usage description at all.
    static func isUsageDescriptionKey(_ key: String) -> Bool {
        key.hasPrefix("NS") && key.hasSuffix("UsageDescription")
    }

    // MARK: Capabilities

    /// Entitlements that support a privacy-sensitive area.
    ///
    /// Sandbox entitlements are the reliable ones: without them a sandboxed app cannot reach the
    /// resource at all. The network pair is deliberately worded as general networking, because
    /// local network access needs them and so does every other kind of connection — reading
    /// `network.client` as "talks to your local network" would be a false positive.
    static let capabilities: [PrivacyCapabilityDefinition] = [
        .init("com.apple.security.device.camera", .camera, "Camera",
              "Sandbox access to a camera. Without it a sandboxed app cannot reach one."),
        .init("com.apple.security.device.audio-input", .microphone, "Audio Input",
              "Sandbox access to an audio input."),
        .init("com.apple.security.device.microphone", .microphone, "Microphone",
              "The older spelling of the audio-input entitlement."),
        .init("com.apple.security.personal-information.location", .location, "Location",
              "Sandbox access to Location Services."),
        .init("com.apple.security.personal-information.addressbook", .contacts, "Contacts",
              "Sandbox access to Contacts."),
        .init("com.apple.developer.contacts.notes", .contacts, "Contact Notes",
              "Access to the notes field of contacts, which needs Apple's approval."),
        .init("com.apple.security.personal-information.calendars", .calendars, "Calendars",
              "Sandbox access to Calendar."),
        .init("com.apple.security.personal-information.photos-library", .photos, "Photo Library",
              "Sandbox access to the Photos library."),
        .init("com.apple.security.device.bluetooth", .bluetooth, "Bluetooth",
              "Sandbox access to Bluetooth devices."),
        .init("com.apple.security.automation.apple-events", .automation, "Apple Events",
              "Sandbox permission to send Apple Events to other applications."),
        .init("com.apple.security.temporary-exception.apple-events", .automation, "Apple Events Exception",
              "A sandbox exception naming the applications this one may control."),
        .init("com.apple.security.network.client", .localNetwork, "Outgoing Connections",
              "Outgoing network connections. Required for local network access, and for every other kind of connection too."),
        .init("com.apple.security.network.server", .localNetwork, "Incoming Connections",
              "Listening for incoming connections. Required for local network services, and not specific to them."),
        .init("com.apple.developer.networking.multicast", .localNetwork, "Multicast Networking",
              "Sending and receiving multicast and broadcast on the local network, which needs Apple's approval."),
        .init("com.apple.security.files.user-selected.read-only", .filesAndFolders, "User-selected Files · Read Only",
              "Files the person opens through an open panel or drag."),
        .init("com.apple.security.files.user-selected.read-write", .filesAndFolders, "User-selected Files · Read / Write",
              "Files the person opens or saves through a panel or drag."),
        .init("com.apple.security.files.downloads.read-only", .filesAndFolders, "Downloads · Read Only",
              "The Downloads folder, without a prompt."),
        .init("com.apple.security.files.downloads.read-write", .filesAndFolders, "Downloads · Read / Write",
              "The Downloads folder, without a prompt."),
        .init("com.apple.security.temporary-exception.files.absolute-path.read-only", .filesAndFolders,
              "Absolute Path Exception · Read Only", "A sandbox exception naming paths outside the container."),
        .init("com.apple.security.temporary-exception.files.absolute-path.read-write", .filesAndFolders,
              "Absolute Path Exception · Read / Write", "A sandbox exception naming paths outside the container."),
        .init("com.apple.security.temporary-exception.files.home-relative-path.read-only", .filesAndFolders,
              "Home-relative Path Exception · Read Only", "A sandbox exception naming paths inside the home folder."),
        .init("com.apple.security.temporary-exception.files.home-relative-path.read-write", .filesAndFolders,
              "Home-relative Path Exception · Read / Write", "A sandbox exception naming paths inside the home folder."),
        .init("com.apple.developer.speech-recognition", .speechRecognition, "Speech Recognition",
              "Access to the speech recognition service.")
    ]

    private static let capabilitiesByKey: [String: PrivacyCapabilityDefinition] =
        Dictionary(capabilities.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

    static func capability(for key: String) -> PrivacyCapabilityDefinition? { capabilitiesByKey[key] }

    /// Apple's private pre-grant entitlements, whose value names the services they cover.
    ///
    /// Only Apple can sign these, and they are why a system app reaches the microphone without
    /// ever prompting. Reading them tells us which areas the code is built to reach; it is still
    /// a capability, and still not an observation of use.
    static let preGrantEntitlementKeys = ["com.apple.private.tcc.allow",
                                          "com.apple.private.tcc.allow.overridable"]

    /// TCC service names, as they appear in those entitlements, mapped to the areas they govern.
    static func category(forService service: String) -> PrivacyCategory? {
        switch service {
        case "kTCCServiceCamera": .camera
        case "kTCCServiceMicrophone": .microphone
        case "kTCCServiceAudioCapture": .screenRecording
        case "kTCCServiceLocation", "kTCCServiceLiverpool": .location
        case "kTCCServiceAddressBook": .contacts
        case "kTCCServiceCalendar": .calendars
        case "kTCCServiceReminders": .reminders
        case "kTCCServicePhotos", "kTCCServicePhotosAdd": .photos
        case "kTCCServiceBluetoothAlways", "kTCCServiceBluetoothPeripheral": .bluetooth
        case "kTCCServiceAppleEvents": .automation
        case "kTCCServiceAccessibility": .accessibility
        case "kTCCServiceScreenCapture": .screenRecording
        case "kTCCServiceListenEvent", "kTCCServicePostEvent": .inputMonitoring
        case "kTCCServiceSystemPolicyAllFiles": .fullDiskAccess
        case "kTCCServiceSystemPolicyDesktopFolder", "kTCCServiceSystemPolicyDocumentsFolder",
             "kTCCServiceSystemPolicyDownloadsFolder", "kTCCServiceSystemPolicyNetworkVolumes",
             "kTCCServiceSystemPolicyRemovableVolumes", "kTCCServiceFileProviderDomain",
             "kTCCServiceFileProviderPresence", "kTCCServiceUbiquity": .filesAndFolders
        case "kTCCServiceSpeechRecognition": .speechRecognition
        case "kTCCServiceDeveloperTool": .developerTools
        case "kTCCServiceSystemPolicySysAdminFiles": .systemAdministration
        case "kTCCServiceMediaLibrary", "kTCCServiceMotion", "kTCCServiceWillow",
             "kTCCServiceFocusStatus", "kTCCServiceUserTracking": .other
        default: nil
        }
    }

    /// The same service names in words, for a reader who has never seen one.
    static func serviceName(_ service: String) -> String {
        guard service.hasPrefix("kTCCService") else { return service }
        let bare = String(service.dropFirst("kTCCService".count))
        var words = ""
        for character in bare {
            if character.isUppercase, !words.isEmpty { words.append(" ") }
            words.append(character)
        }
        return words
    }

    /// An Apple Events target named in a sandbox exception, in words where the identifier is one
    /// of the applications macOS ships. An identifier nobody recognises is shown as written.
    static func automationTarget(_ identifier: String) -> String? {
        switch identifier {
        case "com.apple.finder": "Finder"
        case "com.apple.systemevents": "System Events"
        case "com.apple.systempreferences": "System Settings"
        case "com.apple.Terminal": "Terminal"
        case "com.apple.Safari": "Safari"
        case "com.apple.mail": "Mail"
        case "com.apple.iCal": "Calendar"
        case "com.apple.AddressBook": "Contacts"
        case "com.apple.reminders": "Reminders"
        case "com.apple.Notes": "Notes"
        case "com.apple.Photos": "Photos"
        case "com.apple.Music", "com.apple.iTunes": "Music"
        case "com.apple.TV": "TV"
        case "com.apple.iChat", "com.apple.MobileSMS": "Messages"
        case "com.apple.ScriptEditor2": "Script Editor"
        case "com.apple.dt.Xcode": "Xcode"
        case "com.apple.Preview": "Preview"
        case "com.apple.QuickTimePlayerX": "QuickTime Player"
        case "com.apple.Automator": "Automator"
        default: nil
        }
    }

    // MARK: Privacy manifest vocabulary

    /// A data type identifier from a privacy manifest, in words, with the group Apple files it
    /// under. An identifier this build has not been taught is returned unchanged.
    static func dataType(_ identifier: String) -> (name: String, group: String) {
        guard let entry = dataTypes[identifier] else {
            return (identifier.replacingOccurrences(of: "NSPrivacyCollectedDataType", with: ""), "Other")
        }
        return entry
    }

    static func isKnownDataType(_ identifier: String) -> Bool { dataTypes[identifier] != nil }

    private static let dataTypes: [String: (name: String, group: String)] = [
        "NSPrivacyCollectedDataTypeName": ("Name", "Contact Info"),
        "NSPrivacyCollectedDataTypeEmailAddress": ("Email Address", "Contact Info"),
        "NSPrivacyCollectedDataTypePhoneNumber": ("Phone Number", "Contact Info"),
        "NSPrivacyCollectedDataTypePhysicalAddress": ("Physical Address", "Contact Info"),
        "NSPrivacyCollectedDataTypeOtherUserContactInfo": ("Other Contact Info", "Contact Info"),
        "NSPrivacyCollectedDataTypeHealth": ("Health", "Health and Fitness"),
        "NSPrivacyCollectedDataTypeFitness": ("Fitness", "Health and Fitness"),
        "NSPrivacyCollectedDataTypePaymentInfo": ("Payment Info", "Financial Info"),
        "NSPrivacyCollectedDataTypeCreditInfo": ("Credit Info", "Financial Info"),
        "NSPrivacyCollectedDataTypeOtherFinancialInfo": ("Other Financial Info", "Financial Info"),
        "NSPrivacyCollectedDataTypePreciseLocation": ("Precise Location", "Location"),
        "NSPrivacyCollectedDataTypeCoarseLocation": ("Coarse Location", "Location"),
        "NSPrivacyCollectedDataTypeSensitiveInfo": ("Sensitive Info", "Sensitive Info"),
        "NSPrivacyCollectedDataTypeContacts": ("Contacts", "Contacts"),
        "NSPrivacyCollectedDataTypeEmailsOrTextMessages": ("Emails or Text Messages", "User Content"),
        "NSPrivacyCollectedDataTypePhotosorVideos": ("Photos or Videos", "User Content"),
        "NSPrivacyCollectedDataTypeAudioData": ("Audio Data", "User Content"),
        "NSPrivacyCollectedDataTypeGameplayContent": ("Gameplay Content", "User Content"),
        "NSPrivacyCollectedDataTypeCustomerSupport": ("Customer Support", "User Content"),
        "NSPrivacyCollectedDataTypeOtherUserContent": ("Other User Content", "User Content"),
        "NSPrivacyCollectedDataTypeBrowsingHistory": ("Browsing History", "Browsing History"),
        "NSPrivacyCollectedDataTypeSearchHistory": ("Search History", "Search History"),
        "NSPrivacyCollectedDataTypeUserID": ("User ID", "Identifiers"),
        "NSPrivacyCollectedDataTypeDeviceID": ("Device ID", "Identifiers"),
        "NSPrivacyCollectedDataTypePurchaseHistory": ("Purchase History", "Purchases"),
        "NSPrivacyCollectedDataTypeProductInteraction": ("Product Interaction", "Usage Data"),
        "NSPrivacyCollectedDataTypeAdvertisingData": ("Advertising Data", "Usage Data"),
        "NSPrivacyCollectedDataTypeOtherUsageData": ("Other Usage Data", "Usage Data"),
        "NSPrivacyCollectedDataTypeCrashData": ("Crash Data", "Diagnostics"),
        "NSPrivacyCollectedDataTypePerformanceData": ("Performance Data", "Diagnostics"),
        "NSPrivacyCollectedDataTypeOtherDiagnosticData": ("Other Diagnostic Data", "Diagnostics"),
        "NSPrivacyCollectedDataTypeEnvironmentScanning": ("Environment Scanning", "Surroundings"),
        "NSPrivacyCollectedDataTypeHands": ("Hands", "Body"),
        "NSPrivacyCollectedDataTypeHead": ("Head", "Body"),
        "NSPrivacyCollectedDataTypeOtherDataTypes": ("Other Data Types", "Other")
    ]

    /// A declared purpose, in words.
    static func purpose(_ identifier: String) -> String {
        switch identifier {
        case "NSPrivacyCollectedDataTypePurposeThirdPartyAdvertising": "Third-Party Advertising"
        case "NSPrivacyCollectedDataTypePurposeDeveloperAdvertising": "Developer's Advertising or Marketing"
        case "NSPrivacyCollectedDataTypePurposeAnalytics": "Analytics"
        case "NSPrivacyCollectedDataTypePurposeProductPersonalization": "Product Personalization"
        case "NSPrivacyCollectedDataTypePurposeAppFunctionality": "App Functionality"
        case "NSPrivacyCollectedDataTypePurposeOther": "Other Purposes"
        default: identifier.replacingOccurrences(of: "NSPrivacyCollectedDataTypePurpose", with: "")
        }
    }

    /// A required-reason API category, in words.
    static func apiCategory(_ identifier: String) -> String {
        apiCategories[identifier]
            ?? identifier.replacingOccurrences(of: "NSPrivacyAccessedAPICategory", with: "")
    }

    static func isKnownAPICategory(_ identifier: String) -> Bool { apiCategories[identifier] != nil }

    private static let apiCategories: [String: String] = [
        "NSPrivacyAccessedAPICategoryFileTimestamp": "File Timestamp APIs",
        "NSPrivacyAccessedAPICategorySystemBootTime": "System Boot Time APIs",
        "NSPrivacyAccessedAPICategoryDiskSpace": "Disk Space APIs",
        "NSPrivacyAccessedAPICategoryActiveKeyboards": "Active Keyboard APIs",
        "NSPrivacyAccessedAPICategoryUserDefaults": "User Defaults APIs"
    ]

    /// What a declared reason code means. A code this build does not know returns nil, and the
    /// raw code is shown on its own rather than beside an invented explanation.
    static func reason(_ code: String) -> String? { reasons[code] }

    private static let reasons: [String: String] = [
        "DDA9.1": "Display a file timestamp to the person using the device.",
        "C617.1": "Read timestamps of files inside the app's own container, group container or CloudKit container.",
        "3B52.1": "Read timestamps of files the person explicitly gave the app.",
        "0A2A.1": "A third-party SDK wrapping a file-provider API on the app's behalf.",
        "35F9.1": "Measure how much time has passed between events inside the app.",
        "8FFB.1": "Turn event times into absolute timestamps for events the app records.",
        "3D61.1": "Turn event times into absolute timestamps for events the person started.",
        "85F4.1": "Show available disk space to the person using the device.",
        "E174.1": "Check there is enough space before writing, or to avoid running out.",
        "7D9E.1": "Check disk space because the person explicitly asked.",
        "B728.1": "A third-party SDK wrapping a file-provider API on the app's behalf.",
        "3EC4.1": "The app is a custom keyboard and needs to know which keyboards are active.",
        "54BD.1": "Customise what is shown in response to something the person did.",
        "CA92.1": "Read and write the app's own user defaults, which nothing else can see.",
        "1C8F.1": "A third-party SDK providing a wrapper over the app's own user defaults.",
        "C56D.1": "Read and write user defaults shared with other apps from the same developer.",
        "AC6B.1": "Read the managed-configuration keys an MDM profile sets for the app."
    ]
}
