import Foundation

/// What an application is made of.
///
/// The file tree in `AnatomyReport` answers "what files are inside this .app". That is the
/// question Finder already answers. This type answers the one Finder cannot: which of those
/// files are executable code, which are frameworks, helpers, services or extensions, which
/// component belongs to which parent, what the application offers macOS, and how the pieces
/// fit together.
///
/// The progression is deliberate — files become components, components get roles, roles get
/// relationships — and each step is a separate, checkable claim rather than one opaque verdict.
/// Everything here is derived from metadata and file structure. Nothing in this file loads,
/// maps or runs any of the code it describes.
struct BundleAnatomy: Sendable {
    let url: URL
    let kind: BundleKind
    let identity: BundleIdentity
    let metadata: BundleMetadata?
    /// Why the Info.plist could not be read, when it could not. Structure is still inspected.
    let metadataIssue: String?
    let mainExecutable: BundleComponent?
    let components: [BundleComponent]
    let directories: [BundleDirectory]
    let resources: BundleResourceSummary
    let observations: [BundleObservation]
    let relationships: [BundleRelationship]
    /// Runtimes the bundle appears to ship, each with the files that say so.
    let runtimes: [BundleRuntime]
    /// Things shipped more than once inside this one bundle.
    let duplicates: [BundleDuplicate]
    /// Scripts the bundle carries, with the interpreter their shebang names.
    let scripts: [BundleScript]
    /// The icon file the bundle actually ships, found from what Info.plist declares.
    ///
    /// The declared name and the file on disk are separate facts, and this is the second one:
    /// `nil` with a declared name means the bundle names an icon it does not carry. Deliberately
    /// not asked of the system — NSWorkspace serves a cached rendering that can outlive the
    /// file it came from, which makes it the wrong witness for what a bundle contains.
    let iconPath: String?
    /// Total logical size of the bundle, as the file scan measured it.
    let totalBytes: Int64
    let fileCount: Int
    /// Partial results: the file scan hit a limit, or part of the bundle could not be read.
    let issues: [String]
    let inspectedAt: Date

    // MARK: Structure

    /// The counted summary — three executables, fourteen frameworks, two services.
    ///
    /// Grouped by type rather than by folder, because the reader's question is "how much of
    /// this is code and of what kind", and an application is free to put an XPC service
    /// somewhere other than `Contents/XPCServices`.
    struct StructureGroup: Sendable, Identifiable {
        let type: BundleComponentType
        /// Every component of this type, nested ones included.
        let count: Int
        /// The size of the outermost ones only.
        ///
        /// Counting nested components too would bill the same bytes twice — the XPC service
        /// inside Sparkle.framework is already inside the framework's own size — and the rows
        /// would add up to more than the bundle. The count still includes them, because "two
        /// XPC services" is true however deep they sit.
        let bytes: Int64
        /// Whether some of the counted components sit inside another, which is why the size
        /// beside the count does not cover all of them.
        let hasNested: Bool
        var id: String { type.rawValue }
    }

    var structure: [StructureGroup] {
        BundleComponentType.presentationOrder.compactMap { type in
            let members = components.filter { $0.type == type }
            guard !members.isEmpty else { return nil }
            let outermost = members.filter { $0.parentID == nil }
            return StructureGroup(type: type, count: members.count,
                                  bytes: outermost.reduce(0) { $0 + $1.bytes },
                                  hasNested: outermost.count != members.count)
        }
    }

    /// The components that account for the most space, largest first.
    ///
    /// Nested components are excluded so the same bytes are not reported twice: a framework
    /// that ships its own updater is one shipped thing, and counting the updater separately
    /// beside it would make the breakdown add up to more than the bundle.
    func largestComponents(limit: Int = 8) -> [BundleComponent] {
        let outermost = components.filter { $0.parentID == nil }
        return Array(outermost.sorted { $0.bytes > $1.bytes }.prefix(limit))
    }

    /// Where the bundle's bytes went, in categories that add up to the whole.
    struct SizeSlice: Sendable, Identifiable {
        let title: String
        let bytes: Int64
        var id: String { title }
    }

    var sizeBreakdown: [SizeSlice] {
        var slices: [SizeSlice] = []
        var accounted: Int64 = 0
        if let mainExecutable {
            slices.append(SizeSlice(title: "Main Executable", bytes: mainExecutable.bytes))
            accounted += mainExecutable.bytes
        }
        for group in structure where group.type != .mainExecutable && group.bytes > 0 {
            slices.append(SizeSlice(title: group.type.plural, bytes: group.bytes))
            accounted += group.bytes
        }
        if resources.totalBytes > 0 {
            slices.append(SizeSlice(title: "Resources", bytes: resources.totalBytes))
            accounted += resources.totalBytes
        }
        // Whatever the named categories did not cover. Shown rather than dropped, so the parts
        // always add up to the size in the header and the reader can trust the arithmetic.
        let other = totalBytes - accounted
        if other > 0 { slices.append(SizeSlice(title: "Other", bytes: other)) }
        return slices.sorted { $0.bytes > $1.bytes }
    }

    // MARK: Aggregates

    /// Which architectures each part of the application supports.
    ///
    /// Aggregated because a Universal application can ship an Intel-only helper, and the
    /// application's own header says nothing about that.
    struct ArchitectureEntry: Sendable, Identifiable {
        let component: String
        let architectures: [String]
        var id: String { component }
        var summary: String { architectures.isEmpty ? "Not identified" : architectures.joined(separator: ", ") }
    }

    var architectures: [ArchitectureEntry] {
        codeComponents.filter { !$0.architectures.isEmpty }
            .map { ArchitectureEntry(component: $0.name, architectures: $0.architectures) }
    }

    /// Every architecture any executable part of the bundle supports.
    var allArchitectures: [String] {
        var unique: [String] = []
        for name in codeComponents.flatMap(\.architectures) where !unique.contains(name) { unique.append(name) }
        return unique.sorted()
    }

    /// Architectures the main executable has but some other component does not.
    var architectureGaps: [BundleComponent] {
        guard let main = mainExecutable, !main.architectures.isEmpty else { return [] }
        let expected = Set(main.architectures)
        return codeComponents.filter { component in
            !component.architectures.isEmpty && !Set(component.architectures).isSuperset(of: expected)
        }
    }

    /// What each part declares as its oldest supported macOS.
    struct DeploymentEntry: Sendable, Identifiable {
        let component: String
        /// From the Info.plist, for bundles that have one.
        let declared: String?
        /// From the Mach-O build command, for components whose binary was read.
        let built: String?
        var id: String { component }
    }

    let deployment: [DeploymentEntry]
    var launchd: LaunchdDeclaration.BundledSnapshot = .unavailable
    var componentInventoryPartial = true

    /// The highest minimum any component requires, which is what the application effectively needs.
    var effectiveMinimumSystem: String? {
        let versions = deployment.flatMap { [$0.declared, $0.built].compactMap { $0 } }
            + [metadata?.minimumSystemVersion].compactMap { $0 }
        return versions.max { BundleAnatomy.compare($0, $1) == .orderedAscending }
    }

    /// Numeric comparison of dotted versions. "10.15" must sort below "9.0" the way a person
    /// reads it, which string ordering gets backwards.
    static func compare(_ left: String, _ right: String) -> ComparisonResult {
        let l = left.split(separator: ".").map { Int($0) ?? 0 }
        let r = right.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(l.count, r.count) {
            let a = index < l.count ? l[index] : 0
            let b = index < r.count ? r[index] : 0
            if a != b { return a < b ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    // MARK: Integrations

    var urlSchemes: [String] {
        var unique: [String] = []
        for scheme in (metadata?.urlTypes ?? []).flatMap(\.schemes) where !unique.contains(scheme) {
            unique.append(scheme)
        }
        return unique
    }

    /// Every file extension the bundle offers to open, from document types and declared UTIs.
    var fileExtensions: [String] {
        let declared = (metadata?.documentTypes ?? []).flatMap(\.extensions)
            + (metadata?.exportedTypes ?? []).flatMap(\.extensions)
            + (metadata?.importedTypes ?? []).flatMap(\.extensions)
        var unique: [String] = []
        for name in declared.map({ $0.lowercased() }) where !unique.contains(name) { unique.append(name) }
        return unique.sorted()
    }

    var privacyManifestCount: Int { resources.privacyManifests.count }

    // MARK: Health

    /// Whether the bundle has the parts a bundle of its kind is defined to have.
    ///
    /// Deliberately narrow, and deliberately not alarming. "Incomplete" means a structural
    /// part is missing, not that anything is wrong with the application: a plug-in bundle
    /// with no executable is perfectly ordinary, and an app that shipped without its declared
    /// binary is a build mistake, not an attack.
    enum Health: String, Sendable {
        case complete = "Complete"
        case incomplete = "Incomplete"
        case unreadable = "Partly Unreadable"
    }

    var health: Health {
        if metadata == nil { return .incomplete }
        if observations.contains(where: { $0.type == .missingMainExecutable }) { return .incomplete }
        if observations.contains(where: { $0.type == .accessRestricted }) { return .unreadable }
        return .complete
    }

    /// The components that carry executable code, which is what most questions are really about.
    var codeComponents: [BundleComponent] {
        components.filter(\.type.isCode)
    }

    func component(id: String) -> BundleComponent? { components.first { $0.id == id } }

    /// The components hanging directly off this one — a framework inside a helper app.
    func children(of component: BundleComponent) -> [BundleComponent] {
        components.filter { $0.parentID == component.id }
    }

    /// Components signed by a team other than the application's, which is worth knowing and is
    /// not by itself a fault — a legitimately licensed framework can carry its vendor's team.
    var componentsFromOtherTeams: [BundleComponent] {
        guard let team = identity.teamIdentifier else { return [] }
        return components.filter { component in
            guard let componentTeam = component.signing?.teamID else { return false }
            return componentTeam != team
        }
    }

    /// Components whose own signature was read and found absent.
    ///
    /// Strictly those that were *checked*: a component whose signature has not been read is
    /// not reported here, because "not looked at" and "not signed" are different answers.
    var unsignedComponents: [BundleComponent] {
        components.filter { $0.signing?.presence == .unsigned }
    }

    var executableScripts: [BundleScript] { scripts.filter(\.isExecutable) }

    func relationships(for componentID: String) -> [BundleRelationship] {
        relationships.filter { $0.source == componentID || $0.target == componentID }
    }
}

// MARK: - Kind

/// What sort of bundle is being inspected.
///
/// The inspector is not only pointed at `/Applications/*.app`. A framework, an XPC service, an
/// extension or a plug-in can be inspected on its own, and each has a different shape: assuming
/// every bundle keeps its executable in `Contents/MacOS` would make a framework look broken.
enum BundleKind: String, Sendable, CaseIterable {
    case application = "macOS Application"
    case framework = "Framework"
    case xpcService = "XPC Service"
    case appExtension = "App Extension"
    case plugin = "Plug-in"
    case quickLookPlugin = "Quick Look Plug-in"
    case spotlightImporter = "Spotlight Importer"
    case preferencePane = "Preference Pane"
    case screenSaver = "Screen Saver"
    case bundle = "Bundle"
    case unknown = "Unrecognized Bundle"

    var symbol: String {
        switch self {
        case .application: "macwindow"
        case .framework: "square.stack.3d.up"
        case .xpcService: "point.3.connected.trianglepath.dotted"
        case .appExtension: "puzzlepiece.extension"
        case .plugin, .quickLookPlugin, .spotlightImporter, .preferencePane, .screenSaver: "puzzlepiece"
        case .bundle, .unknown: "shippingbox"
        }
    }

    /// Where a bundle of this shape keeps its executable, relative to the bundle root.
    var executableDirectory: String {
        switch self {
        case .application, .xpcService, .appExtension, .plugin, .quickLookPlugin,
             .spotlightImporter, .preferencePane, .screenSaver, .bundle, .unknown:
            "Contents/MacOS"
        // A framework's binary sits beside its Versions folder, or inside the current version.
        case .framework: ""
        }
    }

    /// From the path extension first, then the declared package type, then the layout on disk.
    ///
    /// Extension first because it is what macOS itself dispatches on, and a bundle whose
    /// `CFBundlePackageType` disagrees with its extension is a thing worth reporting rather
    /// than a thing to silently resolve one way.
    static func detect(url: URL, packageType: String?) -> BundleKind {
        switch url.pathExtension.lowercased() {
        case "app": return .application
        case "framework": return .framework
        case "xpc": return .xpcService
        case "appex": return .appExtension
        case "qlgenerator": return .quickLookPlugin
        case "mdimporter": return .spotlightImporter
        case "prefpane": return .preferencePane
        case "saver": return .screenSaver
        case "plugin", "bundle", "action", "component": return .plugin
        default: break
        }
        switch packageType {
        case "APPL": return .application
        case "FMWK": return .framework
        case "XPC!": return .xpcService
        case "BNDL": return .bundle
        default: return .unknown
        }
    }

    /// The human reading of a four-character package code, for the ones macOS defines.
    static func packageTypeName(_ code: String?) -> String? {
        switch code {
        case "APPL": "Application"
        case "FMWK": "Framework"
        case "BNDL": "Bundle"
        case "XPC!": "XPC Service"
        case "None": "None"
        case let other?: other.isEmpty ? nil : "Unrecognized (\(other))"
        default: nil
        }
    }
}

// MARK: - Identity

/// Who the bundle says it is.
struct BundleIdentity: Sendable {
    let name: String
    let displayName: String?
    let bundleIdentifier: String?
    let version: String?
    let build: String?
    let packageType: String?
    /// The identifier the code signature seals, when a signature has been read.
    let signingIdentifier: String?
    let teamIdentifier: String?

    /// Whether the Info.plist identifier and the signed identifier agree.
    ///
    /// They normally do, because the signature seals the plist. A difference is not a fault
    /// on its own — signing can be told to use another identifier — but it is a fact worth
    /// stating, because everything else keyed on the bundle identifier depends on which of
    /// the two is the real one.
    enum IdentifierAgreement: String, Sendable {
        case match = "Match"
        case differs = "Differs"
        case unknown = "Unknown"
    }

    var identifierAgreement: IdentifierAgreement {
        guard let declared = bundleIdentifier, let signed = signingIdentifier else { return .unknown }
        return declared == signed ? .match : .differs
    }

    /// The name to put in front of a person: the display name if there is one, else the name.
    var preferredName: String { displayName ?? name }
}

// MARK: - Components

/// What a component is, structurally.
enum BundleComponentType: String, Sendable, CaseIterable {
    case mainExecutable = "Main Executable"
    case executable = "Executable"
    case framework = "Framework"
    case dynamicLibrary = "Dynamic Library"
    case staticLibrary = "Static Library"
    case xpcService = "XPC Service"
    case appExtension = "App Extension"
    case plugin = "Plug-in"
    case helperApplication = "Helper Application"
    case loginItem = "Login Item"
    case privacyManifest = "Privacy Manifest"
    case bundle = "Bundle"
    case unknown = "Unknown Component"

    /// The order these are presented in: the parts people ask about first come first.
    static let presentationOrder: [BundleComponentType] = [
        .mainExecutable, .executable, .helperApplication, .loginItem, .xpcService,
        .appExtension, .plugin, .framework, .dynamicLibrary, .staticLibrary, .bundle,
        .privacyManifest, .unknown,
    ]

    var plural: String {
        switch self {
        case .mainExecutable: "Main Executable"
        case .executable: "Executables"
        case .framework: "Frameworks"
        case .dynamicLibrary: "Dynamic Libraries"
        case .staticLibrary: "Static Libraries"
        case .xpcService: "XPC Services"
        case .appExtension: "Extensions"
        case .plugin: "Plug-ins"
        case .helperApplication: "Helper Apps"
        case .loginItem: "Login Items"
        case .privacyManifest: "Privacy Manifests"
        case .bundle: "Bundles"
        case .unknown: "Other Components"
        }
    }

    /// Whether this component contains executable code, as opposed to being a container.
    var isCode: Bool {
        switch self {
        case .privacyManifest, .bundle, .unknown: false
        default: true
        }
    }

    /// Whether this component is itself a bundle with its own Info.plist to read.
    var isBundle: Bool {
        switch self {
        case .framework, .xpcService, .appExtension, .plugin, .helperApplication, .loginItem, .bundle: true
        default: false
        }
    }

    var symbol: String {
        switch self {
        case .mainExecutable, .executable: "terminal"
        case .framework: "square.stack.3d.up"
        case .dynamicLibrary, .staticLibrary: "building.columns"
        case .xpcService: "point.3.connected.trianglepath.dotted"
        case .appExtension: "puzzlepiece.extension"
        case .plugin: "puzzlepiece"
        case .helperApplication: "macwindow"
        case .loginItem: "arrow.right.circle"
        case .privacyManifest: "hand.raised"
        case .bundle, .unknown: "shippingbox"
        }
    }
}

/// What a component is *for*, which is a finer question than what it is.
///
/// Two Mach-O executables in the same folder can be the thing the user launches and a tool the
/// app runs for itself. The type says both are executables; the role says which is which.
enum BundleComponentRole: String, Sendable {
    case mainExecutable = "Main Executable"
    case helperExecutable = "Helper Executable"
    case embeddedTool = "Embedded Tool"
    case privilegedHelper = "Privileged Helper"
    case xpcExecutable = "XPC Executable"
    case extensionExecutable = "Extension Executable"
    case loginItem = "Login Item"
    case embeddedFramework = "Embedded Framework"
    case embeddedLibrary = "Embedded Library"
    case plugin = "Plug-in"
    case helperApplication = "Helper Application"
    case privacyManifest = "Privacy Manifest"
    case resourceBundle = "Resource Bundle"
    case unknown = "Unclassified"

    var explanation: String {
        switch self {
        case .mainExecutable: "The binary the Info.plist names, launched when the application starts."
        case .helperExecutable: "An executable beside the main one, run by the application itself."
        case .embeddedTool: "A command-line tool shipped inside the bundle."
        case .privilegedHelper: "Declared under SMPrivilegedExecutables as a helper that may be installed with elevated rights."
        case .xpcExecutable: "The binary of an XPC service, run in its own process by the system."
        case .extensionExecutable: "The binary of an app extension, loaded by the extension point that owns it."
        case .loginItem: "Registered to be launched when the person logs in."
        case .embeddedFramework: "A framework the application ships rather than one it borrows from macOS."
        case .embeddedLibrary: "A dynamic library the application ships and loads at run time."
        case .plugin: "A loadable bundle the application or the system opens on demand."
        case .helperApplication: "A complete application shipped inside another one."
        case .privacyManifest: "Apple's PrivacyInfo.xcprivacy declaration of data use and required-reason API calls."
        case .resourceBundle: "A bundle of resources with no executable code of its own."
        case .unknown: "Recognized as a component, but its purpose could not be established from the bundle alone."
        }
    }
}

/// One identified part of the bundle.
struct BundleComponent: Sendable, Identifiable, Equatable {
    /// The bundle-relative path, which is also the `AnatomyNode` id — so a selection made here
    /// means the same thing in the file tree, the diagram and the live process list.
    let id: String
    let url: URL
    let name: String
    let type: BundleComponentType
    let role: BundleComponentRole
    let bundleIdentifier: String?
    let version: String?
    /// The executable the component's own Info.plist names, for components that are bundles.
    let executableName: String?
    /// `NSExtensionPointIdentifier`, for app extensions.
    let extensionPoint: String?
    /// The enclosing component, for nested code. `nil` means it hangs off the bundle itself.
    let parentID: String?
    let bytes: Int64
    let architectures: [String]
    /// The oldest macOS the component's Info.plist declares, when it is a bundle.
    let declaredMinimumSystem: String?
    /// The oldest macOS its binary was built for, when the binary was read.
    let builtMinimumSystem: String?
    let carriesPrivacyManifest: Bool
    /// The directory it was found in, which is part of how its role was decided.
    let location: String
    /// When the component was last written, as the filesystem records it.
    let modifiedAt: Date?
    /// The component's own signature, read separately from the application's. `nil` means it
    /// has not been read — a budget was reached, or the reader has not asked — never "unsigned".
    let signing: Signing?

    /// What a component's own code signature says about it.
    ///
    /// Read per component on purpose. An application's signature covers the outer bundle; a
    /// framework inside it has its own identity, its own team and its own verdict, and an app
    /// can verify perfectly while something it ships does not.
    struct Signing: Sendable, Equatable {
        let presence: CodeSignature.Presence
        let identifier: String?
        let teamID: String?
        let distribution: CodeSignature.Distribution
        let entitlementCount: Int
        let isSandboxed: Bool
        let hasHardenedRuntime: Bool

        init(_ signature: CodeSignature) {
            presence = signature.presence
            identifier = signature.identifier
            teamID = signature.teamID
            distribution = signature.distribution
            entitlementCount = signature.entitlements.count
            isSandboxed = signature.sandbox == .yes
            hasHardenedRuntime = signature.hardenedRuntime == .yes
        }

        var summary: String {
            switch presence {
            case .signed: teamID.map { "Signed · \($0)" } ?? "Signed"
            case .adHoc: "Ad Hoc"
            case .unsigned: "Unsigned"
            case .unknown: "Unknown"
            }
        }
    }

    static func == (lhs: BundleComponent, rhs: BundleComponent) -> Bool { lhs.id == rhs.id }

    /// The same component with one or more answers filled in.
    ///
    /// The analyser learns about a component in stages — structure first, then its own
    /// Info.plist, then its build version, then its signature — and each stage would otherwise
    /// have to restate all sixteen fields, which is how a field quietly gets dropped. A `nil`
    /// argument here means "leave it as it was", never "clear it": nothing in the pipeline ever
    /// needs to unlearn something it has already established.
    func with(type: BundleComponentType? = nil, role: BundleComponentRole? = nil,
              bundleIdentifier: String? = nil, version: String? = nil, executableName: String? = nil,
              extensionPoint: String? = nil, declaredMinimumSystem: String? = nil,
              builtMinimumSystem: String? = nil, carriesPrivacyManifest: Bool? = nil,
              signing: Signing? = nil) -> BundleComponent {
        BundleComponent(
            id: id, url: url, name: name, type: type ?? self.type, role: role ?? self.role,
            bundleIdentifier: bundleIdentifier ?? self.bundleIdentifier,
            version: version ?? self.version,
            executableName: executableName ?? self.executableName,
            extensionPoint: extensionPoint ?? self.extensionPoint,
            parentID: parentID, bytes: bytes, architectures: architectures,
            declaredMinimumSystem: declaredMinimumSystem ?? self.declaredMinimumSystem,
            builtMinimumSystem: builtMinimumSystem ?? self.builtMinimumSystem,
            carriesPrivacyManifest: carriesPrivacyManifest ?? self.carriesPrivacyManifest,
            location: location, modifiedAt: modifiedAt, signing: signing ?? self.signing)
    }

    /// The extension point in words, for the points macOS defines.
    var extensionPointName: String? {
        guard let extensionPoint else { return nil }
        let known = [
            "com.apple.share-services": "Share Extension",
            "com.apple.services": "Action Extension",
            "com.apple.fileprovider-nonui": "File Provider",
            "com.apple.fileprovider-actionsui": "File Provider Actions",
            "com.apple.FinderSync": "Finder Sync Extension",
            "com.apple.widgetkit-extension": "Widget",
            "com.apple.quicklook.preview": "Quick Look Preview",
            "com.apple.quicklook.thumbnail": "Quick Look Thumbnail",
            "com.apple.networkextension.packet-tunnel": "Network Extension",
            "com.apple.system-extension.network-extension": "Network System Extension",
            "com.apple.system-extension.endpoint-security": "Endpoint Security Extension",
            "com.apple.system-extension.driver-extension": "Driver Extension",
            "com.apple.Safari.web-extension": "Safari Web Extension",
            "com.apple.Safari.extension": "Safari Extension",
            "com.apple.spotlight.import": "Spotlight Importer",
            "com.apple.identitylookup.message-filter": "Message Filter",
            "com.apple.intents-service": "Intents Extension",
            "com.apple.dt.Xcode.extension.source-editor": "Xcode Source Editor Extension",
            "com.apple.audio.unit-plugin": "Audio Unit",
            "com.apple.photo-editing": "Photo Editing Extension",
            "com.apple.keyboard-service": "Keyboard Extension",
        ]
        return known[extensionPoint]
    }
}

// MARK: - Directories

/// A top-level folder of the bundle, and whether it is one macOS defines.
///
/// Unknown folders are reported plainly, never as faults. An application is free to put a
/// `Contents/CustomRuntime` wherever it likes, and hiding it would defeat the point of the
/// inspection; calling it an error would be worse.
struct BundleDirectory: Sendable, Identifiable {
    let path: String
    let purpose: String?
    let fileCount: Int
    let bytes: Int64
    /// `false` for a folder macOS does not define, which is information, not a finding.
    let isStandard: Bool
    var id: String { path }

    /// The folders macOS gives a meaning to, and what each one is for.
    static let standard: [String: String] = [
        "Contents": "The bundle's root. Everything else lives inside it.",
        "Contents/MacOS": "Executable code: the main binary and any tools beside it.",
        "Contents/Resources": "Images, localizations, data files and other non-code content.",
        "Contents/Frameworks": "Frameworks the application ships rather than borrows from macOS.",
        "Contents/SharedFrameworks": "Frameworks meant to be shared with other bundles.",
        "Contents/PlugIns": "Loadable bundles and app extensions.",
        "Contents/Extensions": "App extensions, in the newer location.",
        "Contents/XPCServices": "Services the system runs in their own processes on the app's behalf.",
        "Contents/Library": "Login items, launch services and other system-managed components.",
        "Contents/Library/LoginItems": "Helpers registered to launch when the person logs in.",
        "Contents/Library/LaunchServices": "Privileged helper tools registered with the system.",
        "Contents/Library/QuickLook": "Quick Look generators the bundle provides.",
        "Contents/Library/Spotlight": "Spotlight importers the bundle provides.",
        "Contents/Library/Automator": "Automator actions the bundle provides.",
        "Contents/SharedSupport": "Data and tools shared across the application's components.",
        "Contents/Helpers": "Helper executables and applications.",
        "Contents/CodeResources": "The signature's seal over the bundle's files.",
        "Contents/_CodeSignature": "The code signature's stored file seal.",
        "Versions": "A framework's versioned contents, with symlinks pointing at the current one.",
        "Resources": "A framework's non-code content.",
        "Headers": "A framework's public headers.",
        "Modules": "A framework's module maps.",
        "PrivateHeaders": "A framework's internal headers, not part of its public interface.",
    ]

    static func purpose(of path: String) -> String? { standard[path] }
}

// MARK: - Resources

/// What the non-code content of the bundle is, in categories rather than as a file list.
///
/// A large application ships tens of thousands of resource files. Listing them answers nothing.
/// Counting them by category, and measuring each category, answers "what is this app carrying
/// and where did the megabytes go" — which is the question people actually have.
struct BundleResourceSummary: Sendable {
    /// The kinds of resource worth telling apart.
    enum Category: String, Sendable, CaseIterable {
        case images = "Images"
        case icons = "Icons"
        case localization = "Localization"
        case configuration = "Configuration"
        case data = "Data"
        case scripts = "Scripts"
        case webAssets = "Web Assets"
        case fonts = "Fonts"
        case media = "Media"
        case privacyManifests = "Privacy Manifests"
        case other = "Other"

        var symbol: String {
            switch self {
            case .images: "photo"
            case .icons: "app.badge"
            case .localization: "globe"
            case .configuration: "gearshape"
            case .data: "cylinder"
            case .scripts: "curlybraces"
            case .webAssets: "globe.desk"
            case .fonts: "textformat"
            case .media: "play.rectangle"
            case .privacyManifests: "hand.raised"
            case .other: "doc"
            }
        }

        /// Which category a file belongs to, from its extension and its name.
        static func of(_ url: URL) -> Category {
            if url.lastPathComponent == PrivacyManifestParser.fileName { return .privacyManifests }
            switch url.pathExtension.lowercased() {
            case "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "svg", "pdf", "tiff", "tif":
                return .images
            case "icns", "ico": return .icons
            case "strings", "stringsdict", "xcstrings", "nib", "storyboardc", "loctable": return .localization
            case "plist", "json", "yaml", "yml", "toml", "ini", "conf", "cfg", "xcprivacy":
                return .configuration
            case "db", "sqlite", "sqlite3", "realm", "dat", "bin", "data", "asar", "pak", "car",
                 "bundle", "mom", "momd", "csv", "xml":
                return .data
            case "sh", "bash", "zsh", "py", "rb", "pl", "command", "applescript", "scpt", "scptd":
                return .scripts
            case "js", "mjs", "css", "html", "htm", "wasm", "map", "ts": return .webAssets
            case "ttf", "otf", "ttc", "woff", "woff2": return .fonts
            case "mp3", "mp4", "mov", "m4a", "wav", "aiff", "caf", "aif", "m4v", "avi", "webm":
                return .media
            default: return .other
            }
        }
    }

    struct CategorySummary: Sendable, Identifiable {
        let category: Category
        let fileCount: Int
        let bytes: Int64
        var id: String { category.rawValue }
    }

    /// One `.lproj` folder: a language the bundle carries content for.
    struct Localization: Sendable, Identifiable {
        let code: String
        let fileCount: Int
        let bytes: Int64
        var id: String { code }

        /// The language in the reader's own language, falling back to the code itself.
        var displayName: String {
            if code == "Base" { return "Base" }
            return Locale.current.localizedString(forIdentifier: code)
                ?? Locale.current.localizedString(forLanguageCode: code)
                ?? code
        }
    }

    /// A `PrivacyInfo.xcprivacy` found in the bundle, and which component ships it.
    struct PrivacyManifest: Sendable, Identifiable {
        let path: String
        /// The component it belongs to — the app itself, or a framework inside it.
        let owner: String
        var id: String { path }
    }

    let categories: [CategorySummary]
    let localizations: [Localization]
    let privacyManifests: [PrivacyManifest]
    let fileCount: Int
    let totalBytes: Int64

    static let empty = BundleResourceSummary(categories: [], localizations: [], privacyManifests: [],
                                             fileCount: 0, totalBytes: 0)

    /// Whether the bundle carries a `Base.lproj`, which is where unlocalized strings live.
    var hasBaseLocalization: Bool { localizations.contains { $0.code == "Base" } }

    var languageCount: Int { localizations.filter { $0.code != "Base" }.count }
}

// MARK: - Relationships

/// A connection between two components, with what establishes it.
///
/// Evidence is carried rather than summarised because the reader has to be able to disagree.
/// "Confirmed helper" means nothing on its own; "embedded in the bundle, identifier in the
/// application's namespace" is a claim that can be checked.
struct BundleRelationship: Sendable, Identifiable {
    enum Kind: String, Sendable {
        case containedIn = "Contained In"
        case helperOf = "Helper Of"
        case serviceOf = "Service Of"
        case extensionOf = "Extension Of"
        case loginItemOf = "Login Item Of"
        case declaredPrivilegedHelper = "Declared Privileged Helper"
    }

    /// The component id the relationship starts at.
    let source: String
    /// The component id it points to, or the bundle's own name for the application itself.
    let target: String
    let kind: Kind
    let evidence: [String]

    var id: String { "\(source)\u{1}\(kind.rawValue)\u{1}\(target)" }
}

// MARK: - Observations

/// Something worth telling the reader, which is not the same as something wrong.
///
/// An observation is a fact with its evidence attached. Whether it matters is the reader's
/// call, not the inspector's: an Intel-only helper inside a Universal app is worth knowing
/// about and is not a defect, and a bundle identifier that differs from the signed one has
/// several innocent explanations.
struct BundleObservation: Sendable, Identifiable {
    enum Kind: String, Sendable {
        case missingInfoPlist
        case unreadableInfoPlist
        case missingMainExecutable
        case identifierMismatch
        case deploymentTargetMismatch
        case packageTypeMismatch
        case architectureGap
        case unknownExecutable
        case thirdPartyPrivacyManifest
        case accessRestricted
        case launchEnvironment
        case privilegedHelperDeclared
        case partialScan
        case embeddedRuntime
        case duplicateComponent
        case executableScript
        case componentTeamDiffers
        case unsignedComponent
    }

    /// How much attention the observation asks for. Never a severity in the security sense:
    /// the highest level here means "you will want to know this", not "this is dangerous".
    enum Weight: String, Sendable {
        case notable = "Notable"
        case informational = "Informational"
    }

    let type: Kind
    let weight: Weight
    let title: String
    let detail: String
    let evidence: [String]

    var id: String { "\(type.rawValue)\u{1}\(title)" }

    var symbol: String {
        switch type {
        case .missingInfoPlist, .unreadableInfoPlist, .missingMainExecutable: "questionmark.folder"
        case .identifierMismatch, .packageTypeMismatch: "arrow.triangle.branch"
        case .deploymentTargetMismatch, .architectureGap: "cpu"
        case .unknownExecutable: "terminal"
        case .thirdPartyPrivacyManifest: "hand.raised"
        case .accessRestricted: "lock"
        case .launchEnvironment: "text.and.command.macwindow"
        case .privilegedHelperDeclared: "key"
        case .partialScan: "clock.badge.exclamationmark"
        case .embeddedRuntime: "shippingbox.and.arrow.backward"
        case .duplicateComponent: "square.on.square"
        case .executableScript: "curlybraces"
        case .componentTeamDiffers: "person.2.slash"
        case .unsignedComponent: "signature"
        }
    }
}


extension BundleAnatomy {
    /// A snapshot never exposes a filesystem path for a detached archive.
    func archivePresentation(memberPath: String) -> BundleAnatomy {
        var address = URLComponents()
        address.scheme = "app-anatomy-archive"
        address.path = "/" + memberPath
        let root = address.url ?? URL(string: "app-anatomy-archive:unavailable")!
        func project(_ component: BundleComponent) -> BundleComponent {
            BundleComponent(id: component.id, url: root.appendingPathComponent(component.id),
                name: component.name, type: component.type, role: component.role,
                bundleIdentifier: component.bundleIdentifier, version: component.version,
                executableName: component.executableName, extensionPoint: component.extensionPoint,
                parentID: component.parentID, bytes: component.bytes, architectures: component.architectures,
                declaredMinimumSystem: component.declaredMinimumSystem, builtMinimumSystem: component.builtMinimumSystem,
                carriesPrivacyManifest: component.carriesPrivacyManifest, location: component.location,
                modifiedAt: component.modifiedAt, signing: component.signing)
        }
        let base = url.path
        return BundleAnatomy(url: root, kind: kind, identity: identity, metadata: metadata,
            metadataIssue: metadataIssue.map { $0.replacingOccurrences(of: base, with: memberPath) },
            mainExecutable: mainExecutable.map(project), components: components.map(project),
            directories: directories, resources: resources, observations: observations, relationships: relationships,
            runtimes: runtimes, duplicates: duplicates, scripts: scripts, iconPath: iconPath,
            totalBytes: totalBytes, fileCount: fileCount,
            issues: issues.map { $0.replacingOccurrences(of: base, with: memberPath) }, inspectedAt: inspectedAt, deployment: deployment, launchd: launchd, componentInventoryPartial: componentInventoryPartial)
    }
}
