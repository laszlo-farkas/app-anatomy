import Foundation
import CryptoKit
import Darwin
#if canImport(DownloadMetadataCore)
import DownloadMetadataCore
#endif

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
    let provenance: LocalDownloadMetadata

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
        let provenance = LocalDownloadMetadata.readDescriptor(fd)
        try Task.checkCancellation()
        var path = stat()
        guard fstat(fd, &final) == 0, lstat(url.path, &path) == 0,
              LocalDownloadMetadata.sameIdentity(initial, final),
              LocalDownloadMetadata.sameIdentity(final, path) else { throw Failure.changed }
        let name = String(url.lastPathComponent.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(180))
        return .init(displayName: name, kind: kind, byteCount: initial.st_size,
            modified: Date(timeIntervalSince1970: Double(initial.st_mtimespec.tv_sec)),
            recognizedHeader: recognized, sha256: digest, provenance: provenance)
    }
}
