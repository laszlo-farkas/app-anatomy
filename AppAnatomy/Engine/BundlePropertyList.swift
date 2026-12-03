import Foundation

/// An Info.plist as it is actually written, not as the inspector chose to summarise it.
///
/// Every interpreted field elsewhere in the bundle inspection is a decision about what matters,
/// and every such decision hides something. A reader checking an unusual application needs the
/// file itself: the keys nobody thought to interpret, the private `com.apple.*` entries, the
/// vendor key that explains what the rest of the app is doing. So the raw tree is a first-class
/// view rather than a debugging aid, and nothing is filtered out of it.
///
/// The tree is `Sendable` because `[String: Any]` is not: the plist is converted once, off the
/// main actor, into values that can cross an isolation boundary safely.
struct BundlePropertyList: Sendable {
    /// One key or one array element, with its children when it has any.
    struct Node: Identifiable, Sendable {
        enum Value: Sendable {
            case string(String)
            case number(String)
            case boolean(Bool)
            case date(Date)
            /// Byte count only. Embedded data can be megabytes, and rendering it helps nobody.
            case data(Int)
            case array(Int)
            case dictionary(Int)

            /// The type name a reader of plists would recognise.
            var typeName: String {
                switch self {
                case .string: "String"
                case .number: "Number"
                case .boolean: "Boolean"
                case .date: "Date"
                case .data: "Data"
                case .array: "Array"
                case .dictionary: "Dictionary"
                }
            }

            var display: String {
                switch self {
                case let .string(text): text
                case let .number(text): text
                case let .boolean(flag): flag ? "YES" : "NO"
                case let .date(date): date.formatted()
                case let .data(bytes): "\(FileSize.string(Int64(bytes))) of data"
                case let .array(count): "\(count) item\(count == 1 ? "" : "s")"
                case let .dictionary(count): "\(count) key\(count == 1 ? "" : "s")"
                }
            }

            var isContainer: Bool {
                switch self {
                case .array, .dictionary: true
                default: false
                }
            }
        }

        /// The path through the tree — `CFBundleURLTypes/0/CFBundleURLSchemes` — which is both a
        /// stable identity for selection and the thing a reader wants when copying a reference.
        let id: String
        /// The key, or the index for an array element.
        let key: String
        let value: Value
        let children: [Node]?
        /// What this key means, when the catalog knows it. `nil` is not an error.
        let definition: BundlePropertyDefinition?

        /// Whether this node or anything under it matches a search term.
        func matches(_ term: String) -> Bool {
            guard !term.isEmpty else { return true }
            if key.localizedCaseInsensitiveContains(term) { return true }
            if value.display.localizedCaseInsensitiveContains(term) { return true }
            if definition?.displayName.localizedCaseInsensitiveContains(term) == true { return true }
            return (children ?? []).contains { $0.matches(term) }
        }
    }

    let nodes: [Node]
    /// The file the tree was read from, so the reader can check the claim.
    let url: URL?

    var isEmpty: Bool { nodes.isEmpty }

    /// How many keys the file holds in total, containers included.
    var keyCount: Int {
        func count(_ node: Node) -> Int { 1 + (node.children ?? []).reduce(0) { $0 + count($1) } }
        return nodes.reduce(0) { $0 + count($1) }
    }

    /// Keys the inspector has no definition for, which are exactly the ones worth a second look.
    var undefinedKeys: [String] { nodes.filter { $0.definition == nil }.map(\.key) }

    static func read(at bundleURL: URL) throws -> BundlePropertyList {
        guard let file = BundleMetadata.location(at: bundleURL) else { throw CocoaError(.fileNoSuchFile) }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= 8 * 1024 * 1024 else {
            throw CocoaError(.fileReadTooLarge)
        }
        let data = try Data(contentsOf: file, options: [.mappedIfSafe])
        return BundlePropertyList(nodes: try parse(data), url: file)
    }

    static func parse(_ data: Data) throws -> [Node] {
        let value = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let root = value as? [String: Any] else { throw CocoaError(.propertyListReadCorrupt) }
        return nodes(from: root, path: "", depth: 0)
    }

    /// A malformed or hostile plist must not be able to recurse without end, so depth is capped.
    /// Real Info.plists nest three or four levels; anything past sixteen is not a document a
    /// person wrote.
    private static let maximumDepth = 16

    private static func nodes(from dictionary: [String: Any], path: String, depth: Int) -> [Node] {
        dictionary.keys.sorted().map { key in
            node(key: key, raw: dictionary[key] as Any, path: path.isEmpty ? key : "\(path)/\(key)",
                 depth: depth, isTopLevel: depth == 0)
        }
    }

    private static func node(key: String, raw: Any, path: String, depth: Int, isTopLevel: Bool) -> Node {
        let definition = isTopLevel ? BundlePropertyCatalog.definition(for: key) : nil
        guard depth < maximumDepth else {
            return Node(id: path, key: key, value: .string("Nesting limit reached"),
                        children: nil, definition: definition)
        }
        switch raw {
        case let value as [String: Any]:
            return Node(id: path, key: key, value: .dictionary(value.count),
                        children: nodes(from: value, path: path, depth: depth + 1), definition: definition)
        case let value as [Any]:
            let children = value.enumerated().map { index, element in
                node(key: "\(index)", raw: element, path: "\(path)/\(index)", depth: depth + 1, isTopLevel: false)
            }
            return Node(id: path, key: key, value: .array(value.count), children: children, definition: definition)
        case let value as Data:
            return Node(id: path, key: key, value: .data(value.count), children: nil, definition: definition)
        case let value as Date:
            return Node(id: path, key: key, value: .date(value), children: nil, definition: definition)
        case let value as String:
            return Node(id: path, key: key, value: .string(value), children: nil, definition: definition)
        case let value as NSNumber:
            // CFBoolean bridges to NSNumber, so the two have to be told apart by their type
            // identifier rather than by a cast, or every boolean would be printed as 0 or 1.
            if CFGetTypeID(value) == CFBooleanGetTypeID() {
                return Node(id: path, key: key, value: .boolean(value.boolValue), children: nil, definition: definition)
            }
            return Node(id: path, key: key, value: .number(value.stringValue), children: nil, definition: definition)
        default:
            return Node(id: path, key: key, value: .string(String(describing: raw)), children: nil, definition: definition)
        }
    }

    /// The tree as indented text, for copying out or writing to a file.
    func text() -> String {
        var lines: [String] = []
        func write(_ node: Node, indent: String) {
            lines.append("\(indent)\(node.key): \(node.value.display)  (\(node.value.typeName))")
            for child in node.children ?? [] { write(child, indent: indent + "  ") }
        }
        for node in nodes { write(node, indent: "") }
        return lines.joined(separator: "\n")
    }
}

/// What one Info.plist key means.
///
/// The point of holding these as data rather than as a `switch` in a view is that supporting a
/// new key should be one line in a table, not a change to how the bundle inspection is drawn.
/// The descriptions say what the key declares, never what the reader should conclude from it.
struct BundlePropertyDefinition: Sendable, Identifiable {
    enum Category: String, Sendable, CaseIterable {
        case identity = "Identity"
        case versions = "Versions"
        case launch = "Launch"
        case integration = "Integration"
        case interface = "Interface"
        case privacy = "Privacy"
        case services = "Services"
        case legacy = "Legacy"
    }

    let key: String
    let displayName: String
    let category: Category
    let describedAs: String
    /// The plist type the key is defined to hold, so a wrong type in a real bundle is visible.
    let valueType: BundlePropertyList.Node.Value.TypeName
    /// Where the key applies. Empty means every kind of bundle.
    var availability: String?

    var id: String { key }
}

extension BundlePropertyList.Node.Value {
    /// The declared type of a key, separate from the type a particular file happens to use.
    enum TypeName: String, Sendable {
        case string = "String", number = "Number", boolean = "Boolean", date = "Date"
        case data = "Data", array = "Array", dictionary = "Dictionary"
    }

    /// Whether the value found matches the type the key is defined to hold.
    func agrees(with declared: TypeName) -> Bool { typeName == declared.rawValue }
}

/// The keys the inspector can explain.
///
/// Deliberately not exhaustive — Apple documents hundreds — and deliberately not a gate: a key
/// missing from this table is still shown in full, just without a description. The catalog adds
/// meaning where it can and never subtracts anything.
enum BundlePropertyCatalog {
    typealias Definition = BundlePropertyDefinition

    static let definitions: [Definition] = [
        .init(key: "CFBundleIdentifier", displayName: "Bundle Identifier", category: .identity,
              describedAs: "The reverse-DNS name macOS uses to tell this bundle from every other one.",
              valueType: .string),
        .init(key: "CFBundleName", displayName: "Bundle Name", category: .identity,
              describedAs: "The short name, limited to sixteen characters, used where space is tight.",
              valueType: .string),
        .init(key: "CFBundleDisplayName", displayName: "Display Name", category: .identity,
              describedAs: "The name shown to people, which may differ from the name on disk.",
              valueType: .string),
        .init(key: "CFBundleExecutable", displayName: "Executable", category: .identity,
              describedAs: "The file in the executable folder that is launched when the bundle runs.",
              valueType: .string),
        .init(key: "CFBundlePackageType", displayName: "Package Type", category: .identity,
              describedAs: "A four-character code for what kind of bundle this is: APPL, FMWK, BNDL, XPC!.",
              valueType: .string),
        .init(key: "CFBundleSignature", displayName: "Creator Code", category: .legacy,
              describedAs: "A four-character creator code from classic Mac OS. Carried by habit; macOS ignores it.",
              valueType: .string),
        .init(key: "CFBundleShortVersionString", displayName: "Marketing Version", category: .versions,
              describedAs: "The version shown to people, such as 4.2.1.", valueType: .string),
        .init(key: "CFBundleVersion", displayName: "Build Number", category: .versions,
              describedAs: "The build, which must increase between releases. Not the marketing version.",
              valueType: .string),
        .init(key: "LSMinimumSystemVersion", displayName: "Minimum macOS", category: .versions,
              describedAs: "The oldest macOS the bundle declares it will launch on.", valueType: .string),
        .init(key: "CFBundleDevelopmentRegion", displayName: "Development Region", category: .identity,
              describedAs: "The language the unlocalized resources are written in.", valueType: .string),
        .init(key: "LSApplicationCategoryType", displayName: "Category", category: .identity,
              describedAs: "The App Store category. Required for the store, optional elsewhere.",
              valueType: .string),
        .init(key: "NSHumanReadableCopyright", displayName: "Copyright", category: .identity,
              describedAs: "The copyright line shown in the About window.", valueType: .string),
        .init(key: "LSUIElement", displayName: "Agent Application", category: .launch,
              describedAs: "Declares an application that runs without a Dock icon, such as a menu-bar item.",
              valueType: .boolean),
        .init(key: "LSBackgroundOnly", displayName: "Background Only", category: .launch,
              describedAs: "Declares a process with no user interface at all.", valueType: .boolean),
        .init(key: "LSEnvironment", displayName: "Launch Environment", category: .launch,
              describedAs: "Environment variables Launch Services is asked to set for the process.",
              valueType: .dictionary),
        .init(key: "LSMultipleInstancesProhibited", displayName: "Single Instance", category: .launch,
              describedAs: "Declares that only one copy of the application may run at a time.",
              valueType: .boolean),
        .init(key: "LSRequiresNativeExecution", displayName: "Native Execution", category: .launch,
              describedAs: "Declares that the application must not be run under Rosetta translation.",
              valueType: .boolean),
        .init(key: "CFBundleURLTypes", displayName: "URL Types", category: .integration,
              describedAs: "The URL schemes the bundle offers to handle, such as example://.",
              valueType: .array),
        .init(key: "CFBundleDocumentTypes", displayName: "Document Types", category: .integration,
              describedAs: "The document kinds the bundle offers to open, and in what role.",
              valueType: .array),
        .init(key: "UTExportedTypeDeclarations", displayName: "Exported Type Identifiers", category: .integration,
              describedAs: "File types this bundle defines and owns.", valueType: .array),
        .init(key: "UTImportedTypeDeclarations", displayName: "Imported Type Identifiers", category: .integration,
              describedAs: "File types defined elsewhere that this bundle recognises.", valueType: .array),
        .init(key: "CFBundleIconFile", displayName: "Icon File", category: .interface,
              describedAs: "The .icns file in Resources used as the bundle's icon.", valueType: .string),
        .init(key: "CFBundleIconName", displayName: "Icon Name", category: .interface,
              describedAs: "The asset-catalog icon set used as the bundle's icon.", valueType: .string),
        .init(key: "NSMainNibFile", displayName: "Main Interface", category: .interface,
              describedAs: "The nib loaded at launch.", valueType: .string),
        .init(key: "NSPrincipalClass", displayName: "Principal Class", category: .interface,
              describedAs: "The class the bundle's code is entered through.", valueType: .string),
        .init(key: "NSSupportsAutomaticGraphicsSwitching", displayName: "Graphics Switching", category: .interface,
              describedAs: "Declares that the app can run on the integrated GPU.", valueType: .boolean),
        .init(key: "NSExtension", displayName: "Extension", category: .services,
              describedAs: "How an app extension plugs into the system, including its extension point.",
              valueType: .dictionary, availability: "App extensions"),
        .init(key: "XPCService", displayName: "XPC Service", category: .services,
              describedAs: "How the service is run: its type, and whether it joins the application's session.",
              valueType: .dictionary, availability: "XPC services"),
        .init(key: "SMPrivilegedExecutables", displayName: "Privileged Helpers", category: .services,
              describedAs: "Helper tools the app may install with elevated rights, and the signing requirement each must meet. A declaration, not proof of installation.",
              valueType: .dictionary),
        .init(key: "SMAuthorizedClients", displayName: "Authorized Clients", category: .services,
              describedAs: "The signing requirement a caller must satisfy to talk to this helper.",
              valueType: .array),
        .init(key: "NSBonjourServices", displayName: "Bonjour Services", category: .privacy,
              describedAs: "The local-network service types the app browses for.", valueType: .array),
        .init(key: "NSAppTransportSecurity", displayName: "App Transport Security", category: .privacy,
              describedAs: "Exceptions to the requirement that network connections use HTTPS.",
              valueType: .dictionary),
        .init(key: "ITSAppUsesNonExemptEncryption", displayName: "Non-exempt Encryption", category: .privacy,
              describedAs: "An export-compliance declaration about the encryption the app uses.",
              valueType: .boolean),
        .init(key: "DTSDKName", displayName: "Built Against SDK", category: .versions,
              describedAs: "The SDK the bundle was compiled against, written by the build tools.",
              valueType: .string),
        .init(key: "DTXcode", displayName: "Xcode Version", category: .versions,
              describedAs: "The Xcode that produced the bundle, written by the build tools.",
              valueType: .string),
        .init(key: "BuildMachineOSBuild", displayName: "Build Machine OS", category: .versions,
              describedAs: "The macOS build of the machine that compiled the bundle.", valueType: .string),
    ]

    private static let byKey = Dictionary(definitions.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

    static func definition(for key: String) -> Definition? {
        if let known = byKey[key] { return known }
        // Usage descriptions are one key per data class and there are dozens; describing them
        // one at a time in the table would be a maintenance burden for no added meaning.
        if key.hasPrefix("NS"), key.hasSuffix("UsageDescription") {
            let known = PrivacyCatalog.definition(for: key)
            return Definition(key: key, displayName: known?.displayName ?? "Usage Description", category: .privacy,
                              describedAs: known?.explanation ?? "The reason shown when the app asks for this data. It states intent; it does not establish that access was requested or granted.",
                              valueType: .string)
        }
        return nil
    }
}
