import Foundation

/// Short-lived snapshots, bounded by both entry count and total tree nodes.
actor InspectionCache {
    static let shared = InspectionCache()
    private struct Entry {
        let report: AnatomyReport
        let storedAt: Date
        let modificationDate: Date?
        let nodes: Int
    }
    private var entries: [URL: Entry] = [:]
    private var order: [URL] = []
    private let maximumEntries: Int
    private let maximumNodes: Int
    private let lifetime: TimeInterval

    init(maximumEntries: Int = 3, maximumNodes: Int = 150_000, lifetime: TimeInterval = 120) {
        self.maximumEntries = maximumEntries
        self.maximumNodes = maximumNodes
        self.lifetime = lifetime
    }

    func report(at url: URL, now: Date = Date()) -> AnatomyReport? {
        guard let entry = entries[url] else { return nil }
        let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        guard now.timeIntervalSince(entry.storedAt) < lifetime, modified == entry.modificationDate else {
            remove(url); return nil
        }
        order.removeAll { $0 == url }; order.append(url)
        return entry.report
    }

    func insert(_ report: AnatomyReport, at url: URL, now: Date = Date()) {
        func count(_ node: AnatomyNode) -> Int { 1 + (node.children ?? []).reduce(0) { $0 + count($1) } }
        let nodes = count(report.root)
        remove(url)
        guard maximumEntries > 0, nodes <= maximumNodes else { return }
        entries[url] = Entry(report: report, storedAt: now, modificationDate: report.modificationDate, nodes: nodes)
        order.append(url)
        while order.count > maximumEntries || entries.values.reduce(0, { $0 + $1.nodes }) > maximumNodes {
            guard let oldest = order.first else { break }
            remove(oldest)
        }
    }

    func remove(_ url: URL) { entries[url] = nil; order.removeAll { $0 == url } }
    func clear() { entries.removeAll(); order.removeAll() }
}
