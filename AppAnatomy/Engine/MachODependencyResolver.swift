import Foundation

/// Follows an install name to the file it reaches, the way dyld's search rules would.
///
/// An install name is rarely a path. `@rpath/Sparkle.framework/Versions/B/Sparkle` only becomes a
/// file once the runtime search paths are substituted into it, and `/usr/lib/libobjc.A.dylib`
/// names a library that has no file on disk at all, because macOS serves it from the dyld shared
/// cache. Reporting either as "missing" would be wrong, so every dependency carries the steps
/// taken to reach its answer and the reader can check the reasoning rather than trust the label.
///
/// This resolves paths only. It does not open, map or load anything it finds; the existence of a
/// file is established with a filesystem check and nothing more.
struct MachODependencyResolver: Sendable {
    /// The binary whose install names are being followed.
    let binary: URL
    /// Where `@loader_path` points: the folder holding this binary.
    private let loaderDirectory: URL
    /// Where `@executable_path` points, and whether that is known or assumed.
    private let executableDirectory: URL
    private let executableIsAssumed: Bool
    /// The bundle a resolved file must sit inside to count as shipped with the application.
    private let container: URL?
    private let inspectionRoot: URL?

    init(binary: URL, inspectionRoot: URL? = nil) {
        self.inspectionRoot = inspectionRoot?.standardizedFileURL.resolvingSymlinksInPath()
        let binary = binary.standardizedFileURL
        self.binary = binary
        self.loaderDirectory = binary.deletingLastPathComponent()

        // Two different ancestors answer two different questions. dyld substitutes the directory
        // of the *process's* main executable, which for a helper application is its own — so
        // @executable_path follows the nearest .app. Whether a library is shipped with the
        // application is answered by the outermost bundle instead: Electron Framework sits in
        // 1Password.app's Frameworks folder, and the helper that loads it from three levels down
        // is still loading something that shipped inside the same application.
        var nearestApplication: URL?
        var outermostBundle: URL?
        var candidate = binary.deletingLastPathComponent()
        while candidate.pathComponents.count > 1 {
            let extensionName = candidate.pathExtension.lowercased()
            if extensionName == "app", nearestApplication == nil { nearestApplication = candidate }
            if ["app", "framework", "xpc", "appex", "plugin", "bundle"].contains(extensionName) {
                outermostBundle = candidate
            }
            candidate = candidate.deletingLastPathComponent()
        }
        let main = nearestApplication?.appendingPathComponent("Contents/MacOS")
        self.executableDirectory = main ?? binary.deletingLastPathComponent()
        self.executableIsAssumed = main != nil && main?.standardizedFileURL != binary.deletingLastPathComponent()
        self.container = outermostBundle
    }

    func resolve(_ dependencies: [MachOBinary.Dependency], searchPaths: [String]) -> [MachOBinary.Dependency] {
        dependencies.map { resolve($0, searchPaths: searchPaths) }
    }

    /// The `LC_RPATH` entries, expanded where they can be and marked where they lead nowhere.
    func searchPaths(_ paths: [String]) -> [MachOBinary.RuntimeSearchPath] {
        paths.map { path in
            let expanded = expand(path).flatMap { allowed($0) ? $0 : nil }
            return .init(path: path, expanded: expanded?.path,
                         exists: expanded.map { isDirectory($0) } ?? false)
        }
    }

    private func resolve(_ dependency: MachOBinary.Dependency, searchPaths: [String]) -> MachOBinary.Dependency {
        var steps: [String] = []
        var resolved: URL?

        if dependency.installName.hasPrefix("@rpath/") {
            let remainder = String(dependency.installName.dropFirst("@rpath/".count))
            if searchPaths.isEmpty {
                steps.append("The binary declares no LC_RPATH entry, so @rpath expands to nothing.")
            } else {
                steps.append(searchPaths.count == 1
                    ? "@rpath is replaced by the binary's one runtime search path."
                    : "@rpath is replaced by each of the binary's \(searchPaths.count) runtime search paths, in order.")
            }
            for path in searchPaths {
                guard let base = expand(path) else {
                    steps.append("\(path) — cannot be expanded from this binary's location.")
                    continue
                }
                let candidate = base.appendingPathComponent(remainder).standardizedFileURL
                if !allowed(candidate) {
                    steps.append("\(path) — outside the downloaded bundle; not inspected.")
                    continue
                }
                if exists(candidate) {
                    steps.append("\(path) → \(base.path)")
                    steps.append("Found \(candidate.path)")
                    resolved = candidate
                    break
                }
                steps.append("\(path) → \(base.path) — no file there.")
            }
            if resolved == nil {
                steps.append(inspectionRoot == nil ? "No runtime search path led to a file on this disk."
                             : "No runtime search path resolved inside the downloaded bundle.")
            }
        } else if dependency.installName.hasPrefix("@") {
            if let candidate = expand(dependency.installName) {
                if dependency.installName.hasPrefix("@executable_path"), executableIsAssumed {
                    steps.append("@executable_path is the main executable's folder, taken to be the enclosing application's.")
                }
                steps.append("\(dependency.installName) → \(candidate.path)")
                if !allowed(candidate) {
                    steps.append("Outside the downloaded bundle; not inspected.")
                } else if exists(candidate) {
                    steps.append("Found \(candidate.path)")
                    resolved = candidate
                } else {
                    steps.append("No file at that path.")
                }
            } else {
                steps.append("\(dependency.installName) uses a placeholder this inspector does not expand.")
            }
        } else {
            let candidate = URL(fileURLWithPath: dependency.installName).standardizedFileURL
            steps.append("Absolute path, used as written.")
            if !allowed(candidate) {
                steps.append("Outside the downloaded bundle; not inspected. A declaration is not evidence that the file is installed.")
            } else if exists(candidate) {
                steps.append("Found \(candidate.path)")
                resolved = candidate
            } else if isSystemPath(dependency.installName) {
                steps.append("No file at that path. Apple serves its system libraries from the dyld shared cache, where this is expected.")
            } else {
                steps.append("No file at that path.")
            }
        }

        let classification = classify(dependency.installName, resolved: resolved)
        return .init(installName: dependency.installName, kind: dependency.kind,
                     currentVersion: dependency.currentVersion,
                     compatibilityVersion: dependency.compatibilityVersion,
                     classification: classification, resolvedPath: resolved?.path, resolution: steps)
    }

    /// Substitutes the two placeholders whose value follows from this binary's own location.
    private func expand(_ path: String) -> URL? {
        for (placeholder, directory) in [("@loader_path", loaderDirectory), ("@executable_path", executableDirectory)] {
            guard path == placeholder || path.hasPrefix(placeholder + "/") else { continue }
            let remainder = String(path.dropFirst(placeholder.count)).trimmingPrefix("/")
            return remainder.isEmpty ? directory : directory.appendingPathComponent(String(remainder)).standardizedFileURL
        }
        return path.hasPrefix("@") ? nil : URL(fileURLWithPath: path).standardizedFileURL
    }

    /// Where the dependency comes from, which is the question behind "is this Apple's or theirs".
    private func classify(_ installName: String, resolved: URL?) -> MachOBinary.Dependency.Classification {
        if installName.hasPrefix("/System/Library/Frameworks") { return .systemFramework }
        if installName.hasPrefix("/System/Library/PrivateFrameworks") { return .privateFramework }
        if isSystemPath(installName) { return .systemLibrary }
        guard let resolved else { return .unresolved }
        let isFramework = resolved.pathComponents.contains { $0.hasSuffix(".framework") }
        if let container, resolved.path.hasPrefix(container.path + "/") {
            return isFramework ? .embeddedFramework : .embeddedLibrary
        }
        return .external
    }

    private func isSystemPath(_ path: String) -> Bool {
        path.hasPrefix("/usr/lib/") || path.hasPrefix("/System/")
    }

    /// Test the lexical boundary before any filesystem resolution or stat.
    /// Stage creation has already validated every symlink in the archive;
    /// the canonical boundary is a second check rather than a host lookup.
    static func contained(_ url: URL, in root: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let base = root.standardizedFileURL.path
        guard path == base || path.hasPrefix(base + "/") else { return false }
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL.path
        return canonical == canonicalRoot || canonical.hasPrefix(canonicalRoot + "/")
    }

    private func allowed(_ url: URL) -> Bool {
        guard let inspectionRoot else { return true }
        return Self.contained(url, in: inspectionRoot)
    }

    private func exists(_ url: URL) -> Bool {
        allowed(url) && FileManager.default.fileExists(atPath: url.path)
    }

    private func isDirectory(_ url: URL) -> Bool {
        guard allowed(url) else { return false }
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }
}
