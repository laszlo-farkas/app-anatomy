#if !canImport(AnatomyCore)
import Foundation
import XCTest
@testable import App_Anatomy

@MainActor
final class ApplicationStoreTests: XCTestCase {
    func testInitialImportDoesNotSkipLibraryDiscoveryAndFiltersCanBeReset() async throws {
        let suite = "test.AppAnatomy.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let imported = root.appendingPathComponent("Imported.app")
        let library = root.appendingPathComponent("Library")
        let discovered = library.appendingPathComponent("Discovered.app")
        for url in [imported, discovered] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let store = ApplicationStore(defaults: defaults)
        await store.importApplications([imported])
        XCTAssertFalse(store.hasLoadedLibrary)
        await store.loadLibraryIfNeeded(roots: [library])
        XCTAssertTrue(store.hasLoadedLibrary)
        XCTAssertEqual(store.applications.count, 2)
        store.searchText = "Imported"
        XCTAssertEqual(store.filteredApplications.count, 1)
        store.scope = .watchlist
        store.includeSystem = false
        store.showAllApplications()
        XCTAssertEqual(store.filteredApplications.count, 2)
        XCTAssertEqual(store.scope, .all)
        XCTAssertTrue(store.includeSystem)
    }

    func testImportsRefreshAndPersistWithoutDuplicates() async throws {
        let suite = "test.AppAnatomy.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = root.appendingPathComponent("Example.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ApplicationStore(defaults: defaults)
        await store.importApplications([app, app])
        XCTAssertEqual(store.applications.count, 1)
        XCTAssertEqual(store.selectedApplication?.name, "Example")
        let plist = app.appendingPathComponent("Contents/Info.plist")
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleDisplayName": "Changed"], format: .xml, options: 0).write(to: plist)
        await store.reload(roots: [])
        XCTAssertEqual(store.applications.first?.name, "Changed")
        let restored = ApplicationStore(defaults: defaults)
        await restored.reload(roots: [])
        XCTAssertEqual(restored.applications.count, 1)
        try FileManager.default.removeItem(at: app)
        await store.reload(roots: [])
        XCTAssertTrue(store.applications.isEmpty)
        XCTAssertNil(store.selection)
        XCTAssertFalse(store.discoveryIssues.isEmpty)
    }

    func testCollectionsAndMixedImportFeedback() async throws {
        let suite = "test.AppAnatomy.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = root.appendingPathComponent("Valid.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ApplicationStore(defaults: defaults)
        await store.importApplications([root, app])
        XCTAssertNotNil(store.importError)
        XCTAssertEqual(store.applications.count, 1)
        let id = store.applications[0].id
        store.toggleWatchlist(id)
        store.recordInspection(id)
        store.recordInspection(id)
        store.scope = .watchlist
        XCTAssertEqual(store.filteredApplications.count, 1)
        XCTAssertEqual(store.recent.count, 1)
        let restored = ApplicationStore(defaults: defaults)
        XCTAssertTrue(restored.watchlist.contains(id))
        XCTAssertEqual(restored.recent, [id])
        store.clearHistory()
        XCTAssertTrue(store.recent.isEmpty)
    }
}
#endif
