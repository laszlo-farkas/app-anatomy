import Foundation
import Darwin

/// A download is an archive, not an installed app. Enumeration reads only
/// regular-file metadata from the immediate folder, never archive bytes.
struct DownloadedPackageEntry: Identifiable, Hashable, Sendable {
    let url: URL
    let size: Int64
    var id: URL { url }
    var name: String { url.lastPathComponent }
    var format: String { PackageInspection.Kind(url: url)?.rawValue ?? "Download" }

    static func read(_ url: URL) -> DownloadedPackageEntry? {
        guard url.isFileURL, PackageInspection.Kind(url: url) != nil else { return nil }
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size >= 0 else { return nil }
        return .init(url: url.standardizedFileURL, size: st.st_size)
    }
}

struct DownloadedPackageInventory: Sendable {
    let entries: [DownloadedPackageEntry]
    let partial: Bool
    static func read(folder: URL, maxVisited: Int = 4000, maxPackages: Int = 500) throws -> Self {
        guard folder.isFileURL, maxVisited > 0, maxPackages > 0 else { throw CocoaError(.fileReadUnsupportedScheme) }
        var failed = false
        guard let cursor = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants], errorHandler: { _, _ in
                    failed = true
                    return false
                }) else { throw CocoaError(.fileReadNoPermission) }
        var entries: [DownloadedPackageEntry] = [], visited = 0, partial = false
        for case let child as URL in cursor {
            try Task.checkCancellation()
            visited += 1
            if visited > maxVisited { partial = true; break }
            if let entry = DownloadedPackageEntry.read(child) {
                if entries.count >= maxPackages { partial = true; break }
                entries.append(entry)
            }
        }
        return .init(entries: entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                     partial: partial || failed)
    }
}
