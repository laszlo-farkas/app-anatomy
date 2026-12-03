import Foundation
import CoreGraphics

/// Where the relationship graph puts its nodes.
///
/// Lives in the engine for the same reason the treemap layout does: it is arithmetic, not
/// drawing, and arithmetic that decides whether a reader can read the picture should be covered
/// by tests. The view takes these points and draws at them; it makes no layout decisions.
///
/// The arrangement is a wheel. The application sits at the centre, each populated cluster takes
/// a wedge, and the cluster's members sit along that wedge on concentric rings. It is computed,
/// not simulated, so the same application is drawn the same way every time it is opened.
///
/// The one thing this has to get right is that a label can be read. A wedge holding sixty
/// entitlements cannot show sixty labels at the radius a wedge holding four would use, so the
/// radius follows the crowding rather than being fixed — and a cluster too big to draw legibly
/// even then arrives collapsed, which is what its hub is for.
enum AnatomyGraphLayout {
    /// A cluster and how many things are in it. The layout needs no more than this.
    struct Band: Sendable, Equatable {
        let cluster: AnatomyCluster
        let count: Int

        init(cluster: AnatomyCluster, count: Int) {
            self.cluster = cluster
            self.count = count
        }
    }

    /// A wedge of the wheel: where it starts and how much of the circle it takes.
    struct Wedge: Sendable, Equatable {
        let start: Double
        let span: Double
        /// The radius the wedge's members sit at, before the ring stagger is applied.
        let radius: CGFloat
        /// How many concentric rings the members are spread over.
        let rings: Int
    }

    /// Radius of the ring the cluster hubs sit on.
    static let hubRadius: CGFloat = 165
    /// The radius a wedge uses when nothing forces it outwards.
    static let baseRadius: CGFloat = 320
    /// Width of a drawn node's label. Two labels closer together than this overlap.
    static let labelWidth: CGFloat = 116
    /// Distance between concentric rings, which is what keeps stacked labels off each other.
    static let ringGap: CGFloat = 56
    /// Members beyond this many cannot be told apart at a glance, so the cluster starts closed.
    static let legibleMemberCount = 24

    /// The clusters that start collapsed: the ones too crowded to read without being asked for.
    ///
    /// Progressive disclosure is not decoration here. Drawing every entitlement an application
    /// declares produces a picture in which nothing can be read, including the six relationships
    /// that actually matter — so the big bands arrive as a hub saying how much it holds, and
    /// open when a reader asks.
    static func initiallyCollapsed(_ bands: [Band]) -> Set<AnatomyCluster> {
        Set(bands.filter { $0.count > legibleMemberCount }.map(\.cluster))
    }

    /// The wedges, in the order the bands are given, starting at the top of the circle.
    ///
    /// - Parameter collapsed: bands drawn as a hub alone. A collapsed band keeps its wedge so
    ///   the picture does not rearrange itself underneath a reader who closes one, but it is
    ///   weighted as if it held one item, because it draws as one.
    static func wedges(for bands: [Band], collapsed: Set<AnatomyCluster> = []) -> [AnatomyCluster: Wedge] {
        guard !bands.isEmpty else { return [:] }
        // A band's share of the circle follows how much it shows, with a floor so a band with
        // one item is still reachable and a ceiling so one huge band cannot crowd out the rest.
        let weights = bands.map { band -> Double in
            collapsed.contains(band.cluster) ? 2 : max(2, Double(min(band.count, 40)))
        }
        let total = weights.reduce(0, +)
        var result: [AnatomyCluster: Wedge] = [:]
        var angle = -Double.pi / 2
        for (band, weight) in zip(bands, weights) {
            let span = weight / total * 2 * .pi
            let members = collapsed.contains(band.cluster) ? 1 : band.count
            let rings = ringCount(members: members, span: span)
            result[band.cluster] = Wedge(start: angle, span: span,
                                         radius: radius(members: members, span: span, rings: rings),
                                         rings: rings)
            angle += span
        }
        return result
    }

    /// Where one member of a cluster sits: `index` along the wedge, out of `count`.
    static func memberPoint(index: Int, count: Int, in wedge: Wedge) -> CGPoint {
        let count = max(count, 1)
        // Inset from the wedge edges so neighbouring clusters do not blend into each other.
        let usable = wedge.span * 0.84
        let start = wedge.start + (wedge.span - usable) / 2
        let step = usable / Double(count)
        let angle = count == 1 ? wedge.start + wedge.span / 2 : start + (Double(index) + 0.5) * step
        // Neighbours in the arc land on different rings, so their labels stop piling up. The
        // rings step outwards from the wedge's radius rather than inwards, which is what keeps
        // a crowded band from being drawn behind the hubs that stand for the bands.
        let stagger = CGFloat(index % max(wedge.rings, 1)) * ringGap
        return point(angle: angle, radius: wedge.radius + stagger)
    }

    /// Where a cluster's hub sits: the middle of its wedge, on the inner ring.
    static func hubPoint(in wedge: Wedge) -> CGPoint {
        point(angle: wedge.start + wedge.span / 2, radius: hubRadius)
    }

    /// How far apart two neighbours on the same ring end up. Below `labelWidth` they collide.
    static func neighbourSpacing(members: Int, in wedge: Wedge) -> CGFloat {
        guard members > 1 else { return .greatestFiniteMagnitude }
        let step = wedge.span * 0.84 / Double(members)
        return wedge.radius * CGFloat(step * Double(max(wedge.rings, 1)))
    }

    // MARK: Arithmetic

    /// The angle between two neighbours along a wedge, which is what all the crowding follows from.
    private static func step(members: Int, span: Double) -> Double {
        span * 0.84 / Double(max(members, 1))
    }

    /// How many rings a band needs so that its labels clear each other at the usual radius.
    ///
    /// Rings are tried before distance because a band pushed far enough out to fit on one ring
    /// drags the whole picture with it: four items in a narrow wedge would sit eight hundred
    /// points from the centre and nothing else would be visible. Spreading them over rings costs
    /// the band some thickness and costs the picture nothing. Too many rings is a smear rather
    /// than a ring, so it is capped and the radius takes up whatever slack is left.
    private static func ringCount(members: Int, span: Double) -> Int {
        guard members > 1 else { return 1 }
        let spacing = baseRadius * CGFloat(step(members: members, span: span))
        guard spacing > 0 else { return 1 }
        return min(6, max(1, Int((labelWidth / spacing).rounded(.up))))
    }

    /// The radius at which same-ring neighbours clear each other's labels.
    ///
    /// Members on one ring are `rings` steps apart along the arc, and arc length is radius times
    /// angle — so the radius a band needs is the label width divided by the angle it has. Bands
    /// that fit at the usual radius stay there, which is what keeps the wheel a wheel.
    private static func radius(members: Int, span: Double, rings: Int) -> CGFloat {
        guard members > 1 else { return baseRadius }
        let step = step(members: members, span: span) * Double(max(rings, 1))
        guard step > 0 else { return baseRadius }
        return max(baseRadius, labelWidth / CGFloat(step))
    }

    private static func point(angle: Double, radius: CGFloat) -> CGPoint {
        CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
    }
}
