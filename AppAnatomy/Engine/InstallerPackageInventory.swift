import Darwin
import Foundation

/// A static inventory of the *installer* distinct from the applications
/// packaged inside it. Script names and BOM declarations are inert evidence,
/// not an assertion that the installer will run a particular action.
struct InstallerPackageInventory: Sendable {
    struct Entry: Identifiable, Hashable, Sendable {
        enum Kind: String, Sendable { case packageInfo = "Package metadata", distribution = "Distribution metadata", bom = "Bill of materials", script = "Installer Scripts item", payload = "Other payload file" }
        let path: String
        let kind: Kind
        let size: Int64
        var id: String { path }
    }
    struct BOMListing: Identifiable, Hashable, Sendable {
        let path: String
        let paths: [String]
        let complete: Bool
        var id: String { path }
    }
    let entries: [Entry]
    var partial: Bool
    var billsOfMaterials: [BOMListing] = []
    struct Preview: Identifiable, Hashable, Sendable {
        let path: String
        let text: String
        var id: String { path }
    }
    var previews: [Preview] = []

    /// Small UTF-8 previews of regular metadata and Scripts entries.
    /// No interpreter, XML resolution, shell, or app execution is used.
    func readingTextPreviews(expanded: URL) throws -> Self {
        var result = self, budget = 512 << 10
        let candidates = entries.filter { [.script, .packageInfo, .distribution].contains($0.kind) }
        for item in candidates.prefix(64) {
            try Task.checkCancellation()
            guard item.size > 0, item.size <= 64 << 10, item.size <= budget else { continue }
            let url = expanded.appendingPathComponent(item.path)
            guard MachODependencyResolver.contained(url, in: expanded) else { continue }
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size == item.size,
                  let bytes = try? file.read(upToCount: Int(item.size) + 1), bytes.count == item.size,
                  let text = String(data: bytes, encoding: .utf8),
                  !text.unicodeScalars.contains(where: { $0 == "\0" }) else { continue }
            let plain = text.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0) }
                .map(String.init).joined()
            result.previews.append(.init(path: item.path, text: plain))
            budget -= bytes.count
        }
        return result
    }

    /// Listing a BOM reads declared paths as text, not files from the
    /// running system. Only the exact private, regular, nonlinked BOMs
    /// discovered during the scan can be passed to the OS reader.
    func readingBOMs(expanded: URL, profile: String, maxPaths: Int = 12_000) throws -> Self {
        var result = self, remaining = max(0, maxPaths)
        let boms = entries.filter { $0.kind == .bom }
        if boms.count > 32 { result.partial = true }
        for bom in boms.prefix(32) {
            try Task.checkCancellation()
            var paths: [String] = [], complete = false
            let url = expanded.appendingPathComponent(bom.path)
            var st = stat()
            if remaining > 0, lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
               MachODependencyResolver.contained(url, in: expanded) {
                do {
                    let bytes = try ContainerTool.run("/usr/bin/sandbox-exec",
                        ["-p", profile, "/usr/bin/lsbom", "-s", url.path], seconds: 15, limit: 2 << 20)
                    let lines = String(decoding: bytes, as: UTF8.self).split(separator: "\n")
                    let valid = lines.filter { $0.utf8.count <= 4096 &&
                        !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }
                    paths = valid.prefix(remaining).map(String.init)
                    complete = paths.count == lines.count
                } catch is CancellationError { throw CancellationError() } catch { }
            }
            remaining -= paths.count
            result.billsOfMaterials.append(.init(path: bom.path, paths: paths, complete: complete))
        }
        return result
    }

    static func scan(_ expanded: URL, maxVisited: Int = 80_000, maxEntries: Int = 2_000) throws -> Self {
        guard expanded.isFileURL, maxVisited > 0, maxEntries > 0 else { throw CocoaError(.fileReadUnsupportedScheme) }
        let root = expanded.standardizedFileURL
        var rootStat = stat()
        guard lstat(root.path, &rootStat) == 0, rootStat.st_mode & S_IFMT == S_IFDIR else {
            throw CocoaError(.fileReadNoPermission)
        }
        let prefix = root.path + "/"
        var failed = false
        guard let cursor = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
            options: [], errorHandler: { _, _ in failed = true; return false }) else {
            throw CocoaError(.fileReadNoPermission)
        }
        var entries: [Entry] = [], visited = 0, truncated = false
        for case let file as URL in cursor {
            try Task.checkCancellation()
            visited += 1
            if visited > maxVisited { truncated = true; break }
            let path = file.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { cursor.skipDescendants(); failed = true; continue }
            let relative = String(path.dropFirst(prefix.count))
            let parts = relative.split(separator: "/")
            guard parts.count <= 64, relative.utf8.count <= 4096,
                !relative.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                cursor.skipDescendants(); failed = true; continue
            }
            var st = stat()
            guard lstat(path, &st) == 0, st.st_dev == rootStat.st_dev else {
                cursor.skipDescendants(); failed = true; continue
            }
            let type = st.st_mode & S_IFMT
            // Do not follow links or inspect code inside app bundles twice.
            if type == S_IFLNK { continue }
            if type == S_IFDIR && file.pathExtension.lowercased() == "app" {
                cursor.skipDescendants(); continue
            }
            guard type == S_IFREG, st.st_size >= 0 else { continue }
            let kind: Entry.Kind?
            if parts.contains("Scripts") { kind = .script }
            else if parts.contains("Payload") { kind = .payload }
            else if file.lastPathComponent == "PackageInfo" { kind = .packageInfo }
            else if file.lastPathComponent == "Distribution" { kind = .distribution }
            else if file.lastPathComponent == "Bom" { kind = .bom }
            else { kind = nil }
            guard let kind else { continue }
            if entries.count >= maxEntries { truncated = true; break }
            entries.append(.init(path: relative, kind: kind, size: st.st_size))
        }
        return .init(entries: entries.sorted { $0.path < $1.path }, partial: failed || truncated)
    }
}
