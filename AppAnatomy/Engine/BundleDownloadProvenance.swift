import Darwin
import Foundation
#if canImport(DownloadMetadataCore)
import DownloadMetadataCore
#endif

/// Unauthenticated local metadata on the selected .app directory itself. It is
/// neither a verified download record nor evidence of installation or trust.
struct BundleDownloadProvenance: Equatable, Sendable {
    /// A separate installed-app presentation identity. Detached downloads
    /// and mismatched or stale inspector subjects do not obtain a reader.
    struct Subject: Hashable, Sendable {
        let url: URL
        let inspectionDate: Date

        static func installed(_ selected: URL?, report: URL, analysis: URL,
                              downloaded: Bool, inspectionDate: Date) -> Self? {
            guard !downloaded, let selected,
                  selected.isFileURL, report.isFileURL, analysis.isFileURL,
                  selected.pathExtension.lowercased() == "app",
                  selected.standardizedFileURL == report.standardizedFileURL,
                  selected.standardizedFileURL == analysis.standardizedFileURL
            else { return nil }
            return .init(url: selected, inspectionDate: inspectionDate)
        }
    }

    typealias Availability = LocalDownloadMetadata.Availability

    let sourceStatus: Availability
    let hosts: [String]
    let quarantineStatus: Availability
    let recordedQuarantineDate: Date?

    static let unavailable = Self(sourceStatus: .unavailable, hosts: [],
                                 quarantineStatus: .unavailable, recordedQuarantineDate: nil)

    static func inspect(_ url: URL) -> Self {
        guard url.isFileURL, url.pathExtension.lowercased() == "app" else { return .unavailable }
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .unavailable }
        defer { close(fd) }
        var before = stat(), after = stat(), path = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFDIR else { return .unavailable }
        let report = readDescriptor(fd)
        guard fstat(fd, &after) == 0, lstat(url.path, &path) == 0,
              sameIdentity(before, after), sameIdentity(after, path)
        else { return .unavailable }
        return report
    }

    /// The container inspector owns this pinned descriptor and validates its
    /// identity across hashing, tool inspection and metadata capture.
    static func inspectContainerDescriptor(_ fd: Int32) -> Self {
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG else {
            return .unavailable
        }
        let report = readDescriptor(fd)
        guard fstat(fd, &after) == 0, sameIdentity(before, after) else { return .unavailable }
        return report
    }

    private static func readDescriptor(_ fd: Int32) -> Self {
        let value = LocalDownloadMetadata.readDescriptor(fd)
        return .init(sourceStatus: value.sourceStatus, hosts: value.hosts,
                     quarantineStatus: value.quarantineStatus, recordedQuarantineDate: value.recordedQuarantineDate)
    }

    static func sameIdentity(_ a: stat, _ b: stat) -> Bool {
        LocalDownloadMetadata.sameIdentity(a, b)
    }

    static func parseHosts(_ data: Data) -> [String]? { LocalDownloadMetadata.parseHosts(data) }
    static func parseQuarantineDate(_ data: Data) -> Date? { LocalDownloadMetadata.parseQuarantineDate(data) }
}
