import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class ShortcutNavigationTests: XCTestCase {
    private func app(_ name: String, _ path: String, _ identifier: String) -> InstalledApplication {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return .init(id: url, url: url, name: name, bundleIdentifier: identifier,
            version: nil, build: nil, minimumSystemVersion: nil, executableName: nil,
            packageType: nil, category: nil, isSystemApp: false, sizeInBytes: nil, canonicalPath: path)
    }

    func testExactUniqueNameOnly() throws {
        let one = app("Orchard", "/Applications/Orchard.app", "invalid.orchard")
        let two = app("Orchard Editor", "/Applications/Orchard Editor.app", "invalid.editor")
        let input = try XCTUnwrap(ShortcutNavigation(destination: .privacy, applicationName: " orchard "))
        XCTAssertEqual(input.uniqueApplication(in: [one,two]), one)
        XCTAssertEqual(input.section, .privacy)
        let ambiguous = app("Orchard", "/Applications/Other.app", "invalid.other")
        XCTAssertNil(input.uniqueApplication(in: [one,ambiguous]))
        XCTAssertNil(ShortcutNavigation(destination: .inspection, applicationName: "Orch")?.uniqueApplication(in: [one,two]))
        XCTAssertEqual(ShortcutNavigation(destination: .updateMonitor, applicationName: "invalid.editor")?.uniqueApplication(in: [one,two]),two)
    }

    func testNoArbitraryPathsOrControlCharacters() {
        for name in ["/tmp/Orchard.app", "../Orchard", "x\\y", "x\ny", "", String(repeating: "a", count: 257)] {
            XCTAssertNil(ShortcutNavigation(destination: .inspection, applicationName: name))
        }
        XCTAssertNil(ShortcutNavigation(destination: .download, applicationName: "Orchard"))
        XCTAssertNil(ShortcutNavigation(destination: .inspection)?.uniqueApplication(in: []))
        XCTAssertEqual(ShortcutNavigation(destination: .updateMonitor)?.section, .overview)
    }
    @MainActor
    func testOneUseIntentInboxTermsAndReplacement() throws {
        let inbox = AnatomyShortcutInbox()
        let first = try XCTUnwrap(ShortcutNavigation(destination: .privacy))
        let second = try XCTUnwrap(ShortcutNavigation(destination: .updateMonitor))
        XCTAssertFalse(inbox.submit(first, acceptedRevision: 0))
        XCTAssertNil(inbox.pending)
        XCTAssertTrue(inbox.submit(first, acceptedRevision: TermsAcceptance.revision))
        let stale=try XCTUnwrap(inbox.pending?.id)
        XCTAssertTrue(inbox.submit(second, acceptedRevision: TermsAcceptance.revision))
        let active=try XCTUnwrap(inbox.pending?.id)
        XCTAssertNil(inbox.take(id: stale, acceptedRevision: TermsAcceptance.revision))
        XCTAssertEqual(inbox.take(id: active, acceptedRevision: TermsAcceptance.revision),second)
        XCTAssertNil(inbox.take(id: active, acceptedRevision: TermsAcceptance.revision))
        XCTAssertTrue(inbox.submit(first, acceptedRevision: TermsAcceptance.revision))
        let revoked=try XCTUnwrap(inbox.pending?.id)
        XCTAssertNil(inbox.take(id: revoked, acceptedRevision: 0))
        XCTAssertNil(inbox.pending)
    }
}
