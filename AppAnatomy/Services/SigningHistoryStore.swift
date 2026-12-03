import Foundation
import Observation

/// What this Mac has seen each application signed with, kept between launches.
///
/// Local UserDefaults data and nothing else: no account, no upload, no fetch. History exists
/// only for applications the reader has actually inspected here, which is why an empty history
/// says "one sighting" rather than implying the app has only ever been signed one way.
///
/// The record is small on purpose — identity, version, hash, date — so that keeping twenty
/// sightings of every inspected application costs a few kilobytes and never a scan.
@MainActor
@Observable
final class SigningHistoryStore {
    static let shared = SigningHistoryStore()

    private let defaults: UserDefaults
    private let key = "signingHistory"
    private let limitPerApplication: Int
    private(set) var entries: [SigningHistoryEntry] = []

    init(defaults: UserDefaults = .standard, limitPerApplication: Int = 20) {
        self.defaults = defaults
        self.limitPerApplication = limitPerApplication
        entries = load()
    }

    /// Records one report, and returns the history for the application it belongs to.
    ///
    /// A report that establishes no identifier is not recorded: filing sightings under an empty
    /// key would put unrelated software in one another's history.
    @discardableResult
    func record(_ anatomy: CodeSignatureAnatomy, now: Date = Date()) -> [SigningHistoryEntry] {
        guard let entry = SigningHistoryEntry(anatomy, now: now) else { return [] }
        entries = SigningHistory.recording(entry, in: entries, limitPerApplication: limitPerApplication)
        save()
        return history(for: entry.bundleIdentifier)
    }

    func history(for bundleIdentifier: String?) -> [SigningHistoryEntry] {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return [] }
        return entries.filter { $0.bundleIdentifier == bundleIdentifier }
            .sorted { $0.firstSeen < $1.firstSeen }
    }

    func history(for anatomy: CodeSignatureAnatomy) -> [SigningHistoryEntry] {
        history(for: anatomy.bundleIdentifier ?? anatomy.signingIdentifier)
    }

    func clear() {
        entries = []
        defaults.removeObject(forKey: key)
    }

    private func load() -> [SigningHistoryEntry] {
        guard let data = defaults.data(forKey: key) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // A record written by an older build that no longer decodes is dropped rather than
        // crashing the section; history is a convenience, never the source of a verdict.
        return (try? decoder.decode([SigningHistoryEntry].self, from: data)) ?? []
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        defaults.set(data, forKey: key)
    }
}
