import Foundation

/// Signature reports, kept for a short while and labelled as snapshots.
///
/// Verifying a large bundle is genuinely expensive — eight seconds for Xcode, because every
/// sealed resource in twenty gigabytes is hashed — and moving between sections and back should
/// not pay that twice. So results are reused, but only briefly and only under conditions that
/// can be checked cheaply.
///
/// The honest limit is stated rather than hidden: a bundle's own modification date does not
/// change when a file deep inside it is edited, which is exactly the case a signature check
/// exists to catch. An entry therefore expires on a timer as well as on the file's identity,
/// every report carries the moment it was taken, and Check Again clears the entry outright.
/// Nothing here decides anything; it only avoids repeating work a person just asked for.
actor CodeSignatureCache {
    static let shared = CodeSignatureCache()

    private struct Entry {
        let anatomy: CodeSignatureAnatomy
        let storedAt: Date
        let size: Int64
        let modified: Date?
    }

    private var entries: [URL: Entry] = [:]
    private var order: [URL] = []
    private let maximumEntries: Int
    private let lifetime: TimeInterval

    init(maximumEntries: Int = 8, lifetime: TimeInterval = 120) {
        self.maximumEntries = maximumEntries
        self.lifetime = lifetime
    }

    func report(at url: URL, now: Date = Date()) -> CodeSignatureAnatomy? {
        guard let entry = entries[url] else { return nil }
        let identity = identity(of: url)
        guard now.timeIntervalSince(entry.storedAt) < lifetime,
              identity.size == entry.size, identity.modified == entry.modified else {
            remove(url)
            return nil
        }
        order.removeAll { $0 == url }
        order.append(url)
        return entry.anatomy
    }

    func insert(_ anatomy: CodeSignatureAnatomy, at url: URL, now: Date = Date()) {
        guard maximumEntries > 0 else { return }
        let identity = identity(of: url)
        entries[url] = Entry(anatomy: anatomy, storedAt: now, size: identity.size, modified: identity.modified)
        order.removeAll { $0 == url }
        order.append(url)
        while order.count > maximumEntries, let oldest = order.first {
            entries[oldest] = nil
            order.removeFirst()
        }
    }

    func remove(_ url: URL) {
        entries[url] = nil
        order.removeAll { $0 == url }
    }

    func clear() {
        entries.removeAll()
        order.removeAll()
    }

    /// Read through `FileManager` rather than `URL.resourceValues`, because a `URL` caches what
    /// it was told the first time and would keep vouching for a file that has since changed.
    private func identity(of url: URL) -> (size: Int64, modified: Date?) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return ((attributes?[.size] as? NSNumber)?.int64Value ?? 0, attributes?[.modificationDate] as? Date)
    }
}
