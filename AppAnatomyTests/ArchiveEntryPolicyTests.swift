import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class ArchiveEntryPolicyTests: XCTestCase {
    typealias P = ArchiveEntryPolicy
    private func file(_ path: String, _ bytes: UInt64 = 1) -> P.Entry {
        .init(path: path, kind: .regularFile, expandedBytes: bytes)
    }
    private func dir(_ path: String) -> P.Entry {
        .init(path: path, kind: .directory, expandedBytes: 0)
    }
    private func rejects(_ entries: [P.Entry], _ expected: P.Rejection, limits: P.Limits = .init(),
                         file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try P.plan(entries, limits: limits), file: file, line: line) {
            XCTAssertEqual($0 as? P.Rejection, expected, file: file, line: line)
        }
    }

    func testRealisticBundlePathAndImplicitDirectories() throws {
        let entries = [file("Example.app/Contents/MacOS/Example", 42),
                       dir("Example.app/Contents/"),
                       file("Example.app/Contents/Info.plist", 16)]
        let plan = try P.plan(entries)
        XCTAssertEqual(plan.expandedBytes, 58)
        XCTAssertEqual(plan.entries[1], dir("Example.app/Contents"))
    }

    func testTraversalAbsoluteMixedSeparatorAndControlRejected() {
        for path in ["../escape", "/absolute", "a/../b", "a/./b", "a//b",
                     "a\\..\\b", "C:/file", "abc\u{0}def", "a\nforged", "file/"] {
            rejects([file(path)], .unsafePath)
        }
    }

    func testDuplicateCaseUnicodeAndDirectoryAliasesRejected() {
        rejects([file("A"), file("A")], .duplicateOrAlias)
        rejects([file("Info.plist"), file("info.plist")], .duplicateOrAlias)
        rejects([file("café"), file("cafe\u{301}")], .duplicateOrAlias)
        rejects([file("App/one"), file("app/two")], .duplicateOrAlias)
        rejects([dir("Sub/"), dir("Sub")], .duplicateOrAlias)
    }

    func testFileCannotBeParentInEitherOrder() {
        rejects([file("App"), file("App/child")], .pathTypeConflict)
        rejects([file("App/child"), file("App")], .pathTypeConflict)
        rejects([dir("App"), file("App")], .pathTypeConflict)
    }

    func testLinksAndUnknownTypesRequireOtherPolicy() {
        rejects([.init(path: "App/Link", kind: .symbolicLink, expandedBytes: 3)], .unsupportedEntry)
        rejects([.init(path: "App/Device", kind: .unsupported, expandedBytes: 0)], .unsupportedEntry)
    }

    func testCountDepthAndExpandedByteLimits() {
        rejects([file("a"), file("b")], .tooManyEntries, limits: .init(entries: 1))
        rejects([file("a/b/c")], .tooManyNodes, limits: .init(nodes: 2))
        rejects([file("a/b/c")], .unsafePath, limits: .init(depth: 2))
        rejects([file("long")], .unsafePath, limits: .init(componentBytes: 3))
        rejects([file("a", 9)], .sizeLimit, limits: .init(perFileBytes: 8))
        rejects([file("a", 6), file("b", 6)], .sizeLimit, limits: .init(totalBytes: 10))
        rejects([file("a", UInt64.max), file("b")], .sizeLimit,
                limits: .init(perFileBytes: UInt64.max, totalBytes: UInt64.max))
        rejects([.init(path:"dir", kind:.directory, expandedBytes:1)], .sizeLimit)
    }
}
