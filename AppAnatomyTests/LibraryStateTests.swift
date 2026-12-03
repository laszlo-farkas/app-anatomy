import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class LibraryStateTests: XCTestCase, @unchecked Sendable {
    private func app(_ name: String, system: Bool = false) -> InstalledApplication {
        let url = URL(fileURLWithPath: "/fixtures/\(name).app")
        return InstalledApplication(id: url, url: url, name: name, bundleIdentifier: "test.\(name)", version: nil, build: nil,
            minimumSystemVersion: nil, executableName: nil, packageType: "APPL", category: "public.app-category.utilities",
            isSystemApp: system, sizeInBytes: nil, canonicalPath: url.path)
    }
    func testScopeSearchAndRecentOrdering() {
        let alpha = app("Alpha"), beta = app("Beta", system: true)
        func filter(_ scope: ApplicationScope, _ search: String = "", _ system: Bool = true) -> [String] {
            ApplicationFilter.apply([beta, alpha], scope: scope, search: search, sort: .name, includeSystem: system,
                                    recent: [beta.id, alpha.id], watchlist: [alpha.id]).map(\.name)
        }
        XCTAssertEqual(filter(.all), ["Alpha", "Beta"])
        XCTAssertEqual(filter(.recent), ["Beta", "Alpha"])
        XCTAssertEqual(filter(.watchlist), ["Alpha"])
        XCTAssertEqual(filter(.system), ["Beta"])
        XCTAssertEqual(filter(.user), ["Alpha"])
        XCTAssertEqual(filter(.all, "TEST.bETA"), ["Beta"])
        XCTAssertEqual(filter(.all, "", false), ["Alpha"])
        XCTAssertEqual(filter(.category("missing")), [])
    }
    func testCacheEvictionExpiryAndExplicitInvalidation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let report = try AnatomyEngine().inspect(at: directory)
        let cache = InspectionCache(maximumEntries: 1, lifetime: 5)
        let now = Date()
        await cache.insert(report, at: directory, now: now)
        let initial = await cache.report(at: directory, now: now)
        XCTAssertNotNil(initial)
        let expired = await cache.report(at: directory, now: now.addingTimeInterval(6))
        XCTAssertNil(expired)
        await cache.insert(report, at: directory, now: now)
        await cache.remove(directory)
        let removed = await cache.report(at: directory, now: now)
        XCTAssertNil(removed)
        await cache.insert(report, at: directory, now: now)
        await cache.insert(report, at: directory.appendingPathComponent("other"), now: now)
        let evicted = await cache.report(at: directory, now: now)
        XCTAssertNil(evicted)
        let tiny = InspectionCache(maximumNodes: 0)
        await tiny.insert(report, at: directory)
        let overBudget = await tiny.report(at: directory)
        XCTAssertNil(overBudget)
    }

    /// The running collection matches on the resolved path, which is what the system reports.
    func testRunningScopeMatchesOnCanonicalPath() {
        let running = app("Running"), idle = app("Idle")
        let filtered = ApplicationFilter.apply(
            [running, idle], scope: .running, search: "", sort: .name,
            includeSystem: true, recent: [], watchlist: [],
            running: [running.canonicalPath]
        )
        XCTAssertEqual(filtered.map(\.name), ["Running"])

        // With nothing running the collection is empty rather than showing everything.
        XCTAssertTrue(ApplicationFilter.apply(
            [running, idle], scope: .running, search: "", sort: .name,
            includeSystem: true, recent: [], watchlist: [], running: []
        ).isEmpty)
    }
}
