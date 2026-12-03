import Foundation

/// Raw, nonlocalized declarations from Info.plist; these do not establish granted permissions.
struct BundleMetadata: Sendable {
    struct URLType: Sendable {
        let name: String?
        let role: String?
        let schemes: [String]
    }

    struct DocumentType: Sendable {
        let name: String?
        let role: String?
        let contentTypes: [String]
        let extensions: [String]
    }

    struct PrivacyDeclaration: Sendable {
        let key: String
        let explanation: String
    }

    /// One entry of LSEnvironment. A name and a value, reported verbatim and never expanded.
    struct EnvironmentVariable: Sendable, Identifiable {
        let name: String
        let value: String
        var id: String { name }
    }

    /// A Uniform Type Identifier the bundle declares, exported or imported.
    ///
    /// Exported means the application owns the type; imported means it recognises somebody
    /// else's. The distinction matters to a reader asking who defines a file format on this
    /// machine, so the two lists are kept apart rather than merged into "types".
    struct DeclaredType: Sendable {
        let identifier: String
        let describedAs: String?
        let conformsTo: [String]
        let extensions: [String]
        let mimeTypes: [String]
    }

    /// What the bundle says about appearing on screen, read from LSUIElement and LSBackgroundOnly.
    ///
    /// This is a declaration, not observed behaviour. An agent may still open a window, and a
    /// normal application may stay hidden; the Info.plist only states what it asks the launcher
    /// for. Runtime activation policy belongs to the live inspector, not here.
    enum LaunchBehavior: String, Sendable {
        case normal = "Normal GUI App"
        case agent = "Accessory / Agent"
        case backgroundOnly = "Background Only"

        var explanation: String {
            switch self {
            case .normal: "Declares a normal application with a Dock icon and a menu bar."
            case .agent: "LSUIElement is set: runs without a normal Dock icon."
            case .backgroundOnly: "LSBackgroundOnly is set: declares no user interface."
            }
        }
    }

    let packageType: String?
    let identifier: String?
    let name: String?
    let displayName: String?
    let version: String?
    let build: String?
    let minimumSystemVersion: String?
    let executable: String?
    let category: String?
    let copyright: String?
    /// CFBundleDevelopmentRegion: the language the unlocalized resources are written in.
    let developmentRegion: String?
    /// CFBundleSignature, a four-character creator code. Legacy, and shown as such.
    let creatorCode: String?
    /// CFBundleIconFile or CFBundleIconName, whichever the bundle declares.
    let iconName: String?
    /// NSExtensionPointIdentifier, present only in an app extension's own Info.plist.
    let extensionPointIdentifier: String?
    let launchBehavior: LaunchBehavior
    /// LSEnvironment: variables the launcher is asked to set for this process.
    let launchEnvironment: [EnvironmentVariable]
    /// The labels under SMPrivilegedExecutables. A declaration, never proof of installation.
    let privilegedExecutables: [String]
    let urlTypes: [URLType]
    let documentTypes: [DocumentType]
    let exportedTypes: [DeclaredType]
    let importedTypes: [DeclaredType]
    let privacyDeclarations: [PrivacyDeclaration]
    /// Declared Bonjour service types. Privacy metadata rather than plain networking: an app
    /// that browses for services on the local network has to name the types it looks for.
    let bonjourServices: [String]

    /// The Info.plist a bundle of this shape would be read from, or nil when it has none.
    ///
    /// Separate from `read` because the privacy inspector reports *where* each declaration was
    /// found, and a path a reader can check is half of what makes the claim evidence.
    static func location(at applicationURL: URL) -> URL? {
        let root = applicationURL.standardizedFileURL.resolvingSymlinksInPath()
        // The last two are the physical layout of a versioned framework. A framework normally
        // links `Resources` to the current version, but the link is not guaranteed to be there,
        // and a bundle's own metadata should not go unread because a symlink is missing.
        let candidates = ["Contents/Info.plist", "Resources/Info.plist", "Info.plist",
                          "Versions/Current/Resources/Info.plist", "Versions/A/Resources/Info.plist"]
        for relative in candidates {
            let file = root.appendingPathComponent(relative).resolvingSymlinksInPath()
            guard file.path.hasPrefix(root.path + "/") else { continue }
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])) != nil else { continue }
            return file
        }
        return nil
    }

    static func read(at applicationURL: URL) throws -> BundleMetadata {
        guard let file = location(at: applicationURL) else { throw CocoaError(.fileNoSuchFile) }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= 8 * 1024 * 1024 else {
            throw CocoaError(.fileReadTooLarge)
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 8 * 1024 * 1024 + 1) ?? Data()
        guard data.count <= 8 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> BundleMetadata {
        let value = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let info = value as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        func string(_ key: String) -> String? { info[key] as? String }
        func strings(_ value: Any?) -> [String] { (value as? [Any] ?? []).compactMap { $0 as? String } }
        func dictionaries(_ key: String) -> [[String: Any]] {
            (info[key] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        }
        // Launch Services accepts a boolean, a number or the strings "1" and "YES" for these,
        // and real applications ship all four. Reading only `as? Bool` would quietly report a
        // menu-bar agent as a normal application.
        func flag(_ key: String) -> Bool {
            switch info[key] {
            case let value as Bool: return value
            case let value as NSNumber: return value.boolValue
            case let value as String: return ["1", "YES", "yes", "true", "True"].contains(value)
            default: return false
            }
        }
        func environment(_ value: Any?) -> [EnvironmentVariable] {
            let declared = value as? [String: Any] ?? [:]
            return declared.keys.sorted().compactMap { key in
                (declared[key] as? String).map { EnvironmentVariable(name: key, value: $0) }
            }
        }
        // A type declaration without an identifier names nothing and is dropped; the tag
        // specification is where the extensions and MIME types live.
        func declaredType(_ entry: [String: Any]) -> DeclaredType? {
            guard let identifier = entry["UTTypeIdentifier"] as? String, !identifier.isEmpty else { return nil }
            let tags = entry["UTTypeTagSpecification"] as? [String: Any] ?? [:]
            // A tag holds either one string or a list of them, and both spellings are common.
            func tag(_ key: String) -> [String] {
                if let one = tags[key] as? String { return [one] }
                return strings(tags[key])
            }
            return DeclaredType(
                identifier: identifier, describedAs: entry["UTTypeDescription"] as? String,
                conformsTo: (entry["UTTypeConformsTo"] as? String).map { [$0] } ?? strings(entry["UTTypeConformsTo"]),
                extensions: tag("public.filename-extension").map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 },
                mimeTypes: tag("public.mime-type"))
        }
        return BundleMetadata(
            packageType: string("CFBundlePackageType"),
            identifier: string("CFBundleIdentifier"), name: string("CFBundleName"),
            displayName: string("CFBundleDisplayName"), version: string("CFBundleShortVersionString"),
            build: string("CFBundleVersion"), minimumSystemVersion: string("LSMinimumSystemVersion"),
            executable: string("CFBundleExecutable"), category: string("LSApplicationCategoryType"),
            copyright: string("NSHumanReadableCopyright"),
            developmentRegion: string("CFBundleDevelopmentRegion"),
            creatorCode: string("CFBundleSignature"),
            // An icon is declared one of two ways depending on the bundle's age, and either
            // spelling may carry the ".icns" the file has on disk or leave it off.
            iconName: string("CFBundleIconName") ?? string("CFBundleIconFile"),
            extensionPointIdentifier: (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String,
            launchBehavior: flag("LSBackgroundOnly") ? .backgroundOnly : (flag("LSUIElement") ? .agent : .normal),
            launchEnvironment: environment(info["LSEnvironment"]),
            // Only the labels. What is actually installed under /Library/PrivilegedHelperTools
            // is a question about the system, and answering it from a bundle would be a guess.
            privilegedExecutables: (info["SMPrivilegedExecutables"] as? [String: Any] ?? [:]).keys.sorted(),
            urlTypes: dictionaries("CFBundleURLTypes").map {
                URLType(name: $0["CFBundleURLName"] as? String, role: $0["CFBundleTypeRole"] as? String,
                        schemes: strings($0["CFBundleURLSchemes"]))
            },
            documentTypes: dictionaries("CFBundleDocumentTypes").map {
                DocumentType(name: $0["CFBundleTypeName"] as? String, role: $0["CFBundleTypeRole"] as? String,
                             contentTypes: strings($0["LSItemContentTypes"]),
                             extensions: strings($0["CFBundleTypeExtensions"]))
            },
            exportedTypes: dictionaries("UTExportedTypeDeclarations").compactMap(declaredType),
            importedTypes: dictionaries("UTImportedTypeDeclarations").compactMap(declaredType),
            privacyDeclarations: info.keys.sorted().compactMap { key in
                guard key.hasPrefix("NS"), key.hasSuffix("UsageDescription"),
                      let explanation = info[key] as? String else { return nil }
                return PrivacyDeclaration(key: key, explanation: explanation)
            },
            bonjourServices: strings(info["NSBonjourServices"])
        )
    }
}
