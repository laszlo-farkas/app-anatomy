import CoreGraphics
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The graph layout's only real obligation is that a reader can read it. These tests check that
/// obligation directly — no two labels closer than a label is wide — rather than checking that
/// the arithmetic produces the numbers it happens to produce today.
final class AnatomyGraphLayoutTests: XCTestCase {
    private func bands(_ pairs: [(AnatomyCluster, Int)]) -> [AnatomyGraphLayout.Band] {
        pairs.map { .init(cluster: $0.0, count: $0.1) }
    }

    /// An application whose entitlement list dwarfs everything else in it. This is not a corner
    /// case: it is what FindMy, Safari and every Apple application look like.
    private var lopsided: [AnatomyGraphLayout.Band] {
        bands([(.code, 6), (.security, 4), (.capabilities, 66), (.privacy, 8), (.data, 12)])
    }

    // MARK: Legibility

    func testMembersOnTheSameRingClearEachOthersLabels() throws {
        for band in lopsided {
            let collapsed = AnatomyGraphLayout.initiallyCollapsed(lopsided)
            guard !collapsed.contains(band.cluster) else { continue }
            let wedges = AnatomyGraphLayout.wedges(for: lopsided, collapsed: collapsed)
            let wedge = try XCTUnwrap(wedges[band.cluster])
            let spacing = AnatomyGraphLayout.neighbourSpacing(members: band.count, in: wedge)
            XCTAssertGreaterThanOrEqual(spacing, AnatomyGraphLayout.labelWidth,
                                        "\(band.cluster.rawValue) draws its labels on top of each other")
        }
    }

    /// The point of the whole exercise: whatever the model, nothing lands on top of anything.
    func testNoTwoDrawnNodesOverlapHoweverLopsidedTheApplication() throws {
        let shapes: [[(AnatomyCluster, Int)]] = [
            [(.code, 1)],
            [(.code, 2), (.security, 1)],
            [(.code, 6), (.security, 4), (.capabilities, 66), (.privacy, 8), (.data, 12)],
            [(.code, 140), (.security, 3)],
            [(.code, 9), (.security, 9), (.capabilities, 9), (.privacy, 9), (.data, 9), (.runtime, 9), (.network, 9)],
        ]
        for shape in shapes {
            let bands = bands(shape)
            let collapsed = AnatomyGraphLayout.initiallyCollapsed(bands)
            let wedges = AnatomyGraphLayout.wedges(for: bands, collapsed: collapsed)
            var points: [(String, CGPoint)] = [("application", .zero)]
            for band in bands {
                let wedge = try XCTUnwrap(wedges[band.cluster])
                points.append(("\(band.cluster.rawValue) hub", AnatomyGraphLayout.hubPoint(in: wedge)))
                guard !collapsed.contains(band.cluster) else { continue }
                for index in 0..<band.count {
                    points.append(("\(band.cluster.rawValue) \(index)",
                                   AnatomyGraphLayout.memberPoint(index: index, count: band.count, in: wedge)))
                }
            }
            for (i, left) in points.enumerated() {
                for right in points[(i + 1)...] {
                    let dx = left.1.x - right.1.x, dy = left.1.y - right.1.y
                    XCTAssertGreaterThan((dx * dx + dy * dy).squareRoot(), 24,
                                         "\(left.0) sits on \(right.0) in \(shape.map(\.1))")
                }
            }
        }
    }

    /// A band's members must never reach the hub ring, or they are drawn behind the very nodes
    /// that stand for them.
    func testNoMemberIsDrawnInsideTheHubRing() throws {
        let bands = bands([(.code, 60), (.security, 4)])
        let wedges = AnatomyGraphLayout.wedges(for: bands, collapsed: [])
        let wedge = try XCTUnwrap(wedges[.code])
        for index in 0..<60 {
            let point = AnatomyGraphLayout.memberPoint(index: index, count: 60, in: wedge)
            let radius = (point.x * point.x + point.y * point.y).squareRoot()
            XCTAssertGreaterThan(radius, AnatomyGraphLayout.hubRadius, "member \(index) landed on the hub ring")
        }
    }

    /// Rings, not distance, absorb a narrow band's crowding. Four items in a thin wedge fit on
    /// one ring only eight hundred points out, which would leave the rest of the wheel a speck.
    func testASmallBandIsNotFlungToTheEdgeToFitOnOneRing() throws {
        let wedges = AnatomyGraphLayout.wedges(for: lopsided, collapsed: [.capabilities])
        let security = try XCTUnwrap(wedges[.security])
        XCTAssertEqual(security.radius, AnatomyGraphLayout.baseRadius)
        XCTAssertGreaterThan(security.rings, 1)
    }

    /// The drawing has to fit a window. Nothing may sit further out than a few rings past the
    /// base radius, whatever the model — otherwise "fit" means "too small to read".
    func testTheWheelStaysWithinAWindowsWorthOfRadius() throws {
        let bands = bands([(.code, 6), (.security, 4), (.capabilities, 66), (.privacy, 8), (.data, 12)])
        let wedges = AnatomyGraphLayout.wedges(for: bands, collapsed: [])
        for band in bands {
            let wedge = try XCTUnwrap(wedges[band.cluster])
            for index in 0..<band.count {
                let point = AnatomyGraphLayout.memberPoint(index: index, count: band.count, in: wedge)
                XCTAssertLessThan((point.x * point.x + point.y * point.y).squareRoot(), 900,
                                  "\(band.cluster.rawValue) \(index) is drawn off the edge of the world")
            }
        }
    }

    // MARK: Progressive disclosure

    func testCrowdedBandsArriveCollapsedAndReadableOnesDoNot() {
        let collapsed = AnatomyGraphLayout.initiallyCollapsed(lopsided)
        XCTAssertEqual(collapsed, [.capabilities])
    }

    func testAnApplicationThatFitsOpensEntirely() {
        XCTAssertTrue(AnatomyGraphLayout.initiallyCollapsed(bands([(.code, 6), (.data, 3)])).isEmpty)
    }

    /// A collapsed band draws as one node, so it is weighted as one — otherwise sixty hidden
    /// entitlements go on taking half the circle to show a single hub.
    func testACollapsedBandStopsTakingTheSpaceItsMembersNeeded() throws {
        let open = try XCTUnwrap(AnatomyGraphLayout.wedges(for: lopsided, collapsed: [])[.capabilities])
        let shut = try XCTUnwrap(AnatomyGraphLayout.wedges(for: lopsided, collapsed: [.capabilities])[.capabilities])
        XCTAssertLessThan(shut.span, open.span / 4)
        let privacyWhenShut = try XCTUnwrap(AnatomyGraphLayout.wedges(for: lopsided, collapsed: [.capabilities])[.privacy])
        let privacyWhenOpen = try XCTUnwrap(AnatomyGraphLayout.wedges(for: lopsided, collapsed: [])[.privacy])
        XCTAssertGreaterThan(privacyWhenShut.span, privacyWhenOpen.span)
    }

    // MARK: Reproducibility

    func testTheSameModelIsLaidOutTheSameWayEveryTime() throws {
        let first = AnatomyGraphLayout.wedges(for: lopsided, collapsed: [.capabilities])
        let second = AnatomyGraphLayout.wedges(for: lopsided, collapsed: [.capabilities])
        XCTAssertEqual(first, second)
        let wedge = try XCTUnwrap(first[.data])
        XCTAssertEqual(AnatomyGraphLayout.memberPoint(index: 3, count: 12, in: wedge),
                       AnatomyGraphLayout.memberPoint(index: 3, count: 12, in: wedge))
    }

    func testAWedgeOfOneSitsInTheMiddleOfItsBand() throws {
        let wedges = AnatomyGraphLayout.wedges(for: bands([(.code, 1), (.data, 1)]), collapsed: [])
        let wedge = try XCTUnwrap(wedges[.code])
        let point = AnatomyGraphLayout.memberPoint(index: 0, count: 1, in: wedge)
        let mid = AnatomyGraphLayout.hubPoint(in: wedge)
        XCTAssertEqual(atan2(point.y, point.x), atan2(mid.y, mid.x), accuracy: 0.0001)
    }

    func testNoBandsLaysOutNothing() {
        XCTAssertTrue(AnatomyGraphLayout.wedges(for: [], collapsed: []).isEmpty)
        XCTAssertTrue(AnatomyGraphLayout.initiallyCollapsed([]).isEmpty)
    }
}
