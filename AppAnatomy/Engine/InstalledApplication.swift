import Foundation

struct InstalledApplication: Identifiable, Hashable, Sendable {
    let id: URL
    let url: URL
    let name: String
    let bundleIdentifier: String?
    let version: String?
    let build: String?
    let minimumSystemVersion: String?
    let executableName: String?
    let packageType: String?
    let category: String?
    let isSystemApp: Bool
    let sizeInBytes: Int64?
    /// The fully resolved path, for comparison against what the system reports about
    /// running processes. Resolved once here rather than on every filter pass.
    let canonicalPath: String

    /// The name the library list draws, which is the bundle's file name.
    ///
    /// Kept apart from `name` on purpose: they disagree more often than one would expect.
    /// Visual Studio Code ships as `Visual Studio Code.app` and declares `CFBundleName` of
    /// `Code`, so the list says one thing and every other part of the app says the other.
    var fileName: String { url.lastPathComponent }

    /// Whether this application answers a search.
    ///
    /// The rule is that whatever a person can *see* they must be able to type. The list draws
    /// the file name, so the file name has to match — before this, typing "Visual Studio Code"
    /// against a row reading "Visual Studio Code.app" returned nothing at all, because only the
    /// declared `CFBundleName` was searched. The `.app` suffix is matched with and without it,
    /// since nobody types the extension.
    ///
    /// The declared name and the bundle identifier stay searchable too: they are what somebody
    /// arriving from a crash report or a `defaults` domain already has in hand.
    func matchesSearch(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let candidates = [fileName, url.deletingPathExtension().lastPathComponent,
                          name, bundleIdentifier].compactMap { $0 }
        return candidates.contains { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    var displayVersion: String {
        switch (version, build) {
        case let (.some(version), .some(build)):
            "\(version) (\(build))"
        case let (.some(version), .none):
            version
        default:
            "Unknown"
        }
    }

    var formattedSize: String {
        guard let sizeInBytes else { return "Not inspected" }
        return FileSize.string(sizeInBytes)
    }
}
