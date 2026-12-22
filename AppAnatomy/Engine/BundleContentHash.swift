import CryptoKit
import Foundation

/// SHA-256 of a file, or of everything a component contains.
///
/// Never run over a bundle as a matter of course. Hashing 573 MB to answer a question nobody
/// asked is the cost that makes an inspector unusable, so this runs in exactly three cases: a
/// reader asks for one specific thing, a comparison needs to tell "rebuilt" from "unchanged",
/// or a pipeline asks for digests explicitly.
///
/// Reads in chunks and checks for cancellation between them, so hashing a large framework can
/// be abandoned the moment the reader selects something else.
enum BundleContentHash {
    /// How much was hashed, and whether anything was left out.
    ///
    /// A digest over part of a bundle is not a digest of that bundle, and presenting one as the
    /// other would make every comparison built on it wrong. So the limits are reported with the
    /// value rather than applied silently.
    struct Digest: Sendable, Equatable {
        /// Lowercase hexadecimal, the form every other tool prints.
        let hex: String
        let fileCount: Int
        let bytes: Int64
        /// `true` when a limit stopped the walk, which makes the digest a partial one.
        let isPartial: Bool

        /// The first twelve characters, which is what fits in a row and is enough to compare
        /// two by eye. The full value is always available to copy.
        var short: String { String(hex.prefix(12)) }
    }

    enum Failure: LocalizedError {
        case unreadable(String)
        case tooLarge(Int64)

        var errorDescription: String? {
            switch self {
            case let .unreadable(path): "\(path) could not be read."
            case let .tooLarge(limit):
                "The file is larger than the \(FileSize.string(limit)) hashing limit."
            }
        }
    }

    /// A ceiling per file. Generous — an Electron framework's binary is hundreds of megabytes —
    /// but present, so a sparse or absurd file cannot turn one click into an unbounded read.
    static let maximumFileBytes: Int64 = 4 << 30

    /// SHA-256 of one file.
    static func file(at url: URL) throws -> Digest {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard size <= maximumFileBytes else { throw Failure.tooLarge(maximumFileBytes) }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw Failure.unreadable(url.lastPathComponent)
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        var read: Int64 = 0
        while true {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            read += Int64(chunk.count)
            guard read <= maximumFileBytes else { throw Failure.tooLarge(maximumFileBytes) }
            hasher.update(data: chunk)
        }
        return Digest(hex: hex(hasher.finalize()), fileCount: 1, bytes: read, isPartial: false)
    }

    /// A content fingerprint for a whole component.
    ///
    /// Built from each file's relative path, its size and its own digest, in sorted order — so
    /// the answer does not depend on the order the filesystem happened to return, and moving a
    /// file changes the result as much as editing it does. Symbolic links contribute their
    /// target rather than being followed, which keeps a framework's `Versions/Current` from
    /// hashing the same bytes twice.
    ///
    /// - Parameters:
    ///   - limit: how many files are hashed before the digest is declared partial.
    ///   - maximumBytes: the same ceiling expressed in bytes.
    static func component(at url: URL, limit: Int = 20_000,
                          maximumBytes: Int64 = 8 << 30) throws -> Digest {
        let manager = FileManager.default
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if values.isDirectory != true || values.isSymbolicLink == true {
            return try file(at: url)
        }

        // Collected first and sorted, because a digest that depends on enumeration order is
        // not a digest of the content.
        var entries: [(path: String, url: URL, isLink: Bool)] = []
        var truncated = false
        let prefix = url.standardizedFileURL.path + "/"
        guard let walker = manager.enumerator(
            at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: []) else { throw Failure.unreadable(url.lastPathComponent) }
        for case let child as URL in walker {
            try Task.checkCancellation()
            guard entries.count < limit else { truncated = true; break }
            let childValues = try? child.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if childValues?.isSymbolicLink == true {
                // Do not descend: the target is elsewhere in the same bundle and is hashed there.
                walker.skipDescendants()
                let path = child.standardizedFileURL.path
                guard path.hasPrefix(prefix) else { continue }
                entries.append((String(path.dropFirst(prefix.count)), child, true))
                continue
            }
            guard childValues?.isRegularFile == true else { continue }
            let path = child.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { continue }
            entries.append((String(path.dropFirst(prefix.count)), child, false))
        }
        entries.sort { $0.path < $1.path }

        var hasher = SHA256()
        var hashed = 0
        var total: Int64 = 0
        for entry in entries {
            try Task.checkCancellation()
            guard total < maximumBytes else { truncated = true; break }
            hasher.update(data: Data(entry.path.utf8))
            hasher.update(data: Data([0]))
            if entry.isLink {
                // A link's content is where it points, and that is what has to be sealed:
                // a framework whose Current moved from A to B is a changed framework.
                let target = (try? manager.destinationOfSymbolicLink(atPath: entry.url.path)) ?? ""
                hasher.update(data: Data("link:\(target)".utf8))
            } else {
                let digest = try file(at: entry.url)
                hasher.update(data: Data(digest.hex.utf8))
                total += digest.bytes
            }
            hasher.update(data: Data([0]))
            hashed += 1
        }
        return Digest(hex: hex(hasher.finalize()), fileCount: hashed, bytes: total,
                      isPartial: truncated)
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
