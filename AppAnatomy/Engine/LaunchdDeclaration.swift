import CoreFoundation
import Darwin
import Foundation

/// Static launchd configuration, never a claim about registration or process state.
/// Arguments, environment values and arbitrary plist strings are not displayed or
/// interpreted as executable paths.
struct LaunchdDeclaration: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case absolute(String), bundleRelative(String), unresolved
    }

    let label: String
    let target: Target
    let runAtLoad: Bool?
    let keepAliveConfigured: Bool
    let disabled: Bool?

    init?(_ plist: [String: Any]) {
        guard let label = plist["Label"] as? String, Self.safe(label, limit: 512) else { return nil }
        self.label = label
        if let program = plist["Program"] {
            if plist["BundleProgram"] == nil, let path = program as? String, Self.validPath(path, absolute: true) {
                target = .absolute(path)
            } else { target = .unresolved }
        } else if let relative = plist["BundleProgram"] {
            if let path = relative as? String, Self.validPath(path, absolute: false) {
                target = .bundleRelative(path)
            } else { target = .unresolved }
        } else if let arguments = plist["ProgramArguments"] as? [String],
                  let first = arguments.first, Self.validPath(first, absolute: true) {
            target = .absolute(first)
        } else { target = .unresolved }
        runAtLoad = Self.boolean(plist["RunAtLoad"])
        disabled = Self.boolean(plist["Disabled"])
        keepAliveConfigured = Self.boolean(plist["KeepAlive"]) == true || plist["KeepAlive"] is [String: Any]
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }

    private static func safe(_ value: String, limit: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= limit &&
        !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func validPath(_ value: String, absolute: Bool) -> Bool {
        guard safe(value, limit: 4096), value.hasPrefix("/") == absolute else { return false }
        let components = (absolute ? String(value.dropFirst()) : value).split(separator: "/", omittingEmptySubsequences: false)
        return !components.isEmpty && components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    var absoluteProgram: String? {
        guard case .absolute(let path) = target else { return nil }
        return path
    }

    var targetDescription: String {
        switch target {
        case .absolute(let path): path
        case .bundleRelative(let path): "Bundle-relative: \(path)"
        case .unresolved: "Not resolved from the declaration"
        }
    }

    func addAttributes(to entity: inout AnatomyEntity, source: AnatomyAnalyzer, location: String) {
        entity.add("Launchd label", label, from: source)
        entity.add("Declared executable", targetDescription, from: source)
        entity.add("Declaration location", location, from: source)
        entity.add("Run at load (declared)", runAtLoad.map { $0 ? "Yes" : "No" }, from: source)
        if keepAliveConfigured { entity.add("KeepAlive", "Configured in plist", from: source) }
        entity.add("Disabled (declared)", disabled.map { $0 ? "Yes" : "No" }, from: source)
        entity.add("Runtime status", "Not checked — registration and running state are unknown", from: source)
    }

    /// Bounded no-follow read. A regular, stable descriptor and matching named
    /// entry are required; no file content is executed or mapped.
    static func readPlist(at directory: Int32, name: String, expected: AnatomyNode? = nil, expectedFile: stat? = nil) -> [String: Any]? {
        guard name.hasSuffix(".plist"), !name.contains("/"), safe(name, limit: 1024) else { return nil }
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var before = stat(), after = stat(), named = stat()
        guard fstat(fd, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG,
              before.st_nlink == 1, (1...1_048_576).contains(before.st_size) else { return nil }
        if let expectedFile, !same(expectedFile, before) { return nil }
        if let expected {
            let modified = Date(timeIntervalSince1970: Double(before.st_mtimespec.tv_sec) +
                                Double(before.st_mtimespec.tv_nsec) / 1_000_000_000)
            guard expected.children == nil, expected.kind != .symbolicLink,
                  expected.kind != .accessRestricted, expected.bytes == before.st_size,
                  let date = expected.modifiedAt,
                  abs(date.timeIntervalSince(modified)) < 0.000_002 else { return nil }
        }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while bytes.count < before.st_size {
            if Task.isCancelled { return nil }
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, min(raw.count, Int(before.st_size) - bytes.count))
            }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return nil }
            bytes.append(contentsOf: buffer.prefix(count))
        }
        guard fstat(fd, &after) == 0, fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              same(before, after), same(after, named),
              let plist = try? PropertyListSerialization.propertyList(from: bytes, options: [], format: nil) as? [String: Any]
        else { return nil }
        return plist
    }

    private static func same(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_mode == b.st_mode && a.st_size == b.st_size &&
        a.st_nlink == b.st_nlink && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec &&
        a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec &&
        a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }

    static func readPlist(at url: URL) -> [String: Any]? {
        let directory = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        return readPlist(at: directory, name: url.lastPathComponent)
    }

    struct BundledJob: Equatable, Sendable {
        let relativePath: String
        let type: AnatomyEntityType
        let declaration: LaunchdDeclaration
    }

    struct BundledSnapshot: Equatable, Sendable {
        let jobs: [BundledJob]
        let partial: Bool
        static let unavailable = Self(jobs: [], partial: true)
    }

    /// Record only the ordinary launchd plist candidates seen by the tree walk.
    /// The stat witness stays within that inspection, never in the persisted graph.
    static func fileWitness(_ url: URL, relativePath: String) -> stat? {
        guard relativePath.hasSuffix(".plist"),
              relativePath.hasPrefix("Contents/Library/Launch") else { return nil }
        let parts = relativePath.split(separator: "/")
        guard parts.count == 4, parts[0] == "Contents", parts[1] == "Library",
              ["LaunchAgents", "LaunchDaemons"].contains(String(parts[2])),
              parts[3].hasSuffix(".plist") else { return nil }
        var value = stat()
        guard lstat(url.path, &value) == 0, (value.st_mode & S_IFMT) == S_IFREG,
              value.st_nlink == 1 else { return nil }
        return value
    }

    /// Keep a physical root witness across the file-tree scan. Never attach
    /// declarations from a replacement bundle to an older inspection report.
    static func rootWitness(_ root: URL) -> stat? {
        var value = stat()
        guard root.isFileURL, lstat(root.path, &value) == 0,
              (value.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return value
    }

    /// Walk only the two documented root-relative locations, never arbitrary
    /// symlinks, never external directories or nested unbounded scans.
    static func bundled(in root: URL, expectedRoot: stat? = nil,
                        inventory: AnatomyNode? = nil, fileWitnesses: [String: stat]? = nil) -> BundledSnapshot {
        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { return .unavailable }
        defer { close(rootFD) }
        var rootBefore = stat()
        guard fstat(rootFD, &rootBefore) == 0,
              expectedRoot.map({ same($0, rootBefore) }) ?? true else { return .unavailable }
        var jobs: [BundledJob] = []
        var partial = false
        // When attached to an AnatomyReport, only accept entries the same
        // bounded tree walk saw; newly appeared files are not retroactive facts.
        var expectedPaths: [String: AnatomyNode] = [:]
        if let inventory {
            let library = inventory.children?.first { $0.id == "Contents" }?
                .children?.first { $0.id == "Contents/Library" }
            for folder in library?.children ?? [] where
                ["Contents/Library/LaunchAgents", "Contents/Library/LaunchDaemons"].contains(folder.id) {
                if folder.children == nil { partial = true }
                for entry in folder.children ?? [] where entry.id.hasSuffix(".plist") {
                    expectedPaths[entry.id] = entry
                }
            }
        }
        for (folder, type) in [("LaunchAgents", AnatomyEntityType.launchAgent), ("LaunchDaemons", .launchDaemon)] {
            let contents = openat(rootFD, "Contents", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard contents >= 0 else { if errno != ENOENT { partial = true }; continue }
            defer { close(contents) }
            let library = openat(contents, "Library", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard library >= 0 else { if errno != ENOENT { partial = true }; continue }
            defer { close(library) }
            let folderFD = openat(library, folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard folderFD >= 0 else { if errno != ENOENT { partial = true }; continue }
            defer { close(folderFD) }
            var contentsBefore = stat(), libraryBefore = stat(), folderBefore = stat()
            guard fstat(contents, &contentsBefore) == 0, fstat(library, &libraryBefore) == 0,
                  fstat(folderFD, &folderBefore) == 0 else { partial = true; continue }
            let startIndex = jobs.count
            let duplicate = dup(folderFD)
            guard duplicate >= 0 else { partial = true; continue }
            guard let stream = fdopendir(duplicate) else { close(duplicate); partial = true; continue }
            defer { closedir(stream) }
            var count = 0
            while true {
                if Task.isCancelled { return .unavailable }
                errno = 0
                guard let entry = readdir(stream) else { if errno != 0 { partial = true }; break }
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: 1024) { String(validatingUTF8: $0) }
                }
                guard let name, name != ".", name != ".." else { continue }
                count += 1
                guard count <= 64 else { partial = true; break }
                guard name.hasSuffix(".plist") else { continue }
                let relative = "Contents/Library/\(folder)/\(name)"
                let expected = expectedPaths[relative]
                if inventory != nil, expected == nil { partial = true; continue }
                let witness = fileWitnesses?[relative]
                if fileWitnesses != nil, witness == nil { partial = true; continue }
                guard let plist = readPlist(at: folderFD, name: name, expected: expected, expectedFile: witness),
                      let job = LaunchdDeclaration(plist) else {
                    partial = true; continue
                }
                jobs.append(.init(relativePath: relative, type: type, declaration: job))
            }
            // Validate every named directory after reading the pinned descriptors.
            // If a directory was detached/replaced, discard that folder's evidence.
            var contentsAfter = stat(), libraryAfter = stat(), folderAfter = stat()
            guard fstatat(rootFD, "Contents", &contentsAfter, AT_SYMLINK_NOFOLLOW) == 0,
                  fstatat(contents, "Library", &libraryAfter, AT_SYMLINK_NOFOLLOW) == 0,
                  fstatat(library, folder, &folderAfter, AT_SYMLINK_NOFOLLOW) == 0,
                  same(contentsBefore, contentsAfter), same(libraryBefore, libraryAfter),
                  same(folderBefore, folderAfter) else {
                jobs.removeSubrange(startIndex..<jobs.count)
                partial = true
                continue
            }
        }
        guard !Task.isCancelled, let named = rootWitness(root), same(rootBefore, named) else {
            return .unavailable
        }
        if inventory != nil, Set(jobs.map(\.relativePath)) != Set(expectedPaths.keys) { partial = true }
        return .init(jobs: jobs.sorted { $0.relativePath < $1.relativePath }, partial: partial)
    }
}
