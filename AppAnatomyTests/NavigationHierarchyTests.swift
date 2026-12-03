import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The frozen information architecture, held to its contract.
///
/// These are the promises `product-audit/navigation-redesign/FINAL_IA.md` makes to a reader:
/// which places exist, what they are called, what each one promises, where each sits, and which
/// key reaches it. A change that breaks one of them is a change to the product, not a refactor.
final class NavigationHierarchyTests: XCTestCase {
    // MARK: The hierarchy

    func testTheNavigationIsExactlyTheFrozenOrder() {
        XCTAssertEqual(InspectionSection.navigable, [
            .summary, .anatomy,
            .security, .entitlements, .privacy,
            .contents, .components, .overview,
            .live, .openFiles, .network,
        ])
    }

    /// Everything reads except one, and that one is not in the list a reader navigates.
    func testUninstallIsAnActionRatherThanADestination() {
        XCTAssertFalse(InspectionSection.navigable.contains(.uninstall))
        XCTAssertNil(InspectionSection.uninstall.group)
        XCTAssertNil(InspectionSection.uninstall.shortcut)
        XCTAssertEqual(InspectionSection(.uninstall), .uninstall,
                       "The destination still has to resolve to something.")
    }

    func testTheTwoWholeApplicationSurfacesAreOutsideEveryGroup() {
        XCTAssertEqual(InspectionSection.wholeApplication, [.summary, .anatomy])
        for section in InspectionSection.wholeApplication {
            XCTAssertNil(section.group, "\(section.rawValue) belongs to a group.")
        }
    }

    func testEveryGroupHoldsExactlyTheSectionsFrozenForIt() {
        XCTAssertEqual(SectionGroup.identityAndCapabilities.sections,
                       [.security, .entitlements, .privacy])
        XCTAssertEqual(SectionGroup.makeUp.sections, [.contents, .components, .overview])
        XCTAssertEqual(SectionGroup.activity.sections, [.live, .openFiles, .network])
    }

    func testEverySectionIsEitherWholeApplicationOrInOneGroupOrTheAction() {
        for section in InspectionSection.allCases where section != .uninstall {
            let groups = SectionGroup.allCases.filter { $0.sections.contains(section) }
            if InspectionSection.wholeApplication.contains(section) {
                XCTAssertTrue(groups.isEmpty, "\(section.rawValue) is both a surface and grouped.")
            } else {
                XCTAssertEqual(groups.count, 1, "\(section.rawValue) is in \(groups.count) groups.")
                XCTAssertEqual(groups.first, section.group)
            }
        }
    }

    // MARK: The words

    func testTheVisibleNamesAreTheFrozenOnes() {
        XCTAssertEqual(InspectionSection.summary.rawValue, "Overview")
        XCTAssertEqual(InspectionSection.anatomy.rawValue, "Relationships")
        XCTAssertEqual(InspectionSection.security.rawValue, "Signature")
        XCTAssertEqual(InspectionSection.entitlements.rawValue, "Entitlements")
        XCTAssertEqual(InspectionSection.privacy.rawValue, "Privacy")
        XCTAssertEqual(InspectionSection.contents.rawValue, "Contents")
        XCTAssertEqual(InspectionSection.components.rawValue, "Components")
        XCTAssertEqual(InspectionSection.overview.rawValue, "Bundle Details")
        XCTAssertEqual(InspectionSection.live.rawValue, "Processes")
        XCTAssertEqual(InspectionSection.openFiles.rawValue, "Open Files")
        XCTAssertEqual(InspectionSection.network.rawValue, "Network")
    }

    func testTheGroupNamesCarryNoVerdict() {
        XCTAssertEqual(SectionGroup.allCases.map(\.rawValue),
                       ["Identity & Capabilities", "Make-up", "Activity"])
        let vocabulary = (SectionGroup.allCases.map(\.rawValue)
            + InspectionSection.allCases.map(\.rawValue)
            + InspectionSection.allCases.map(\.promise)).joined(separator: " ").lowercased()
        for verdict in ["trust", "safe", "unsafe", "risk", "secure", "score", "healthy"] {
            XCTAssertFalse(vocabulary.contains(verdict),
                           "The navigation says “\(verdict)”, which is a judgement.")
        }
    }

    /// "Files" is three different things in this product, so no destination may be called it.
    func testNoDestinationIsCalledFiles() {
        for section in InspectionSection.navigable {
            XCTAssertNotEqual(section.rawValue, "Files")
        }
        XCTAssertEqual(InspectionSection.openFiles.rawValue, "Open Files")
        XCTAssertEqual(InspectionSection.contents.rawValue, "Contents")
    }

    func testTheOldImplementationVocabularyIsGoneFromTheNavigation() {
        let names = InspectionSection.navigable.map(\.rawValue)
        for gone in ["Anatomy", "Security", "Live", "Bundle", "Files"] {
            XCTAssertFalse(names.contains(gone), "“\(gone)” is still a destination name.")
        }
    }

    func testEverySectionPromisesSomethingAndNoTwoPromiseTheSame() {
        let promises = InspectionSection.allCases.map(\.promise)
        XCTAssertEqual(Set(promises).count, promises.count, "Two sections make the same promise.")
        for section in InspectionSection.allCases {
            XCTAssertFalse(section.promise.isEmpty)
            XCTAssertLessThanOrEqual(section.promise.count, 34,
                                     "“\(section.promise)” is a paragraph, not a row.")
        }
    }

    /// The boundary the product cannot cross: it reads declarations, not grants.
    func testPrivacyPromisesDeclarationsRatherThanPermissions() {
        XCTAssertEqual(InspectionSection.privacy.promise, "Declared, not granted")
        XCTAssertEqual(InspectionSection.entitlements.promise, "What the signature allows")
        for section in InspectionSection.allCases {
            let promise = section.promise.lowercased()
            XCTAssertFalse(promise.contains("granted by") || promise.contains("permission"),
                           "“\(section.promise)” implies macOS grants can be read.")
        }
    }

    // MARK: Keys

    func testTheNineShortcutsBelongToConceptsRatherThanPositions() {
        XCTAssertEqual(InspectionSection.summary.shortcut, "1")
        XCTAssertEqual(InspectionSection.anatomy.shortcut, "2")
        XCTAssertEqual(InspectionSection.security.shortcut, "3")
        XCTAssertEqual(InspectionSection.entitlements.shortcut, "4")
        XCTAssertEqual(InspectionSection.privacy.shortcut, "5")
        XCTAssertEqual(InspectionSection.contents.shortcut, "6")
        XCTAssertEqual(InspectionSection.components.shortcut, "7")
        XCTAssertEqual(InspectionSection.overview.shortcut, "8")
        XCTAssertEqual(InspectionSection.live.shortcut, "9")
    }

    /// Eleven destinations, nine digits. The two without a number are reached from the Go menu
    /// and by ⌥⌘↓ — inventing a tenth digit shortcut would be worse than saying so.
    func testTheTwoDestinationsWithoutANumberAreTheFrozenOnes() {
        let unnumbered = InspectionSection.navigable.filter { $0.shortcut == nil }
        XCTAssertEqual(unnumbered, [.openFiles, .network])
    }

    func testNoTwoSectionsShareAShortcut() {
        let assigned = InspectionSection.allCases.compactMap(\.shortcut)
        XCTAssertEqual(Set(assigned).count, assigned.count)
    }

    // MARK: Stepping

    func testNextAndPreviousFollowTheVisibleOrder() {
        XCTAssertEqual(InspectionSection.summary.stepped(by: 1), .anatomy)
        XCTAssertEqual(InspectionSection.anatomy.stepped(by: 1), .security)
        XCTAssertEqual(InspectionSection.privacy.stepped(by: 1), .contents,
                       "Stepping crosses a group boundary rather than stopping at it.")
        XCTAssertEqual(InspectionSection.contents.stepped(by: -1), .privacy)
        XCTAssertEqual(InspectionSection.openFiles.stepped(by: 1), .network)
    }

    func testSteppingStopsAtTheEndsRatherThanWrapping() {
        XCTAssertNil(InspectionSection.summary.stepped(by: -1))
        XCTAssertNil(InspectionSection.network.stepped(by: 1))
    }

    func testSteppingFromTheActionLandsSomewhereReal() {
        XCTAssertEqual(InspectionSection.uninstall.stepped(by: 1), .summary,
                       "The action is not in the order, so stepping from it starts at the top.")
    }

    // MARK: Availability

    func testOnlyTheActivityGroupDependsOnTheApplicationRunning() {
        for section in InspectionSection.allCases {
            XCTAssertEqual(section.needsRunningApplication, section.group == .activity,
                           "\(section.rawValue) disagrees about needing a running application.")
        }
    }

    // MARK: Compatibility with what already navigates

    func testEveryDestinationTheOverviewCanLinkToResolvesToANavigableSection() {
        for destination in InspectionDestination.allCases where destination != .uninstall {
            let section = InspectionSection(destination)
            XCTAssertTrue(InspectionSection.navigable.contains(section),
                          "\(destination.rawValue) resolves to \(section.rawValue), which is not navigable.")
        }
    }

    func testTheDestinationsKeepTheirOwnNamesAndInvitations() {
        // The navigation was renamed; the domain was not.
        XCTAssertEqual(InspectionDestination.security.title, "Code Signature Inspector")
        XCTAssertEqual(InspectionDestination.anatomy.title, "Application Anatomy")
        XCTAssertEqual(InspectionDestination.live.title, "Live Anatomy")
        XCTAssertEqual(InspectionDestination.files.invitation, "View open files")
        XCTAssertEqual(InspectionDestination.anatomy.invitation, "View how it fits together")
    }

    /// The buttons a reader presses to move between panes say where they are going in the words
    /// the navigation uses, even though the destinations keep their own names.
    func testEveryCrossPaneInvitationMatchesTheNavigationVocabulary() {
        for destination in InspectionDestination.allCases {
            let invitation = destination.invitation
            for furniture in ["Inspector", "Explorer", "Anatomy"] {
                XCTAssertFalse(invitation.contains(furniture),
                               "“\(invitation)” names a pane instead of an outcome.")
            }
        }
        XCTAssertEqual(InspectionDestination.security.invitation, "View signature details")
        XCTAssertEqual(InspectionDestination.live.invitation, "View live activity")
    }

    func testTheTwoApplicationLevelComparisonsAreTheOnlyOnesTheActionOffers() {
        XCTAssertEqual(ComparisonRequest.allCases, [.bundles, .signatures])
    }

    /// A comparison request names the pane that runs it, which is what lets a request the reader
    /// navigated away from be recognised as stale instead of firing later.
    func testEachComparisonNamesThePaneThatRunsIt() {
        XCTAssertEqual(ComparisonRequest.bundles.section, .overview)
        XCTAssertEqual(ComparisonRequest.signatures.section, .security)
        for request in ComparisonRequest.allCases {
            XCTAssertTrue(InspectionSection.navigable.contains(request.section))
        }
    }

    /// Both navigation forms ask one place how the group says it needs the application running.
    func testOnlyTheActivityGroupHasAStateAndItIsWrittenOnce() {
        XCTAssertEqual(SectionGroup.activity.state(isRunning: true), "running")
        XCTAssertEqual(SectionGroup.activity.state(isRunning: false), "not running")
        for group in SectionGroup.allCases where group != .activity {
            XCTAssertNil(group.state(isRunning: true))
            XCTAssertNil(group.state(isRunning: false))
        }
    }
}
