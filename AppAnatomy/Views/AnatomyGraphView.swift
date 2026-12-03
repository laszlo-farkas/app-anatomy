import AppKit
import SwiftUI

/// The interactive Anatomy diagram: the bundle at the centre, its component categories
/// around it, and each category's members on the outer ring.
///
/// The layout is computed, not simulated. A force-directed graph would settle differently
/// every time it was opened, which is the wrong property for an inspector: the same bundle
/// must always look the same so a person can recognise it. Positions are a pure function of
/// the graph, so the picture is reproducible and the geometry is cheap.
///
/// Selecting a component node reveals it in the trailing inspector, which is the same
/// selection the Contents and Components lists drive.
struct AnatomyGraphView: View {
    let report: AnatomyReport
    @Binding var selectedNodeID: String?

    /// Rebuilt off the main actor: gathering components walks the whole bundle tree, which
    /// for a large app is tens of thousands of nodes and must not run inside a view update.
    @State private var graph = AnatomyGraph(nodes: [], edges: [])
    @State private var hasBuilt = false
    /// Categories the reader asked to see in full, by title.
    @State private var expandedCategories: Set<String> = []
    @State private var collapsed: Set<String> = []
    @State private var zoom: CGFloat = 1
    /// Once the zoom is set by hand the diagram stops refitting itself underneath the user.
    @State private var hasManualZoom = false
    /// The zoom a pinch started from. `magnification` is cumulative across the gesture, so
    /// it must be applied to that fixed base; multiplying the running zoom by it each time
    /// compounds and makes the diagram leap about.
    @State private var zoomAtPinchStart: CGFloat?
    /// When the last pinch was seen, used to ignore a click it happened to land on.
    @State private var lastPinchAt = Date.distantPast
    @State private var viewportSize: CGSize = .zero
    @State private var hovered: AnatomyGraph.Node.ID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let categoryRadius: CGFloat = 150
    private let memberRadius: CGFloat = 292
    private let margin: CGFloat = 100

    /// Roughly how far a node's label reaches past its centre, used when measuring content.
    private let labelHalfWidth: CGFloat = 50

    /// Node positions translated so the drawing's own bounds start at the origin, with the
    /// size those bounds need.
    ///
    /// Centring a fixed square canvas is not the same as centring the diagram. A bundle with
    /// one category occupies a single spoke, which would sit in one half of a square canvas
    /// and look off-centre however the canvas itself is placed. Measuring the content and
    /// moving it is what makes a one-component app and a fifty-component app both look
    /// centred, and it lets the fit calculation use the size actually drawn.
    private var layout: (positions: [AnatomyGraph.Node.ID: CGPoint], size: CGSize) {
        let nodes = visibleNodes
        guard !nodes.isEmpty else { return ([:], CGSize(width: 1, height: 1)) }
        let raw = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, rawPosition(of: $0)) })

        var minX = CGFloat.greatestFiniteMagnitude, maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for node in nodes {
            guard let point = raw[node.id] else { continue }
            let half = diameter(node) / 2
            minX = min(minX, point.x - max(half, labelHalfWidth))
            maxX = max(maxX, point.x + max(half, labelHalfWidth))
            minY = min(minY, point.y - half - 2)
            maxY = max(maxY, point.y + half + labelHeight(node))
        }
        let origin = CGPoint(x: minX, y: minY)
        return (raw.mapValues { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) },
                CGSize(width: maxX - minX, height: maxY - minY))
    }

    /// A node's title, plus its subtitle where one is shown.
    private func labelHeight(_ node: AnatomyGraph.Node) -> CGFloat {
        node.subtitle != nil && node.role != .component ? 38 : 22
    }

    private struct BuildKey: Equatable {
        let inspectedAt: Date
        let expanded: Set<String>
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !hasBuilt {
                ProgressView("Laying out the diagram…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if graph.isEmpty {
                ContentUnavailableView("No Components to Diagram", systemImage: "circle.hexagongrid",
                                       description: Text("This bundle contains no executables, frameworks, services or plug-ins to lay out."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                diagram
            }
        }
        .task(id: BuildKey(inspectedAt: report.inspectedAt, expanded: expandedCategories)) {
            let report = report
            let expanded = expandedCategories
            let built = await Task.detached(priority: .userInitiated) {
                AnatomyGraph.build(from: report, fullyExpanded: expanded)
            }.value
            guard !Task.isCancelled else { return }
            graph = built
            hasBuilt = true
        }
    }

    // MARK: Chrome

    private var header: some View {
        HStack(spacing: 12) {
            Text("Anatomy").font(.headline)
            Text(summary).font(.caption).foregroundStyle(.secondary)
            Spacer()
            if !collapsed.isEmpty {
                Button("Expand All") { withAnimation(motion) { collapsed.removeAll() } }
                    .font(.caption)
            }
            Slider(value: Binding { zoom } set: { zoom = $0; hasManualZoom = true }, in: 0.3...2) {
                Text("Zoom")
            }
            .labelsHidden().frame(width: 110)
            .help("Zoom the diagram")
            Button("Fit", systemImage: "arrow.down.right.and.arrow.up.left") {
                withAnimation(motion) { hasManualZoom = false; zoom = fitZoom(for: viewportSize) }
            }
            .labelStyle(.iconOnly).disabled(!hasManualZoom)
            .help("Fit the whole diagram")
            Button("Actual Size", systemImage: "1.magnifyingglass") {
                withAnimation(motion) { hasManualZoom = true; zoom = 1 }
            }
            .labelStyle(.iconOnly).disabled(zoom == 1)
            .help("Show the diagram at actual size")
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private var summary: String {
        let categories = graph.categories.count
        let components = graph.root?.memberCount ?? 0
        return "\(categories) \(categories == 1 ? "category" : "categories") · "
            + "\(components) \(components == 1 ? "component" : "components")"
    }

    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.22) }

    private var diagram: some View {
        // A scroll view pins its content to the top leading corner; the minimum frame keeps
        // the diagram centred while it fits and lets it scroll once zoomed past the viewport.
        GeometryReader { viewport in
            let layout = layout
            ScrollView([.horizontal, .vertical]) {
                ZStack {
                    Canvas { context, _ in draw(edges: context, positions: layout.positions) }
                        .frame(width: layout.size.width, height: layout.size.height)
                    let highlighted = highlighted
                    ForEach(visibleNodes) { node in
                        nodeView(node, highlighted)
                            .position(layout.positions[node.id] ?? .zero)
                    }
                }
                .frame(width: layout.size.width, height: layout.size.height)
                .scaleEffect(zoom)
                .frame(width: layout.size.width * zoom, height: layout.size.height * zoom)
                .padding(20)
                .frame(minWidth: viewport.size.width, minHeight: viewport.size.height)
            }
            // Pinch to zoom, as the rest of the system does. It takes priority over the
            // node buttons underneath, which would otherwise win the gesture and leave a
            // pinch over a node selecting it.
            .highPriorityGesture(
                MagnifyGesture()
                    .onChanged { value in
                        let base = zoomAtPinchStart ?? zoom
                        zoomAtPinchStart = base
                        zoom = min(max(value.magnification * base, 0.3), 2)
                        hasManualZoom = true
                        lastPinchAt = .now
                    }
                    .onEnded { _ in
                        zoomAtPinchStart = nil
                        lastPinchAt = .now
                    }
            )
            .onAppear { adopt(viewport.size) }
            .onChange(of: viewport.size) { _, size in adopt(size) }
        }
        .background(.background.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The diagram should be wholly visible when it opens, whatever the window size.
    private func adopt(_ size: CGSize) {
        viewportSize = size
        guard !hasManualZoom else { return }
        zoom = fitZoom(for: size)
    }

    private func fitZoom(for size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        let content = layout.size
        guard content.width > 0, content.height > 0 else { return 1 }
        // Never enlarge past actual size; a small bundle should not be blown up.
        return min(1, max(0.3, min((size.width - 40) / content.width,
                                   (size.height - 40) / content.height)))
    }

    // MARK: Structure

    /// Categories keep their slice when collapsed, so the diagram does not jump about.
    private var visibleNodes: [AnatomyGraph.Node] {
        var result: [AnatomyGraph.Node] = []
        if let root = graph.root { result.append(root) }
        for category in graph.categories {
            result.append(category)
            if !collapsed.contains(category.key) {
                result += graph.children(of: category)
            }
        }
        return result
    }

    private var slices: [String: (start: Double, span: Double)] {
        let categories = graph.categories
        guard !categories.isEmpty else { return [:] }
        // A category's share of the circle follows how much it contains, with a floor so a
        // single-item category is still reachable.
        let weights = categories.map { max(2.0, Double(min(graph.children(of: $0).count, 40))) }
        let total = weights.reduce(0, +)
        var result: [String: (Double, Double)] = [:]
        var angle = -Double.pi / 2
        for (category, weight) in zip(categories, weights) {
            let span = weight / total * 2 * .pi
            result[category.key] = (angle, span)
            angle += span
        }
        return result
    }

    private func rawPosition(of node: AnatomyGraph.Node) -> CGPoint {
        switch node.role {
        case .application:
            return .zero
        case .category:
            guard let slice = slices[node.key] else { return .zero }
            return point(angle: slice.start + slice.span / 2, radius: categoryRadius)
        case .component, .overflow:
            guard let parent = parentCategory(of: node), let slice = slices[parent.key] else { return .zero }
            let siblings = graph.children(of: parent)
            let index = siblings.firstIndex { $0.id == node.id } ?? 0
            let count = max(siblings.count, 1)
            // Inset from the slice edges so neighbouring categories do not blend together.
            let usable = slice.span * 0.82
            let start = slice.start + (slice.span - usable) / 2
            let step = usable / Double(count)
            let angle = count == 1 ? slice.start + slice.span / 2 : start + (Double(index) + 0.5) * step
            // Spread a busy slice over concentric rings. Neighbours in the arc land at
            // different radii, which is what stops their labels from piling up.
            let rings = min(6, max(1, count / 7))
            let stagger = -CGFloat(index % rings) * 38
            return point(angle: angle, radius: memberRadius + stagger)
        }
    }

    private func parentCategory(of node: AnatomyGraph.Node) -> AnatomyGraph.Node? {
        graph.parent(of: node)
    }

    private func point(angle: Double, radius: CGFloat) -> CGPoint {
        CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
    }

    // MARK: Drawing

    private func draw(edges context: GraphicsContext, positions: [AnatomyGraph.Node.ID: CGPoint]) {
        let visible = Set(visibleNodes.map(\.id))
        let centre = graph.root.flatMap { positions[$0.id] } ?? .zero
        for edge in graph.edges where visible.contains(edge.from) && visible.contains(edge.to) {
            guard let from = positions[edge.from], let to = positions[edge.to] else { continue }
            var path = Path()
            path.move(to: from)
            // A gentle curve towards the centre reads better than a straight spoke.
            let control = CGPoint(x: (from.x + to.x) / 2 + (centre.x - (from.x + to.x) / 2) * 0.18,
                                  y: (from.y + to.y) / 2 + (centre.y - (from.y + to.y) / 2) * 0.18)
            path.addQuadCurve(to: to, control: control)
            let isActive = highlighted(edge)
            // With something active the rest of the web recedes, so the branch being read
            // is not lost among a hundred other lines.
            let colour: Color = isActive
                ? .accentColor
                : .secondary.opacity(activeNodeID == nil ? 0.28 : 0.1)
            context.stroke(path, with: .color(colour), lineWidth: isActive ? 1.8 : 1)
        }
    }

    private func highlighted(_ edge: AnatomyGraph.Edge) -> Bool {
        guard let active = activeNodeID else { return false }
        return edge.to == active || edge.from == active
    }

    private var selectedGraphNodeID: AnatomyGraph.Node.ID? {
        guard let selectedNodeID else { return nil }
        return graph.nodes.first { $0.componentID == selectedNodeID }?.id
    }

    private var activeNodeID: AnatomyGraph.Node.ID? { hovered ?? selectedGraphNodeID }

    /// The active node and its immediate neighbours, or `nil` when nothing is active.
    ///
    /// Computed once per pass rather than per node: a dense bundle draws well over a hundred
    /// nodes, and asking each of them to search the edge list would be quadratic.
    private var highlighted: Set<AnatomyGraph.Node.ID>? {
        guard let active = activeNodeID else { return nil }
        var ids: Set<AnatomyGraph.Node.ID> = [active]
        for edge in graph.edges {
            if edge.from == active { ids.insert(edge.to) }
            if edge.to == active { ids.insert(edge.from) }
        }
        return ids
    }

    /// True when something else is active, so this node should step back.
    private func isMuted(_ node: AnatomyGraph.Node, _ highlighted: Set<AnatomyGraph.Node.ID>?) -> Bool {
        guard let highlighted else { return false }
        return !highlighted.contains(node.id)
    }

    // MARK: Nodes

    @ViewBuilder
    private func nodeView(_ node: AnatomyGraph.Node, _ highlighted: Set<AnatomyGraph.Node.ID>?) -> some View {
        let isSelected = node.componentID != nil && node.componentID == selectedNodeID
        let isHovered = hovered == node.id
        let isMuted = isMuted(node, highlighted)
        let isActive = isHovered || isSelected
        Button {
            activate(node)
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    Circle()
                        .fill(isSelected ? AnyShapeStyle(.tint)
                              : (isHovered ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.background)))
                        .overlay(Circle().strokeBorder(
                            isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                            lineWidth: isActive ? 2 : (node.role == .application ? 2 : 1)))
                        .frame(width: diameter(node), height: diameter(node))
                        .shadow(color: .black.opacity(isHovered ? 0.3 : 0.12), radius: isHovered ? 5 : 2, y: 1)
                    Group {
                        if node.role == .overflow {
                            Text("+\(node.memberCount)").font(.caption.bold())
                        } else if let symbol = node.kind?.symbol {
                            Image(systemName: symbol).font(symbolFont(node))
                        } else {
                            Image(systemName: "circle.hexagongrid").font(symbolFont(node))
                        }
                    }
                    .foregroundStyle(isSelected ? AnyShapeStyle(.white)
                                     : (isHovered ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)))
                    if node.role == .category && collapsed.contains(node.key) {
                        Circle().strokeBorder(.tint, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                            .frame(width: diameter(node) + 7, height: diameter(node) + 7)
                    }
                }
                .scaleEffect(isHovered ? 1.14 : 1)
                VStack(spacing: 1) {
                    Text(node.title)
                        .font(node.role == .application ? .caption.bold() : .caption2)
                        .fontWeight(isActive ? .semibold : nil)
                        .lineLimit(1).truncationMode(.middle)
                        // The active node shows its whole name; a truncated one is of little
                        // use precisely when a person is trying to read it.
                        .frame(maxWidth: isActive ? 260 : 92)
                    if let subtitle = node.subtitle, node.role != .component {
                        Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                // An opaque backing so a label that overlaps its neighbours covers them
                // cleanly instead of blending into unreadable mush.
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(labelBacking(active: isActive), in: .rect(cornerRadius: 4))
            }
            // The label is set on the button's content, not on the button. Collapsing the
            // button itself into one accessibility element strips its press action, which
            // leaves the node readable by VoiceOver but impossible to activate.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel(node))
        }
        .buttonStyle(.plain)
        .opacity(isMuted ? 0.32 : 1)
        // The node under the pointer, and then the selected one, sit above the crowd.
        .zIndex(isHovered ? 3 : (isSelected ? 2 : (isMuted ? 0 : 1)))
        .animation(motion, value: isHovered)
        .animation(motion, value: isMuted)
        .onHover { hovered = $0 ? node.id : (hovered == node.id ? nil : hovered) }
        .help(tooltip(node))
        .contextMenu { contextMenu(node) }
        .accessibilityHint(node.role == .category ? "Collapses or expands this category."
                           : (node.role == .overflow ? "Draws the members this category is holding back."
                              : (node.componentID != nil ? "Shows this component in the inspector." : "")))
    }

    private func activate(_ node: AnatomyGraph.Node) {
        // Zooming with the pointer resting on a node must not also open the inspector.
        guard Date().timeIntervalSince(lastPinchAt) > 0.35 else { return }
        switch node.role {
        case .category:
            withAnimation(motion) {
                if collapsed.contains(node.key) { collapsed.remove(node.key) } else { collapsed.insert(node.key) }
            }
        case .component:
            selectedNodeID = node.componentID
        case .overflow:
            withAnimation(motion) {
                collapsed.remove(node.key)
                expandedCategories.insert(node.key)
            }
        case .application:
            selectedNodeID = nil
        }
    }

    @ViewBuilder
    private func contextMenu(_ node: AnatomyGraph.Node) -> some View {
        if let componentID = node.componentID {
            Button("Show in Inspector") { selectedNodeID = componentID }
            Button("Copy Relative Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(componentID, forType: .string)
            }
        } else if node.role == .category {
            Button(collapsed.contains(node.key) ? "Expand" : "Collapse") { activate(node) }
            if expandedCategories.contains(node.key) {
                Button("Show Fewer") {
                    withAnimation(motion) { _ = expandedCategories.remove(node.key) }
                }
            } else if graph.overflow(for: node) != nil {
                Button("Show All \(node.memberCount)") {
                    withAnimation(motion) { _ = expandedCategories.insert(node.key) }
                }
            }
        }
    }

    /// Area follows size on a log scale, so one huge framework cannot swamp the diagram.
    private func diameter(_ node: AnatomyGraph.Node) -> CGFloat {
        switch node.role {
        case .application: 62
        case .category: 42
        case .overflow: 30
        case .component:
            min(36, max(20, 20 + CGFloat(log2(Double(max(node.bytes, 1)))) * 0.62))
        }
    }

    /// Matches the diagram's own surface, so the backing reads as a gap rather than a chip.
    private func labelBacking(active: Bool) -> AnyShapeStyle {
        active ? AnyShapeStyle(.background) : AnyShapeStyle(.background.secondary.opacity(0.92))
    }

    private func symbolFont(_ node: AnatomyGraph.Node) -> Font {
        switch node.role {
        case .application: .title2
        case .category: .body
        default: .caption
        }
    }

    private func tooltip(_ node: AnatomyGraph.Node) -> String {
        let size = FileSize.string(node.bytes)
        return switch node.role {
        case .application: "\(node.title) · \(size)"
        case .category: "\(node.title) · \(node.memberCount) items · \(size)"
        case .overflow: node.subtitle == "Show all"
            ? "\(node.memberCount) further items, \(size). Click to draw them all."
            : "\(node.memberCount) further items, \(size). Too many to draw; the Components list holds them all."
        case .component: "\(node.key) · \(size)"
        }
    }

    private func accessibilityLabel(_ node: AnatomyGraph.Node) -> String {
        let size = FileSize.string(node.bytes)
        return switch node.role {
        case .application: "Application \(node.title), \(size)"
        case .category: "\(node.title) category, \(node.memberCount) \(node.memberCount == 1 ? "item" : "items"), \(size)"
            + (collapsed.contains(node.key) ? ", collapsed" : "")
        case .overflow: "\(node.memberCount) further items not drawn, \(size)"
            + (node.subtitle == "Show all" ? ", activate to draw them" : "")
        case .component: "\(node.title), \(node.subtitle ?? ""), \(size)"
        }
    }
}
