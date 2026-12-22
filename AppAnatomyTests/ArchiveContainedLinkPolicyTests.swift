import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class ArchiveContainedLinkPolicyTests: XCTestCase {
    typealias P = ArchiveContainedLinkPolicy
    private func file(_ path: String) -> P.Entry {
        .init(.init(path: path, kind: .regularFile, expandedBytes: 1))
    }
    private func link(_ path: String, _ target: String) -> P.Entry {
        .init(.init(path: path, kind: .symbolicLink, expandedBytes: UInt64(target.utf8.count)), target: target)
    }

    func testRealFrameworkChainAndCodeResources() throws {
        let base = "App.app/Contents/Frameworks/Foo.framework/"
        let plan = try P.plan([
            file(base+"Versions/A/Foo"),
            file(base+"Versions/A/Resources/Info.plist"),
            link(base+"Versions/Current", "A"),
            link(base+"Foo", "Versions/Current/Foo"),
            link(base+"Resources", "Versions/Current/Resources"),
            file("App.app/Contents/_CodeSignature/CodeResources"),
            link("App.app/Contents/CodeResources", "_CodeSignature/CodeResources")
        ])
        XCTAssertEqual(plan.links.map(\.resolvedTarget), [
            base+"Versions/A", base+"Versions/A/Foo", base+"Versions/A/Resources",
            "App.app/Contents/_CodeSignature/CodeResources"
        ])
    }

    func testLinksCannotEscapeAppEvenIfDestinationExists() {
        for target in ["../../Other.app/Payload", "/tmp/file", "../../App.app/Contents/file",
                       "..\\Payload", "../.."] {
            XCTAssertThrowsError(try P.plan([file("Other.app/Payload"),
               file("App.app/Contents/file"), link("App.app/Contents/Link", target)]))
        }
    }

    func testCyclesMissingTargetsAndFileAsDirectory() {
        XCTAssertThrowsError(try P.plan([link("App.app/A","A")]))
        XCTAssertThrowsError(try P.plan([link("App.app/A","B"), link("App.app/B","A")]))
        XCTAssertThrowsError(try P.plan([link("App.app/A","Missing")]))
        XCTAssertThrowsError(try P.plan([file("App.app/Plain"), link("App.app/A","Plain/..")]))
    }

    func testDirectoryAliasCyclesAreRejected() {
        XCTAssertThrowsError(try P.plan([file("App.app/A/file"), link("App.app/A/Link",".")]))
        XCTAssertThrowsError(try P.plan([file("App.app/A/file"), file("App.app/B/file"),
                                           link("App.app/A/Link","../B"), link("App.app/B/Link","../A")]))
    }

    func testLinkCannotBecomeExtractionParent() {
        let entries = [file("App.app/Real/file"), link("App.app/Link","Real"), file("App.app/Link/overwrite")]
        XCTAssertThrowsError(try P.plan(entries))
        XCTAssertThrowsError(try P.plan(Array(entries.reversed())))
    }

    func testResolveBeforeDotDotAndRejectUnsignedTargetAlias() throws {
        let entries = [file("App.app/Contents/Sub/Deep/file"), file("App.app/Contents/Sub/target"),
                       link("App.app/Contents/Link","Sub/Deep"),
                       link("App.app/Contents/Other","Link/../target")]
        XCTAssertEqual(try P.plan(entries).links.last?.resolvedTarget, "App.app/Contents/Sub/target")
        XCTAssertThrowsError(try P.plan([file("App.app/café"),link("App.app/Link","cafe\u{301}")]))
        XCTAssertThrowsError(try P.plan([file("not-app/file"),link("not-app/link","file")]))
    }

    func testRawLinkByteCountMustMatchArchiveMetadata() {
        let wrong = P.Entry(.init(path:"App.app/Link", kind:.symbolicLink, expandedBytes: 1),target:"Real")
        XCTAssertThrowsError(try P.plan([file("App.app/Real"),wrong]))
    }
}
