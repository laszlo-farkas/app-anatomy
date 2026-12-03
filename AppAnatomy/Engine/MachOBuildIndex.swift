import Foundation
import Synchronization

/// Recognising a copy of one of an application's own binaries, wherever it turns up.
///
/// An updater or a helper is often *copied* out of a bundle into Application Support or Caches
/// and left there. Name matching cannot see it: `Application Support/Google/GoogleUpdater`
/// carries no identifier of Google Chrome and no resemblance to its name, yet the thirteen
/// binaries inside it are the same builds Chrome ships. A Mach-O's `LC_UUID` identifies the exact
/// build it came from, so a match is a fact about two files rather than a resemblance between two
/// names, and it is the only thing that connects them.
///
/// It is strong evidence, never decisive: two applications bundling the same release of a shared
/// component — Sparkle's updater, say — ship an identical build, so a match shows where the copy
/// came from, not that this application put it there.
///
/// The work is done lazily and in the cheap order. The application's binaries are supplied by the
/// bundle inspection that already ran, and one is opened only when a file of the same *name* has
/// turned up outside the bundle. Outside, only plausible files are opened: a Mach-O is executable
/// or carries a library extension, which the directory enumeration already knows, so a cache of a
/// quarter of a million ordinary files costs an enumeration rather than that many file opens.
/// A reference type because it carries a lock: the recogniser is handed to the scanner and used
/// from one task, but the cache it fills in as it goes has to be safe to share.
final class MachOBuildIndex: Sendable {
    struct Match: Sendable, Equatable {
        /// The file found outside the bundle.
        let copy: String
        /// The binary inside the application it was built from.
        let original: String
        let path: String
    }

    private struct State {
        /// Build UUID to the name of the application binary carrying it.
        var builds: [String: String] = [:]
        /// Names already looked up, so a miss is not looked up again.
        var read: Set<String> = []
        /// Files examined across every folder this recogniser has been asked about.
        var examined = 0
        var isPartial = false
    }

    /// The application's own binaries, by file name.
    private let byName: [String: [URL]]
    private let state = Mutex(State())
    private let maximumParsesPerName: Int
    /// A ceiling across the whole scan, not per folder: an application whose vendor name matches
    /// many folders must not turn one uninstall scan into a walk of the home library.
    private let maximumTotalFiles: Int

    /// Whether a ceiling stopped a search, so an absent match is not read as an absence.
    var isPartial: Bool { state.withLock { $0.isPartial } }
    var isEmpty: Bool { byName.isEmpty }

    /// - Parameter binaries: the Mach-O components the bundle inspection already found.
    init(binaries: [URL], maximumParsesPerName: Int = 8, maximumTotalFiles: Int = 40_000) {
        self.byName = Dictionary(grouping: binaries) { $0.lastPathComponent }
        self.maximumParsesPerName = maximumParsesPerName
        self.maximumTotalFiles = maximumTotalFiles
    }

    /// The first file at or under `url` that is the same build as one of the application's own.
    func match(at url: URL, maximumFiles: Int = 20_000, maximumBinaries: Int = 200) -> Match? {
        guard !byName.isEmpty else { return nil }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
        if values?.isRegularFile == true { return match(file: url) }

        let keys: [URLResourceKey] = [.isRegularFileKey, .isExecutableKey]
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys,
                                                    options: [.skipsHiddenFiles])
        var files = 0
        var opened = 0
        while let candidate = walker?.nextObject() as? URL {
            files += 1
            if files > maximumFiles || opened > maximumBinaries || overBudget(files) {
                state.withLock { $0.isPartial = true }
                return nil
            }
            guard let values = try? candidate.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  byName[candidate.lastPathComponent] != nil || values.isExecutable == true
                      || Self.libraryExtensions.contains(candidate.pathExtension.lowercased())
            else { continue }
            opened += 1
            if let found = match(file: candidate) { return found }
        }
        return nil
    }

    /// Charges the files examined against the ceiling for the whole scan.
    private func overBudget(_ files: Int) -> Bool {
        guard files % 256 == 0 else { return false }
        return state.withLock { state in
            state.examined += 256
            return state.examined > maximumTotalFiles
        }
    }

    private func match(file url: URL) -> Match? {
        guard let header = try? MachOInspector.header(at: url), !header.architectures.isEmpty,
              !header.isStaticArchive, let binary = try? MachOInspector.details(at: url) else { return nil }
        let uuids = binary.slices.compactMap(\.build.uuid)
        guard !uuids.isEmpty else { return nil }
        read(url.lastPathComponent)
        return state.withLock { state in
            for uuid in uuids {
                guard let original = state.builds[uuid] else { continue }
                return Match(copy: url.lastPathComponent, original: original, path: url.path)
            }
            return nil
        }
    }

    /// Opens the application's own binaries of one name, once.
    private func read(_ name: String) {
        let pending: [URL] = state.withLock { state in
            guard !state.read.contains(name) else { return [] }
            state.read.insert(name)
            return Array((byName[name] ?? []).prefix(maximumParsesPerName))
        }
        guard !pending.isEmpty else { return }
        var found: [String: String] = [:]
        for url in pending {
            guard let binary = try? MachOInspector.details(at: url) else { continue }
            for slice in binary.slices {
                guard let uuid = slice.build.uuid else { continue }
                found[uuid] = url.lastPathComponent
            }
        }
        state.withLock { state in
            for (uuid, name) in found { state.builds[uuid] = name }
        }
    }

    /// Extensions a Mach-O can carry without the executable bit.
    private static let libraryExtensions: Set<String> = ["dylib", "so", "bundle", "framework", "a"]
}
