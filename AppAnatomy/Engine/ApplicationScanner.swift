import Foundation

struct DiscoveryResult: Sendable {
    let applications: [InstalledApplication]
    let issues: [String]
}

actor ApplicationScanner {
    static var defaultRoots: [URL] {
        [URL(fileURLWithPath: "/Applications", isDirectory: true),
         URL(fileURLWithPath: "/System/Applications", isDirectory: true),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)]
    }

    func scan(roots: [URL] = ApplicationScanner.defaultRoots) throws -> DiscoveryResult {
        let manager = FileManager.default
        var seen = Set<URL>()
        var apps: [InstalledApplication] = []
        var issues: [String] = []
        for root in roots where manager.fileExists(atPath: root.path) {
            try Task.checkCancellation()
            guard let enumerator = manager.enumerator(
                at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsPackageDescendants],
                errorHandler: { url, error in
                    issues.append("\(url.path): \(error.localizedDescription)")
                    return true
                }
            ) else { issues.append("Cannot read \(root.path)"); continue }
            for case let url as URL in enumerator {
                try Task.checkCancellation()
                // Safari can be a hidden-flagged application symlink. Skip dot folders, not all hidden flags.
                if url.lastPathComponent.hasPrefix(".") { enumerator.skipDescendants(); continue }
                guard url.pathExtension.lowercased() == "app" else { continue }
                enumerator.skipDescendants()
                do {
                    let app = try application(at: url)
                    if seen.insert(app.id).inserted { apps.append(app) }
                } catch { issues.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
        }
        return DiscoveryResult(applications: apps.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }, issues: issues)
    }

    /// Import and discovery use exactly the same validation and identity rules.
    func application(at input: URL) throws -> InstalledApplication {
        try Task.checkCancellation()
        guard input.isFileURL else { throw ImportError.notApplication }
        let url = URL(fileURLWithPath: input.standardizedFileURL.resolvingSymlinksInPath().path, isDirectory: true)
        let values = try url.resourceValues(forKeys: [.isDirectoryKey])
        guard Self.inspectableExtensions.contains(url.pathExtension.lowercased()),
              values.isDirectory == true else {
            throw ImportError.notApplication
        }
        // Keep damaged app bundles inspectable; their report explains metadata errors.
        let metadata = try? BundleMetadata.read(at: url)
        let displayName = [metadata?.displayName, metadata?.name].compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return InstalledApplication(
            id: url, url: url,
            // An app is known by its name; every other bundle is known by its file name, because
            // "Sparkle" and "Sparkle.framework" are not interchangeable to somebody inspecting one.
            name: displayName ?? (url.pathExtension.lowercased() == "app"
                                  ? url.deletingPathExtension().lastPathComponent
                                  : url.lastPathComponent),
            bundleIdentifier: metadata?.identifier, version: metadata?.version, build: metadata?.build,
            minimumSystemVersion: metadata?.minimumSystemVersion, executableName: metadata?.executable,
            packageType: metadata?.packageType, category: metadata?.category,
            isSystemApp: url.path.hasPrefix("/System/"), sizeInBytes: nil,
            canonicalPath: url.canonicalPath
        )
    }

    /// The bundle kinds that can be opened directly.
    ///
    /// Discovery stays `.app`-only — a library of installed applications is not a library of
    /// frameworks — but inspection is a different feature with a different question. A reader
    /// handed a suspicious `.appex`, or looking at a framework before shipping it, should be
    /// able to point the inspector straight at it instead of hunting for an app that ships it.
    static let inspectableExtensions: Set<String> = [
        "app", "framework", "xpc", "appex", "bundle", "plugin",
        "qlgenerator", "mdimporter", "prefpane", "saver", "component", "action",
    ]

    enum ImportError: LocalizedError {
        case notApplication
        var errorDescription: String? {
            "Choose a local bundle: an app, framework, XPC service, extension, plug-in or bundle."
        }
    }
}
