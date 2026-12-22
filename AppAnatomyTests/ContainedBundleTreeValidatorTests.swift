import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class ContainedBundleTreeValidatorTests: XCTestCase {
    func testRealContainedFrameworkLinksAndEscapeRefusal() throws {
        let fm = FileManager.default
        let box = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = box.appendingPathComponent("Demo.app")
        let versions = app.appendingPathComponent("Contents/Foo.framework/Versions")
        let actual = versions.appendingPathComponent("A")
        try fm.createDirectory(at: actual, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: box) }
        try Data([1,2,3]).write(to: actual.appendingPathComponent("Foo"))
        try fm.createSymbolicLink(atPath: versions.appendingPathComponent("Current").path,
                                  withDestinationPath: "A")
        try fm.createSymbolicLink(atPath: versions.deletingLastPathComponent().appendingPathComponent("Foo").path,
                                  withDestinationPath: "Versions/Current/Foo")
        let plan = try ContainedBundleTreeValidator.plan(at: app)
        XCTAssertEqual(plan.links.count, 2)
        XCTAssertTrue(plan.links.contains(where: { $0.resolvedTarget == "Demo.app/Contents/Foo.framework/Versions/A/Foo" }))
        try Data([1]).write(to: box.appendingPathComponent("outside"))
        try fm.createSymbolicLink(atPath: app.appendingPathComponent("Escape").path, withDestinationPath: "../outside")
        XCTAssertThrowsError(try ContainedBundleTreeValidator.plan(at: app))
    }

    func testLimitsAndNonDirectoryRoot() throws {
        let fm = FileManager.default
        let box = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = box.appendingPathComponent("Demo.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: box) }
        try Data(repeating: 1, count: 10).write(to: app.appendingPathComponent("bytes"))
        XCTAssertThrowsError(try ContainedBundleTreeValidator.plan(at: app, limits: .init(perFileBytes: 5)))
        XCTAssertThrowsError(try ContainedBundleTreeValidator.plan(at: app, limits: .init(entries: 1)))
        let symlink = box.appendingPathComponent("Other.app")
        try fm.createSymbolicLink(at: symlink, withDestinationURL: app)
        XCTAssertThrowsError(try ContainedBundleTreeValidator.plan(at: symlink))
    }
}
