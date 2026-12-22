import Foundation
import Darwin

/// Validate a directory supplied by a read-only mount or a private package
/// extraction. Use only a stable, caller-owned root; never follow directory
/// links during enumeration and never inspect a foreign device.
enum ContainedBundleTreeValidator {
    enum Failure: Error, Equatable { case unsupportedRoot, unsupportedNode, changed, limit }

    /// Security.framework is allowed only after all bundle executable declarations
    /// in the validated physical tree have been screened. Bundle layout links
    /// were already proven internal by plan(); no archive paths are executed.
    static func validateSignatureInputs(at app: URL, plan: ArchiveContainedLinkPolicy.Plan) throws {
        func isSignatureMetadata(_ path: String) -> Bool {
            let lower = path.lowercased()
            return lower.hasSuffix("/info.plist") || lower.hasSuffix("/_codesignature/coderesources")
        }
        var candidates = Set(plan.entries.filter {
            $0.metadata.kind == .regularFile && isSignatureMetadata($0.metadata.path)
        }.map { $0.metadata.path })
        candidates.formUnion(plan.links.filter {
            isSignatureMetadata($0.path)
        }.map { $0.resolvedTarget })
        guard candidates.count <= 512 else { throw Failure.limit }
        let prefix = app.lastPathComponent + "/"
        for candidate in candidates {
            try Task.checkCancellation()
            guard candidate.hasPrefix(prefix) else { throw Failure.unsupportedNode }
            let file = app.appendingPathComponent(String(candidate.dropFirst(prefix.count)))
            guard MachODependencyResolver.contained(file, in: app) else { throw Failure.unsupportedNode }
            var st = stat()
            guard lstat(file.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  st.st_size >= 0, st.st_size <= 8 << 20 else { throw Failure.unsupportedNode }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: (8 << 20) + 1) ?? Data()
            guard data.count <= 8 << 20,
                  let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { throw Failure.unsupportedNode }
            // Resource seal entries are paths relative to their code bundle.
            // No absolute paths, empty path components or traversal are accepted.
            for key in ["files", "files2"] {
                guard let entries = info[key] as? [String: Any] else { continue }
                guard entries.count <= 80_000 else { throw Failure.limit }
                for name in entries.keys {
                    guard !name.isEmpty, name.utf8.count <= 4096,
                          name.split(separator: "/", omittingEmptySubsequences: false)
                            .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                          !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
                    else { throw Failure.unsupportedNode }
                }
            }
            if let value = info["CFBundleExecutable"] {
                guard let name = value as? String, !name.isEmpty, name != ".", name != "..",
                      name.utf8.count <= 255, !name.contains("/"), !name.contains("\\"),
                      !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
                else { throw Failure.unsupportedNode }
            }
        }
    }

    static func plan(at app: URL, limits: ArchiveEntryPolicy.Limits = .init()) throws -> ArchiveContainedLinkPolicy.Plan {
        guard app.isFileURL, app.pathExtension.lowercased() == "app",
              limits.entries > 0, limits.depth > 0, limits.pathBytes > 0 && limits.pathBytes <= 4096
        else { throw Failure.unsupportedRoot }
        var original = stat()
        guard lstat(app.path, &original) == 0, original.st_mode & S_IFMT == S_IFDIR else {
            throw Failure.unsupportedRoot
        }
        let base = app.lastPathComponent
        var entries: [ArchiveContainedLinkPolicy.Entry] = []
        var remaining = limits.totalBytes

        func visit(_ url: URL, relative: String, depth: Int) throws {
            try Task.checkCancellation()
            guard entries.count < limits.entries, depth <= limits.depth, relative.utf8.count <= limits.pathBytes else {
                throw Failure.limit
            }
            var st = stat()
            guard lstat(url.path, &st) == 0, st.st_dev == original.st_dev else { throw Failure.changed }
            let kind = st.st_mode & S_IFMT
            if kind == S_IFDIR {
                entries.append(.init(.init(path: relative, kind: .directory, expandedBytes: 0)))
                let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                guard children.count <= limits.entries - entries.count else { throw Failure.limit }
                for child in children {
                    try visit(child, relative: relative + "/" + child.lastPathComponent, depth: depth + 1)
                }
            } else if kind == S_IFLNK {
                var bytes = [UInt8](repeating: 0, count: limits.pathBytes + 1)
                let count = bytes.withUnsafeMutableBytes { raw in
                    readlink(url.path, raw.baseAddress!, raw.count)
                }
                guard count > 0, count <= limits.pathBytes,
                      let target = String(bytes: bytes.prefix(count), encoding: .utf8),
                      target.utf8.elementsEqual(bytes.prefix(count)),
                      UInt64(count) <= remaining else { throw Failure.unsupportedNode }
                remaining -= UInt64(count)
                entries.append(.init(.init(path: relative, kind: .symbolicLink, expandedBytes: UInt64(count)), target: target))
            } else if kind == S_IFREG {
                guard st.st_size >= 0, UInt64(st.st_size) <= limits.perFileBytes,
                      UInt64(st.st_size) <= remaining else { throw Failure.limit }
                remaining -= UInt64(st.st_size)
                entries.append(.init(.init(path: relative, kind: .regularFile, expandedBytes: UInt64(st.st_size))))
            } else { throw Failure.unsupportedNode }
        }
        try visit(app, relative: base, depth: 1)
        var after = stat()
        guard lstat(app.path, &after) == 0, after.st_dev == original.st_dev, after.st_ino == original.st_ino else {
            throw Failure.changed
        }
        return try ArchiveContainedLinkPolicy.plan(entries, limits: limits)
    }
}
