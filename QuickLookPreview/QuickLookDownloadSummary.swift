import Foundation
import CryptoKit
import Darwin

/// Tiny Finder preview evidence model. No snapshot copy, extraction, mount,
/// process, network, installed-app lookup, or persistent state.
struct QuickLookDownloadSummary: Sendable, Equatable {
    enum Kind: String, Sendable {
        case zip = "ZIP archive", pkg = "Installer package", dmg = "Disk image"
        init?(_ url: URL) {
            switch url.pathExtension.lowercased() {
            case "zip": self = .zip
            case "pkg", "mpkg": self = .pkg
            case "dmg": self = .dmg
            default: return nil
            }
        }
    }
    enum Failure: Error, Equatable { case unsupported, notRegular, changed }
    let displayName: String
    let kind: Kind
    let byteCount: Int64
    let modified: Date
    let recognizedHeader: Bool
    let sha256: String?
    let sourceHost: String?
    let hasQuarantineMetadata: Bool

    static let hashBudget: Int64 = 8 << 20

    static func inspect(_ url: URL, hashLimit: Int64 = hashBudget) throws -> Self {
        guard url.isFileURL, let kind = Kind(url), hashLimit >= 0, hashLimit <= hashBudget else {
            throw Failure.unsupported
        }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.notRegular }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var initial = stat(), final = stat()
        guard fstat(fd, &initial) == 0, initial.st_mode & S_IFMT == S_IFREG, initial.st_size >= 0 else {
            throw Failure.notRegular
        }
        try Task.checkCancellation()
        var marker = [UInt8](repeating: 0, count: 4)
        let offset: off_t = kind == .dmg ? max(0, initial.st_size - 512) : 0
        let n = marker.withUnsafeMutableBytes { pread(fd, $0.baseAddress, 4, offset) }
        let recognized: Bool
        switch kind {
        case .zip: recognized = n == 4 && (marker == [0x50,0x4b,0x03,0x04] || marker == [0x50,0x4b,0x05,0x06])
        case .pkg: recognized = n == 4 && marker == Array("xar!".utf8)
        case .dmg: recognized = initial.st_size >= 512 && n == 4 && marker == Array("koly".utf8)
        }
        var digest: String?
        if initial.st_size <= hashLimit {
            var hash = SHA256(), count: Int64 = 0
            while count <= initial.st_size {
                try Task.checkCancellation()
                let cap = Int(min(64 << 10, initial.st_size - count + 1))
                let chunk = try file.read(upToCount: cap) ?? Data()
                if chunk.isEmpty { break }
                count += Int64(chunk.count)
                guard count <= initial.st_size else { throw Failure.changed }
                hash.update(data: chunk)
            }
            guard count == initial.st_size else { throw Failure.changed }
            digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
        let sourceHost = attribute(fd, "com.apple.metadata:kMDItemWhereFroms").flatMap { bytes -> String? in
            guard let list = (try? PropertyListSerialization.propertyList(from: bytes, format: nil)) as? [String] else { return nil }
            return list.prefix(8).compactMap { item -> String? in
                guard let url = URLComponents(string: item), let scheme = url.scheme?.lowercased(),
                      ["https", "http"].contains(scheme), let host = url.host, !host.isEmpty else { return nil }
                return String(host.prefix(253))
            }.first
        }
        let hasQuarantine = attribute(fd, "com.apple.quarantine") != nil
        guard fstat(fd, &final) == 0, final.st_size == initial.st_size,
              final.st_dev == initial.st_dev, final.st_ino == initial.st_ino,
              final.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec,
              final.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec,
              final.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec,
              final.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec else { throw Failure.changed }
        let name = String(url.lastPathComponent.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(180))
        return .init(displayName: name, kind: kind, byteCount: initial.st_size,
            modified: Date(timeIntervalSince1970: Double(initial.st_mtimespec.tv_sec)),
            recognizedHeader: recognized, sha256: digest, sourceHost: sourceHost,
            hasQuarantineMetadata: hasQuarantine)
    }
    /// Read only the selected descriptor's bounded provenance attributes.
    /// The preview exposes host names, never URLs, paths, query strings,
    /// credentials, quarantine identifiers or links to an external site.
    private static func attribute(_ fd: Int32, _ name: String) -> Data? {
        let size = fgetxattr(fd, name, nil, 0, 0, 0)
        guard size > 0, size <= 16_384 else { return nil }
        var data = Data(count: size)
        let n = data.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, size, 0, 0) }
        return n == size ? data : nil
    }

}
