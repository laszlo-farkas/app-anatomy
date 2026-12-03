import Foundation

/// Parsed binaries, kept for as long as the file behind them has not changed.
///
/// Moving between the components of a bundle re-asks for the same few binaries, and a large
/// framework costs real work to parse. Identity is the file's size and modification date rather
/// than its path alone: a binary that changed on disk is a different binary, and the stale answer
/// is dropped instead of shown.
actor MachOCache {
    static let shared = MachOCache()

    private struct Entry {
        let binary: MachOBinary
        let size: Int64
        let modified: Date?
    }

    private var entries: [URL: Entry] = [:]
    private var order: [URL] = []
    private let maximumEntries: Int

    init(maximumEntries: Int = 24) {
        self.maximumEntries = maximumEntries
    }

    /// The analysis for a file, parsed on the first ask and reused while the file stands still.
    ///
    /// Identity is read through `FileManager` rather than `URL.resourceValues`, because a `URL`
    /// caches what it was told the first time and would keep vouching for a file that has since
    /// been replaced — which is exactly the case this cache has to notice.
    func details(at url: URL) throws -> MachOBinary {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let modified = attributes?[.modificationDate] as? Date
        if let entry = entries[url], entry.size == size, entry.modified == modified {
            order.removeAll { $0 == url }
            order.append(url)
            return entry.binary
        }
        let binary = try MachOInspector.details(at: url)
        entries[url] = Entry(binary: binary, size: size, modified: modified)
        order.removeAll { $0 == url }
        order.append(url)
        while order.count > maximumEntries, let oldest = order.first {
            entries[oldest] = nil
            order.removeFirst()
        }
        return binary
    }

    func clear() {
        entries.removeAll()
        order.removeAll()
    }
}
