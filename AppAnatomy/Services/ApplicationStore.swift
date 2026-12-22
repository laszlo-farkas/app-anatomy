import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class ApplicationStore {
    var applications: [InstalledApplication] = []
    var selection: InstalledApplication.ID?
    var searchText = ""
    var scanRevision = 0
    var isLoading = false
    private(set) var hasLoadedLibrary = false
    var isImporting = false
    var importError: String?
    var packageToInspect: URL?
    private(set) var downloads: [DownloadedPackageEntry] = []
    private(set) var downloadsPartial = false
    private(set) var loadingDownloads = false
    private var chosenDownloads: [URL: DownloadedPackageEntry] = [:]
    private var downloadRevision = UUID()
    private var downloadsFolder: URL?

    var filteredDownloads: [DownloadedPackageEntry] {
        let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return downloads.filter { term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) }
    }

    /// The folder is enumerated on demand; an archive is not opened until selected.
    func chooseDownloadsFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Folder for Download Inspection"
        panel.prompt = "Choose Folder"
        panel.directoryURL = downloadsFolder ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            self.downloadsFolder = url
            Task { await self.loadDownloads(folder: url) }
        }
    }

    var hasDownloadsFolder: Bool { downloadsFolder != nil }

    func refreshDownloads() {
        guard let folder = downloadsFolder else { chooseDownloadsFolder(); return }
        Task { await loadDownloads(folder: folder) }
    }

    func loadDownloads(folder: URL) async {
        let revision = UUID()
        downloadRevision = revision
        loadingDownloads = true
        defer { if downloadRevision == revision { loadingDownloads = false } }
        let worker = Task.detached(priority: .utility) { try DownloadedPackageInventory.read(folder: folder) }
        do {
            let listing = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, downloadRevision == revision else { return }
            var entries = Dictionary(uniqueKeysWithValues: listing.entries.map { ($0.id, $0) })
            for (url, entry) in chosenDownloads where entries[url] == nil { entries[url] = entry }
            downloads = entries.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            downloadsPartial = listing.partial
        } catch is CancellationError {} catch {
            guard downloadRevision == revision else { return }
            downloads = chosenDownloads.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            downloadsPartial = true
        }
    }

    func inspectDownload(_ url: URL) {
        guard let entry = DownloadedPackageEntry.read(url) else {
            importError = "Choose a regular ZIP, DMG or PKG file."
            return
        }
        chosenDownloads[entry.id] = entry
        downloads.removeAll { $0.id == entry.id }
        downloads.append(entry)
        downloads.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        selection = nil
        searchText = ""
        pendingComparison = nil
        anatomyFocus = nil
        preferredSection = nil
        scope = .downloads
        packageToInspect = entry.id
    }
    var discoveryIssues: [String] = []
    var scope: ApplicationScope = .all
    var sort: ApplicationSort = .name
    var recent: [URL] = []
    var watchlist: Set<URL> = []
    var includeSystem = true { didSet { defaults.set(includeSystem, forKey: "includeSystem") } }
    var appearance = "System" { didSet { defaults.set(appearance, forKey: "appearance") } }

    /// Canonical bundle paths of everything running right now, kept current by the system's
    /// own launch and terminate notifications rather than by polling.
    private(set) var runningApplicationPaths: Set<String> = []

    @ObservationIgnored private let defaults: UserDefaults
    /// Held only to avoid registering twice. They are never removed: the store lives for the
    /// lifetime of the application, and a nonisolated `deinit` cannot touch them under strict
    /// concurrency. The blocks hold the store weakly, so nothing is kept alive by them.
    @ObservationIgnored private var runningObservers: [NSObjectProtocol] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        includeSystem = defaults.object(forKey: "includeSystem") as? Bool ?? true
        appearance = defaults.string(forKey: "appearance") ?? "System"
        recent = (defaults.stringArray(forKey: "recentApplications") ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
        watchlist = Set((defaults.stringArray(forKey: "watchlist") ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) })
    }

    /// Begins tracking which applications are running. Safe to call more than once.
    func observeRunningApplications() {
        guard runningObservers.isEmpty else { return }
        refreshRunningApplications()
        let centre = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            let isLaunch = name == NSWorkspace.didLaunchApplicationNotification
            runningObservers.append(centre.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                // The notification names the application it is about. Re-reading the whole
                // list instead would miss a termination: the departing app is still in
                // `runningApplications` at the moment the notification arrives.
                let path = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .bundleURL?.canonicalPath
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard let path else { self.refreshRunningApplications(); return }
                    if isLaunch { self.runningApplicationPaths.insert(path) }
                    else { self.runningApplicationPaths.remove(path) }
                }
            })
        }
    }

    private func refreshRunningApplications() {
        runningApplicationPaths = Set(
            NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.canonicalPath }
        )
    }

    var categories: [String] { Array(Set(applications.compactMap(\.category).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })).sorted() }

    /// Sidebar counts describe the discovered library, independent of the current search.
    ///
    /// The System Apps and User Apps counts always sum to the Applications count, so the
    /// numbers stay consistent even while the Show System Apps setting hides rows.
    func count(for scope: ApplicationScope) -> Int {
        switch scope {
        case .all: applications.count
        case .system: applications.count(where: \.isSystemApp)
        case .user: applications.count { !$0.isSystemApp }
        case .recent: recent.count { url in applications.contains { $0.id == url } }
        case .watchlist: watchlist.count { url in applications.contains { $0.id == url } }
        case .running: applications.count { runningApplicationPaths.contains($0.canonicalPath) }
        case .uninstall: applications.count
        case .downloads: downloads.count
        case .category(let category): applications.count { $0.category == category }
        }
    }

    /// The section the detail view should open with, set by a sidebar destination.
    var preferredSection: InspectionSection?

    /// An application-level comparison the toolbar asked for, cleared once the pane that owns it
    /// has started it.
    ///
    /// The same one-shot shape as `anatomyFocus`, and for the same reason: the toolbar knows a
    /// reader wants to compare builds, and the pane that already implements that comparison is
    /// the one that should run it.
    var pendingComparison: ComparisonRequest?

    /// A request from one pane to show something in the Anatomy, cleared once honoured.
    ///
    /// Routed through the store rather than passed between views because the panes that ask do
    /// not know each other, and should not have to: the entitlements pane asking to see who
    /// shares a group is a request about the application, not about the anatomy view.
    var anatomyFocus: AnatomyFocusRequest?

    /// Sends the reader to the Anatomy, focused on one thing.
    func showInAnatomy(_ request: AnatomyFocusRequest) {
        anatomyFocus = request
        preferredSection = .anatomy
    }

    /// Every other discovered application, as the identities shared-component detection
    /// needs. Nothing is read from disk here: it is what the library scan already knows.
    func otherApplicationIdentities(excluding application: InstalledApplication)
        -> [ApplicationIdentity.InstalledApplicationIdentity] {
        applications.filter { $0.id != application.id }
            .map { .init(identifier: $0.bundleIdentifier, name: $0.name) }
    }

    func recordInspection(_ url: URL) {
        recent.removeAll { $0 == url }; recent.insert(url, at: 0)
        recent = Array(recent.prefix(30))
        defaults.set(recent.map(\.path), forKey: "recentApplications")
    }

    func toggleWatchlist(_ url: URL) {
        if watchlist.contains(url) { watchlist.remove(url) } else { watchlist.insert(url) }
        defaults.set(watchlist.map(\.path).sorted(), forKey: "watchlist")
    }

    func clearHistory() {
        recent = []
        defaults.removeObject(forKey: "recentApplications")
    }

    private let scanner = ApplicationScanner()
    private var imported: [URL: InstalledApplication] = [:]

    var filteredApplications: [InstalledApplication] {
        ApplicationFilter.apply(applications, scope: scope, search: searchText, sort: sort,
                                includeSystem: includeSystem, recent: recent, watchlist: watchlist,
                                running: runningApplicationPaths)
    }

    var selectedApplication: InstalledApplication? {
        scope == .downloads ? nil : applications.first { $0.id == selection }
    }

    func loadLibraryIfNeeded(roots: [URL] = ApplicationScanner.defaultRoots) async {
        guard !hasLoadedLibrary else { return }
        await reload(roots: roots)
    }

    func showAllApplications() {
        searchText = ""
        scope = .all
        includeSystem = true
    }

    func reload(roots: [URL] = ApplicationScanner.defaultRoots) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await scanner.scan(roots: roots)
            try Task.checkCancellation()
            await InspectionCache.shared.clear()
            scanRevision += 1
            discoveryIssues = result.issues
            let savedPaths = Set(defaults.stringArray(forKey: "importedApplications") ?? []).union(imported.keys.map(\.path))
            for path in savedPaths {
                let url = URL(fileURLWithPath: path, isDirectory: true)
                do {
                    let app = try await scanner.application(at: url)
                    imported[app.id] = app
                } catch is CancellationError { throw CancellationError() }
                catch {
                    imported = imported.filter { $0.key.path != path }
                    discoveryIssues.append("\(url.lastPathComponent): imported app is unavailable. \(error.localizedDescription)")
                }
            }
            defaults.set(imported.keys.map(\.path).sorted(), forKey: "importedApplications")
            try Task.checkCancellation()
            // Imports survive rescans, including imports completed while discovery was running.
            var merged = Dictionary(uniqueKeysWithValues: result.applications.map { ($0.id, $0) })
            for (id, app) in imported where merged[id] == nil { merged[id] = app }
            applications = merged.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            hasLoadedLibrary = true
            if !applications.contains(where: { $0.id == selection }) { selection = nil }
        } catch is CancellationError {} catch { discoveryIssues = [error.localizedDescription] }
    }

    func importApplications(_ urls: [URL]) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        var failures: [String] = []
        var firstImported: URL?
        for url in urls {
            do {
                let app = try await scanner.application(at: url)
                try Task.checkCancellation()
                imported[app.id] = app
                applications.removeAll { $0.id == app.id }
                applications.append(app)
                if firstImported == nil { firstImported = app.id }
            } catch is CancellationError { return }
            catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        applications.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if let firstImported {
            searchText = ""; scope = .all; selection = firstImported
            if applications.first(where: { $0.id == firstImported })?.isSystemApp == true { includeSystem = true }
        }
        defaults.set(imported.keys.map(\.path).sorted(), forKey: "importedApplications")
        if !failures.isEmpty { importError = failures.joined(separator: "\n") }
    }

    func choosePackage() {
        let panel = NSOpenPanel()
        panel.title = "Inspect Download Before Installation"
        panel.prompt = "Inspect"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        panel.allowedContentTypes = ["zip", "pkg", "mpkg", "dmg"].compactMap { UTType(filenameExtension: $0) }
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            self.inspectDownload(url)
        }
    }

    func chooseApplications() {
        let panel = NSOpenPanel()
        panel.title = "Inspect Bundles"
        panel.prompt = "Inspect"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        // Not applications alone: a framework, service, extension or plug-in is a bundle with
        // its own identity and is worth inspecting on its own terms.
        panel.allowedContentTypes = [.applicationBundle, .framework, .bundle, .pluginBundle,
                                     .unixExecutable, .package, .directory]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { await self.importApplications(urls) }
        }
    }
}
