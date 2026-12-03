import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class TermsAcceptanceTests: XCTestCase {
    func testFreshInstallCannotUseTheApp() {
        XCTAssertFalse(TermsAcceptance.permitsUse(acceptedRevision: 0))
    }

    func testOnlyCurrentRevisionGrantsAccess() {
        XCTAssertTrue(TermsAcceptance.permitsUse(acceptedRevision: TermsAcceptance.revision))
        XCTAssertFalse(TermsAcceptance.permitsUse(acceptedRevision: TermsAcceptance.revision - 1))
        XCTAssertFalse(TermsAcceptance.permitsUse(acceptedRevision: TermsAcceptance.revision + 1))
    }
}
