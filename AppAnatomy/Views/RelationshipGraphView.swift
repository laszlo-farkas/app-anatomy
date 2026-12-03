import AppKit
import SwiftUI

/// The application anatomy drawn as a relationship graph.
///
/// The layout is computed, not simulated, for the same reason the bundle diagram's is: a
/// force-directed graph settles differently every time it is opened, and an inspector has to
/// show the same application the same way so a person can recognise it. Positions are a pure
/// function of the graph, so the picture is reproducible and the geometry costs nothing.
///
/// The application sits at the centre. Its clusters — code, security, capabilities, privacy,
/// data, runtime, network — take a wedge each, and their members sit along it. That arrangement
/// is what makes the picture readable at a glance: a reader who wants to know who signed things
/// looks at one part of the circle, not at a hairball.
///
/// Edges are drawn with their confidence in the line: solid for confirmed, dashed for likely,
/// dotted for possible. Selecting one opens the reasons behind it, which is the only thing that
/// makes an edge worth drawing at all. The graph is never the only way in — everything here is
/// also in the tree, which works with a keyboard and with VoiceOver.
struct RelationshipGraphView: View {
    let anatomy: ApplicationAnatomy
    @Binding var selectedEntity: AnatomyEntity.ID?
    @Binding var selectedRelationship: AnatomyRelationship.ID?
    let focus: (AnatomyEntity.ID) -> Void

    @State private var zoom: CGFloat = 1
    @State private var hasManualZoom = false

    /// How far the graph zooms. The floor is what it is because "Fit" has to be able to fit:
    /// a hundred-item cluster opened by hand draws a wheel several windows across, and a floor
    /// that cannot reach it leaves the button promising something it does not do.
    static let zoomRange: ClosedRange<CGFloat> = 0.1...4
    @State private var viewportSize: CGSize = .zero
    @State private var hovered: AnatomyEntity.ID?
    /// `nil` until the graph has seen an anatomy: the first look decides which bands are too
    /// crowded to open, and a reader's own collapsing survives from then on.
    @State private var collapsedClusters: Set<AnatomyCluster>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let labelHalfWidth = AnatomyGraphLayout.labelWidth / 2

    var body: some View {
        GeometryReader { viewport in
            let layout = layout
            // Magnified by the system rather than by hand: the pinch stays anchored where it
            // started, two-finger double tap smart-zooms, Command-scroll works, and the limits
            // rubber-band. None of that is available to a SwiftUI `ScrollView`.
            MagnifyingScrollView(zoom: $zoom, range: Self.zoomRange, contentSize: layout.size,
                                 fitZoom: fitZoom(for: viewport.size),
                                 zoomedByHand: { hasManualZoom = true }) {
                ZStack {
                    Canvas { context, _ in draw(context, layout.positions) }
                        .frame(width: layout.size.width, height: layout.size.height)
                        .accessibilityHidden(true)
                    let highlighted = highlighted
                    ForEach(visible) { entity in
                        node(entity, highlighted)
                            .position(layout.positions[entity.id] ?? .zero)
                    }
                }
                .frame(width: layout.size.width, height: layout.size.height)
            }
            .onAppear { adopt(viewport.size) }
            .onChange(of: viewport.size) { _, size in adopt(size) }
            .onChange(of: anatomy.entities.count) { _, _ in if !hasManualZoom { adopt(viewportSize) } }
            // Opening a band changes how much there is to draw as surely as loading a different
            // application does, so the fit is taken again — otherwise expanding a hundred-item
            // cluster leaves most of it outside the viewport at the old zoom.
            .onChange(of: collapsed) { _, _ in if !hasManualZoom { adopt(viewportSize) } }
            .overlay(alignment: .bottomTrailing) { controls }
            .overlay { if visible.count <= 1 { empty } }
        }
        .background(.background.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var empty: some View {
        ContentUnavailableView("Nothing to Draw", systemImage: "point.3.connected.trianglepath.dotted",
                               description: Text("No relationships match the current filters. The tree shows the same model and may be easier to narrow."))
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 6) {
            if !collapsed.isEmpty {
                Button("Expand All", systemImage: "arrow.up.left.and.arrow.down.right") {
                    withAnimation(motion) { collapsedClusters = [] }
                }
                .labelStyle(.iconOnly).help("Expand every cluster")
            }
            Slider(value: Binding { zoom } set: { zoom = $0; hasManualZoom = true }, in: Self.zoomRange) {
                Text("Zoom")
            }
            .labelsHidden().frame(width: 110).help("Zoom the graph")
            Button("Fit", systemImage: "arrow.down.right.and.arrow.up.left") {
                withAnimation(motion) { hasManualZoom = false; zoom = fitZoom(for: viewportSize) }
            }
            .labelStyle(.iconOnly).disabled(!hasManualZoom).help("Fit the whole graph")
            .keyboardShortcut("0", modifiers: .command)
        }
        // The keyboard half of zooming, which a Mac canvas is expected to have alongside the
        // gestures. These carry no interface of their own — the slider is the visible control —
        // but they stay in the hierarchy, which is what makes the shortcuts live. Command-plus
        // is registered unshifted as well, because that is the key the keyboard actually sends.
        .background {
            ZStack {
                Button("Zoom In") { step(by: 1.25) }.keyboardShortcut("+", modifiers: .command)
                Button("Zoom In") { step(by: 1.25) }.keyboardShortcut("=", modifiers: .command)
                Button("Zoom Out") { step(by: 0.8) }.keyboardShortcut("-", modifiers: .command)
            }
            .hidden()
        }
        .padding(8)
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
        .padding(12)
    }

    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.22) }

    /// One press of Command-plus or Command-minus, in the proportional steps zooming uses
    /// everywhere: a step is a ratio, not an amount, or it crawls when zoomed out and leaps
    /// when zoomed in.
    private func step(by factor: CGFloat) {
        hasManualZoom = true
        withAnimation(motion) {
            zoom = min(max(zoom * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        }
    }

    private func adopt(_ size: CGSize) {
        viewportSize = size
        guard !hasManualZoom else { return }
        zoom = fitZoom(for: size)
    }

    private func fitZoom(for size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        let content = layout.size
        guard content.width > 0, content.height > 0 else { return 1 }
        // Never enlarged past actual size; a two-component app should not be blown up.
        return min(1, max(Self.zoomRange.lowerBound, min((size.width - 48) / content.width,
                                                         (size.height - 48) / content.height)))
    }

    // MARK: What is drawn

    /// The clusters that have something in them, in presentation order.
    private var clusters: [AnatomyCluster] {
        AnatomyCluster.presentationOrder.filter { cluster in
            cluster != .application && anatomy.entities.contains { $0.cluster == cluster && $0.type != .application }
        }
    }

    private func members(of cluster: AnatomyCluster) -> [AnatomyEntity] {
        anatomy.entities(in: cluster)
            .filter { $0.type != .application }
            .sorted {
                switch ($0.bytes, $1.bytes) {
                case let (left?, right?) where left != right: left > right
                default: $0.title.localizedStandardCompare($1.title) == .orderedAscending
                }
            }
    }

    /// The application, one hub per cluster, and each cluster's members unless it is collapsed.
    ///
    /// A collapsed cluster keeps its wedge, so the picture does not rearrange itself underneath
    /// the reader when they close one.
    private var visible: [AnatomyEntity] {
        var result: [AnatomyEntity] = []
        if let root = anatomy.root { result.append(root) }
        for cluster in clusters {
            result.append(hub(for: cluster))
            if !collapsed.contains(cluster) { result += members(of: cluster) }
        }
        return result
    }

    /// A cluster's hub: a drawn node that stands for the band rather than for a thing.
    private func hub(for cluster: AnatomyCluster) -> AnatomyEntity {
        let members = members(of: cluster)
        return AnatomyEntity(id: "cluster\u{1}\(cluster.rawValue)", type: .cluster,
                             title: cluster.rawValue,
                             subtitle: "\(members.count) \(members.count == 1 ? "item" : "items")",
                             sources: [.anatomy], memberCount: members.count)
    }

    private func isHub(_ entity: AnatomyEntity) -> Bool { entity.id.hasPrefix("cluster\u{1}") }

    private func cluster(ofHub entity: AnatomyEntity) -> AnatomyCluster? {
        AnatomyCluster(rawValue: String(entity.id.dropFirst(8)))
    }

    /// The bands the graph holds, which is all the layout needs to know about the model.
    private var bands: [AnatomyGraphLayout.Band] {
        clusters.map { .init(cluster: $0, count: members(of: $0).count) }
    }

    private var collapsed: Set<AnatomyCluster> {
        collapsedClusters ?? AnatomyGraphLayout.initiallyCollapsed(bands)
    }

    // MARK: Layout

    private var wedges: [AnatomyCluster: AnatomyGraphLayout.Wedge] {
        AnatomyGraphLayout.wedges(for: bands, collapsed: collapsed)
    }

    /// Node positions translated so the drawing's own bounds start at the origin.
    ///
    /// Centring a fixed canvas is not the same as centring the graph: an application with one
    /// populated cluster occupies a single spoke and would sit in one half of a square canvas
    /// however the canvas itself is placed. Measuring the content and moving it is what makes a
    /// small app and a large one both look centred.
    private var layout: (positions: [AnatomyEntity.ID: CGPoint], size: CGSize) {
        let nodes = visible
        guard !nodes.isEmpty else { return ([:], CGSize(width: 1, height: 1)) }
        // Computed once and handed down: `rawPosition` needs the wedges and each member's place
        // in its band, and working those out per node walks the whole model per node.
        let wedges = wedges
        var ranks: [AnatomyEntity.ID: (index: Int, count: Int)] = [:]
        for cluster in clusters {
            let siblings = members(of: cluster)
            for (index, sibling) in siblings.enumerated() {
                ranks[sibling.id] = (index, siblings.count)
            }
        }
        let raw = Dictionary(uniqueKeysWithValues: nodes.map {
            ($0.id, rawPosition(of: $0, wedges: wedges, ranks: ranks))
        })
        var minX = CGFloat.greatestFiniteMagnitude, maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for node in nodes {
            guard let point = raw[node.id] else { continue }
            let half = diameter(node) / 2
            minX = min(minX, point.x - max(half, labelHalfWidth))
            maxX = max(maxX, point.x + max(half, labelHalfWidth))
            minY = min(minY, point.y - half - 2)
            maxY = max(maxY, point.y + half + 38)
        }
        let origin = CGPoint(x: minX, y: minY)
        return (raw.mapValues { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) },
                CGSize(width: max(1, maxX - minX), height: max(1, maxY - minY)))
    }

    private func rawPosition(of entity: AnatomyEntity,
                             wedges: [AnatomyCluster: AnatomyGraphLayout.Wedge],
                             ranks: [AnatomyEntity.ID: (index: Int, count: Int)]) -> CGPoint {
        if entity.type == .application, entity.id == anatomy.root?.id { return .zero }
        if isHub(entity) {
            guard let cluster = cluster(ofHub: entity), let wedge = wedges[cluster] else { return .zero }
            return AnatomyGraphLayout.hubPoint(in: wedge)
        }
        guard let wedge = wedges[entity.cluster], let rank = ranks[entity.id] else { return .zero }
        return AnatomyGraphLayout.memberPoint(index: rank.index, count: rank.count, in: wedge)
    }

    private func diameter(_ entity: AnatomyEntity) -> CGFloat {
        if entity.type == .application, entity.id == anatomy.root?.id { return 78 }
        if isHub(entity) { return 54 }
        return 36
    }

    // MARK: Edges

    /// The edges to draw, with cluster hubs standing in for the entities inside them.
    ///
    /// A real relationship between two entities in different clusters is drawn between them; an
    /// entity's connection to the application is drawn through its cluster hub, so the picture
    /// shows the bands rather than a hundred spokes converging on the centre.
    private var drawnEdges: [(from: AnatomyEntity.ID, to: AnatomyEntity.ID,
                              relationship: AnatomyRelationship?)] {
        var result: [(AnatomyEntity.ID, AnatomyEntity.ID, AnatomyRelationship?)] = []
        guard let root = anatomy.root else { return [] }
        let drawn = Set(visible.map(\.id))
        for cluster in clusters {
            let hubID = "cluster\u{1}\(cluster.rawValue)"
            result.append((root.id, hubID, nil))
            guard !collapsed.contains(cluster) else { continue }
            for member in members(of: cluster) where drawn.contains(member.id) {
                result.append((hubID, member.id, nil))
            }
        }
        for relationship in anatomy.relationships {
            guard drawn.contains(relationship.source), drawn.contains(relationship.target) else { continue }
            guard relationship.source != root.id || relationship.target == root.id else { continue }
            result.append((relationship.source, relationship.target, relationship))
        }
        return result
    }

    private func draw(_ context: GraphicsContext, _ positions: [AnatomyEntity.ID: CGPoint]) {
        let centre = anatomy.root.flatMap { positions[$0.id] } ?? .zero
        let active = activeID
        for edge in drawnEdges {
            guard let from = positions[edge.from], let to = positions[edge.to] else { continue }
            var path = Path()
            path.move(to: from)
            // A gentle curve towards the centre reads better than a straight spoke.
            let control = CGPoint(x: (from.x + to.x) / 2 + (centre.x - (from.x + to.x) / 2) * 0.16,
                                  y: (from.y + to.y) / 2 + (centre.y - (from.y + to.y) / 2) * 0.16)
            path.addQuadCurve(to: to, control: control)
            let isActive = active.map { edge.from == $0 || edge.to == $0 } ?? false
            // Only an edge that stands for a relationship can be the selected one. Comparing the
            // optional identifiers directly makes every spoke match when nothing is selected,
            // which paints the whole scaffold as if a reader had picked it.
            let isSelected = edge.relationship.map { $0.id == selectedRelationship } ?? false
            // A spoke from a cluster hub is scaffolding rather than a finding: it says where a
            // thing was filed, not that anything was established about it. It is drawn as
            // scaffolding so the relationships the analyzers actually found are the ones a reader
            // sees first.
            let isScaffold = edge.relationship == nil
            let colour: Color = isSelected ? .accentColor
                : isActive ? .accentColor.opacity(0.8)
                : .secondary.opacity((isScaffold ? 0.45 : 0.85) * (active == nil ? 1 : 0.2))
            // Strokes are drawn inside the zoom, so their widths and dashes are divided by it to
            // come out the same size on screen at any zoom. Without this a dense application —
            // the only kind that needs zooming out — renders every dash below a pixel, and the
            // confidence a reader is being shown in the line disappears exactly when the labels
            // have gone too.
            let scale = max(zoom, 0.01)
            var style = StrokeStyle(lineWidth: (isSelected ? 2.4 : (isActive ? 1.8 : (isScaffold ? 1 : 1.4))) / scale)
            // Confidence in the line itself, so a picture without labels is still honest about
            // which of its connections are certain.
            switch edge.relationship?.confidence {
            case .likely: style.dash = [6 / scale, 4 / scale]
            case .possible, .unknown: style.dash = [2 / scale, 4 / scale]
            default: break
            }
            context.stroke(path, with: .color(colour), style: style)
        }
    }

    // MARK: Nodes

    private var activeID: AnatomyEntity.ID? {
        hovered ?? selectedEntity
            ?? selectedRelationship.flatMap { anatomy.relationship($0)?.source }
    }

    /// The active node and its immediate neighbours.
    ///
    /// Computed once per pass rather than per node: a dense application draws well over a
    /// hundred of them, and asking each to search the relationship list would be quadratic.
    private var highlighted: Set<AnatomyEntity.ID>? {
        guard let active = activeID else { return nil }
        var ids: Set<AnatomyEntity.ID> = [active]
        for edge in drawnEdges {
            if edge.from == active { ids.insert(edge.to) }
            if edge.to == active { ids.insert(edge.from) }
        }
        return ids
    }

    private func node(_ entity: AnatomyEntity, _ highlighted: Set<AnatomyEntity.ID>?) -> some View {
        let size = diameter(entity)
        let isMuted = highlighted.map { !$0.contains(entity.id) } ?? false
        let isSelected = entity.id == selectedEntity
        return Button {
            if isHub(entity), let cluster = cluster(ofHub: entity) {
                withAnimation(motion) {
                    var next = collapsed
                    if next.contains(cluster) { next.remove(cluster) } else { next.insert(cluster) }
                    collapsedClusters = next
                }
            } else {
                selectedRelationship = nil
                selectedEntity = entity.id
            }
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    Circle()
                        .fill(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.background))
                        .overlay(Circle().strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                                                       lineWidth: isSelected ? 2 : 1))
                        .frame(width: size, height: size)
                    Image(systemName: symbol(for: entity))
                        .font(.system(size: size * 0.38))
                        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                }
                VStack(spacing: 1) {
                    Text(entity.title).font(.caption).lineLimit(1)
                    if let subtitle = entity.subtitle, isHub(entity) || entity.type == .application {
                        Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(width: labelHalfWidth * 2)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(isMuted ? 0.28 : 1)
        .onHover { hovered = $0 ? entity.id : (hovered == entity.id ? nil : hovered) }
        .contextMenu {
            if !isHub(entity) {
                Button("Focus on This", systemImage: "scope") { focus(entity.id) }
                if let url = entity.url {
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
            }
        }
        .help(helpText(entity))
        .accessibilityLabel(accessibilityLabel(entity))
    }

    private func symbol(for entity: AnatomyEntity) -> String {
        if isHub(entity), let cluster = cluster(ofHub: entity) {
            return collapsed.contains(cluster) ? "plus" : cluster.symbol
        }
        return entity.type.symbol
    }

    private func helpText(_ entity: AnatomyEntity) -> String {
        if isHub(entity), let cluster = cluster(ofHub: entity) {
            return collapsed.contains(cluster)
                ? "\(cluster.rawValue) — click to expand"
                : "\(cluster.rawValue) — click to collapse"
        }
        return [entity.type.rawValue, entity.identity.canonicalPath, entity.subtitle]
            .compactMap { $0 }.joined(separator: "\n")
    }

    private func accessibilityLabel(_ entity: AnatomyEntity) -> String {
        if isHub(entity) {
            return "\(entity.title) cluster, \(entity.memberCount) items"
        }
        return "\(entity.title), \(entity.type.rawValue)"
    }
}
