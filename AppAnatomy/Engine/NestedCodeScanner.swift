import Foundation

/// Finds the code a bundle carries inside itself, so each piece can be checked on its own.
///
/// A `.app` signature covers the outer bundle; the frameworks, helpers and services inside it
/// are separately signed code with their own identity, their own team and their own verdict.
/// An application can verify perfectly while something it ships does not, and that difference
/// is invisible unless the pieces are enumerated.
///
/// The scan is targeted rather than exhaustive. macOS puts nested code in a small set of named
/// places, and walking a whole bundle to find it would cost seconds on a large application for
/// answers that are almost always in those places. A framework is one component even when it
/// holds an updater and two services of its own, for the same reason the Mach-O analysis counts
/// it once: it is one shipped, one signed thing.
enum NestedCodeScanner {
    struct Component: Sendable, Equatable {
        let url: URL
        /// Bundle-relative, matching the node identifiers the rest of the inspector uses.
        let path: String
        let type: NestedCodeSignature.ComponentType
        /// Whether the component actually contains an executable.
        ///
        /// Read rather than assumed from the extension, because the extension does not know.
        /// `Knox_Knox.bundle` inside 1Password is a directory of images with a `.bundle` suffix,
        /// and a `.framework` may ship only resources too. `unknown` is its own answer: where the
        /// bundle could not be read, the component stays in scope rather than being quietly
        /// dropped on a guess.
        ///
        /// What each inspector does with this is the inspector's business. This says what was
        /// found; it does not say whether anybody's question applies.
        let bearsCode: EvidenceState
    }

    /// Where nested code lives, and what it is when it is found there.
    private static let locations: [(path: String, type: NestedCodeSignature.ComponentType)] = [
        ("Contents/Frameworks", .framework),
        ("Contents/XPCServices", .xpcService),
        ("Contents/PlugIns", .plugin),
        ("Contents/Extensions", .appExtension),
        ("Contents/Library/LoginItems", .loginItem),
        ("Contents/Library/LaunchServices", .tool),
        ("Contents/Library/QuickLook", .plugin),
        ("Contents/Library/Spotlight", .plugin),
        ("Contents/Library/Automator", .plugin),
        ("Contents/Helpers", .helperApplication),
        ("Contents/MacOS", .tool),
        ("Contents/Resources", .other)
    ]

    /// The bundle's own components, main executable first.
    ///
    /// - Parameters:
    ///   - bundle: the application, framework or plug-in being inspected.
    ///   - mainExecutable: the executable the signature itself names, which is reported as the
    ///     main executable rather than as one more file in `Contents/MacOS`.
    ///   - limit: a ceiling, so a bundle that ships hundreds of plug-ins cannot turn one
    ///     inspection into a directory walk without end.
    static func scan(bundle: URL, mainExecutable: URL?, limit: Int = 200) -> (components: [Component], truncated: Bool) {
        var result: [Component] = []
        var seen: Set<String> = []
        let root = bundle.standardizedFileURL
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"

        func relative(_ url: URL) -> String? {
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { return nil }
            return String(path.dropFirst(prefix.count))
        }

        func add(_ url: URL, _ type: NestedCodeSignature.ComponentType, bearsCode: EvidenceState) {
            guard result.count < limit, let path = relative(url), seen.insert(path).inserted else { return }
            result.append(Component(url: url, path: path, type: type, bearsCode: bearsCode))
        }

        // A file that is here at all is the executable; it was found by being executable.
        if let mainExecutable { add(mainExecutable, .mainExecutable, bearsCode: .yes) }

        var truncated = false
        for location in locations {
            guard result.count < limit else { truncated = true; break }
            let directory = root.appendingPathComponent(location.path)
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isExecutableKey,
                                                            .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]) else { continue }
            for entry in entries.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                guard result.count < limit else { truncated = true; break }
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey,
                                                                 .isExecutableKey, .isSymbolicLinkKey])
                // A symlink inside a versioned framework points at code already counted.
                guard values?.isSymbolicLink != true else { continue }
                if let type = type(of: entry, isDirectory: values?.isDirectory == true, in: location.type) {
                    // Only executables are code; Resources in particular is full of everything else.
                    if values?.isDirectory != true, values?.isExecutable != true, type != .library { continue }
                    add(entry, type,
                        bearsCode: values?.isDirectory == true ? carriesExecutable(in: entry) : .yes)
                }
            }
        }
        return (result, truncated)
    }

    /// Whether a bundle directory contains an executable, from the bundle itself.
    ///
    /// Two readings, in order of authority: what the bundle declares, and what is there. A bundle
    /// that names an executable which exists is code. One that names none and has nothing in
    /// `Contents/MacOS` is resources in a directory with a suffix. Where the property list cannot
    /// be read at all the answer is `unknown`, and the caller is expected to keep the component
    /// rather than assume the more convenient of the two.
    private static func carriesExecutable(in bundle: URL) -> EvidenceState {
        let manager = FileManager.default
        let metadata = try? BundleMetadata.read(at: bundle)
        if let executable = metadata?.executable, !executable.isEmpty {
            let declared = bundle.appending(path: "Contents/MacOS/\(executable)")
            if manager.fileExists(atPath: declared.path) { return .yes }
            // Some plug-in formats keep the executable beside the property list rather than in
            // Contents/MacOS. Declared and present anywhere is still present.
            if manager.fileExists(atPath: bundle.appending(path: executable).path) { return .yes }
        }
        let macOS = bundle.appending(path: "Contents/MacOS")
        var isDirectory: ObjCBool = false
        if manager.fileExists(atPath: macOS.path, isDirectory: &isDirectory), isDirectory.boolValue {
            let entries = (try? manager.contentsOfDirectory(atPath: macOS.path)) ?? []
            if !entries.isEmpty { return .yes }
        }
        // A bundle with no property list at all is not a bundle this can speak for.
        guard metadata != nil else { return .unknown }
        return .no
    }

    /// What an entry is, from its extension and the folder it was found in.
    ///
    /// `Contents/Resources` is deliberately restrictive: applications keep images, plists and
    /// localizations there, and only a nested bundle in that folder is code worth checking.
    private static func type(of url: URL, isDirectory: Bool, in location: NestedCodeSignature.ComponentType) -> NestedCodeSignature.ComponentType? {
        switch url.pathExtension.lowercased() {
        case "framework" where isDirectory: return .framework
        case "app" where isDirectory: return location == .loginItem ? .loginItem : .helperApplication
        case "xpc" where isDirectory: return .xpcService
        case "appex" where isDirectory: return .appExtension
        case "plugin" where isDirectory, "qlgenerator" where isDirectory, "mdimporter" where isDirectory,
             "action" where isDirectory, "prefpane" where isDirectory, "saver" where isDirectory:
            return .plugin
        case "bundle" where isDirectory: return .plugin
        case "dylib", "so": return .library
        default:
            if isDirectory { return nil }
            // Anything else is only code where code belongs: an extra tool beside the main
            // executable, or a helper somebody put in Helpers.
            return location == .tool || location == .helperApplication ? location : nil
        }
    }
}
