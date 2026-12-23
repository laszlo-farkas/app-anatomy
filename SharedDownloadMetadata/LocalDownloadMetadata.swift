import Darwin
import Foundation

/// Shared read-only, redacted local metadata. No file paths, URLs,
/// quarantine agent names or identifiers are retained. The selected
/// descriptor and its before/after identity are owned by the caller.
public struct LocalDownloadMetadata: Equatable, Sendable {
    public enum Availability: String, Sendable {
        case recorded = "Recorded"
        case notRecorded = "Not recorded"
        case unavailable = "Unavailable"
    }

    public let sourceStatus: Availability
    public let hosts: [String]
    public let quarantineStatus: Availability
    /// The timestamp declared by quarantine metadata, not an installed-at date.
    public let recordedQuarantineDate: Date?

    public static let unavailable = Self(sourceStatus: .unavailable, hosts: [],
                                 quarantineStatus: .unavailable, recordedQuarantineDate: nil)

    private enum Attribute { case bytes(Data), absent, unavailable }

    public static func readDescriptor(_ fd: Int32) -> Self {
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0, [mode_t(S_IFREG), mode_t(S_IFDIR)].contains(before.st_mode & S_IFMT) else { return .unavailable }
        let source = attribute(fd, "com.apple.metadata:kMDItemWhereFroms")
        let quarantine = attribute(fd, "com.apple.quarantine")
        guard fstat(fd, &after) == 0, sameIdentity(before, after) else { return .unavailable }
        let sourceStatus: Availability
        let hosts: [String]
        switch source {
        case .absent: sourceStatus = .notRecorded; hosts = []
        case .unavailable: sourceStatus = .unavailable; hosts = []
        case .bytes(let data):
            if let origins = parseHosts(data) { sourceStatus = .recorded; hosts = origins }
            else { sourceStatus = .unavailable; hosts = [] }
        }
        let quarantineStatus: Availability
        let date: Date?
        switch quarantine {
        case .absent: quarantineStatus = .notRecorded; date = nil
        case .unavailable: quarantineStatus = .unavailable; date = nil
        case .bytes(let data): quarantineStatus = .recorded; date = parseQuarantineDate(data)
        }
        return .init(sourceStatus: sourceStatus, hosts: hosts,
                     quarantineStatus: quarantineStatus, recordedQuarantineDate: date)
    }

    public static func sameIdentity(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_mode == b.st_mode &&
        a.st_size == b.st_size &&
        a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec &&
        a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
        a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec &&
        a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }

    private static func attribute(_ fd: Int32, _ name: String) -> Attribute {
        let size = fgetxattr(fd, name, nil, 0, 0, 0)
        if size < 0 { return errno == ENOATTR ? .absent : .unavailable }
        guard size > 0, size <= 16_384 else { return .unavailable }
        var data = Data(count: size)
        let count = data.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, size, 0, 0) }
        return count == size ? .bytes(data) : .unavailable
    }

    /// Keep only normalized, display-safe HTTP(S) hosts. Never retain full URLs
    /// (which can carry private paths, credentials, query tokens or fragments).
    public static func parseHosts(_ data: Data) -> [String]? {
        guard !data.isEmpty, data.count <= 16_384,
              let urls = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String]
        else { return nil }
        var seen = Set<String>(), result: [String] = []
        for raw in urls.prefix(32) {
            guard raw.utf8.count <= 4096,
                  let parts = URLComponents(string: raw),
                  let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
                  let host = parts.percentEncodedHost?.lowercased(), !host.isEmpty,
                  host.utf8.count <= 253,
                  host.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 }),
                  !host.hasPrefix("."), !host.contains("..")
            else { continue }
            if seen.insert(host).inserted { result.append(host) }
        }
        return result
    }

    public static func parseQuarantineDate(_ data: Data) -> Date? {
        guard !data.isEmpty, data.count <= 4096,
              let raw = String(data: data, encoding: .utf8) else { return nil }
        let fields = raw.split(separator: ";", maxSplits: 3, omittingEmptySubsequences: false)
        guard fields.count >= 2, !fields[1].isEmpty, fields[1].utf8.count <= 16,
              fields[1].utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let seconds = UInt64(fields[1], radix: 16), seconds <= 4_102_444_800
        else { return nil }
        return Date(timeIntervalSince1970: Double(seconds))
    }
}
