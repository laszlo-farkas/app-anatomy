import SwiftUI

/// How one binary sits in the application around it.
///
/// This is where a bundle viewer becomes an inspection tool. A dependency list says what a file
/// loads; this says which of the application's own binaries load *it*, whether the same
/// framework is shipped more than once, and what the whole chain looks like from here. Every
/// node that is a real file can be opened in its own analysis, so the chain is walkable.
///
/// The drawing is computed, never simulated: the same application must lay out the same way
/// every time it is opened, and a diagram that settles differently on each visit cannot be
/// recognised or discussed.
struct BinaryRelationshipsView: View {
    @Environment(ApplicationStore.self) private var store
    let currentPath: String
    let analysis: MachOBundleAnalysis?
    let isAnalysing: Bool
    let issue: String?
    let analyze: () -> Void
    let open: (URL) -> Void

    enum Mode: String, CaseIterable { case tree = "Tree", graph = "Graph" }

    @State private var mode: Mode = .tree
    @State private var expanded: Set<String> = []
    @State private var hovered: String?

    var body: some View {
        if let analysis {
            usedBy(analysis)
            structure(analysis)
            duplicates(analysis)
            unsigned(analysis)
            if !analysis.issues.isEmpty || analysis.isTruncated { limits(analysis) }
        } else {
            GroupBox("Relationships") {
                VStack(alignment: .leading, spacing: 10) {
                    if isAnalysing {
                        ProgressView("Following the dependencies…")
                    } else if let issue {
                        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    } else {
                        Text("Follow this binary's dependencies through the application: which of its binaries load each other, what is shipped twice, and where each link leads.")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("Analyze Dependencies", systemImage: "point.3.filled.connected.trianglepath.dotted", action: analyze)
                    }
                    Text("Apple's own frameworks are named but never walked into: their contents are the same for every application, and following them would mean walking the system.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Used by

    private func usedBy(_ analysis: MachOBundleAnalysis) -> some View {
        let users = analysis.usedBy(currentPath)
        return GroupBox("Used By (\(users.count))") {
            VStack(alignment: .leading, spacing: 8) {
                if users.isEmpty {
                    Text("No other binary in this application links it. It may still be loaded at runtime by name, which a static read cannot see.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(users) { node in
                        nodeRow(node)
                    }
                    Text("These are the binaries in this application whose load commands name this file.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func nodeRow(_ node: MachOBundleAnalysis.Node) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol(node.kind)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name).font(.callout)
                if let path = node.path {
                    Text(path).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            if let path = node.path, node.kind.isInBundle || node.kind == .external {
                // The same dependency seen from the application's side: who else links it, who
                // signed it, and what it in turn needs.
                Button("Show Relationship", systemImage: "point.3.connected.trianglepath.dotted") {
                    store.showInAnatomy(.file(at: path))
                }
                .buttonStyle(.link).font(.caption).labelStyle(.iconOnly)
                .help("Show this dependency in the Anatomy")
                Button("Open", systemImage: "cube.transparent") { open(URL(fileURLWithPath: path)) }
                    .buttonStyle(.link).font(.caption)
            }
        }
    }

    // MARK: - Tree and graph

    private func structure(_ analysis: MachOBundleAnalysis) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Picker("View", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                switch mode {
                case .tree: tree(analysis)
                case .graph: graph(analysis)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Dependencies of \(analysis.node(currentPath)?.name ?? "this binary")")
        }
    }

    /// The same structure as the diagram, for reading rather than looking.
    ///
    /// A tree is not a poor relation of the graph: it is keyboard-navigable, it reads in order
    /// for VoiceOver, and it is the only one of the two that works at any depth.
    @ViewBuilder
    private func tree(_ analysis: MachOBundleAnalysis) -> some View {
        if let root = analysis.tree(from: currentPath) {
            VStack(alignment: .leading, spacing: 4) {
                OutlineGroup(root, children: \.children) { item in
                    HStack(spacing: 6) {
                        Image(systemName: symbol(item.node.kind)).foregroundStyle(.secondary).font(.caption)
                        Text(item.node.name).font(.callout)
                        if item.isWeak { Text("weak").font(.caption).foregroundStyle(.secondary) }
                        if item.isRepeat { Text("shown above").font(.caption).foregroundStyle(.secondary) }
                        if item.hiddenChildren > 0 {
                            Text("\(item.hiddenChildren) more, past the depth shown")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if let path = item.node.path, item.node.kind.isInBundle || item.node.kind == .external {
                            Button("Open", systemImage: "cube.transparent") { open(URL(fileURLWithPath: path)) }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                }
                Text("A library already shown higher in the same branch is marked rather than expanded again, so a cycle cannot run away.")
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
            }
        }
    }

    private struct Diagram {
        let levels: [[MachOBundleAnalysis.Node]]
        let positions: [String: CGPoint]
        let edges: [MachOBundleAnalysis.Edge]
        let size: CGSize
        let hidden: Int
    }

    /// Columns by distance from this binary, each column in a stable order.
    private func diagram(_ analysis: MachOBundleAnalysis, maximumNodes: Int = 60, maximumDepth: Int = 3) -> Diagram {
        var levels: [[MachOBundleAnalysis.Node]] = []
        var placed: Set<String> = []
        var frontier = [currentPath]
        var hidden = 0
        var depth = 0
        while !frontier.isEmpty, depth <= maximumDepth {
            var level: [MachOBundleAnalysis.Node] = []
            var next: [String] = []
            for id in frontier where !placed.contains(id) {
                guard let node = analysis.node(id) else { continue }
                guard placed.count < maximumNodes else { hidden += 1; continue }
                placed.insert(id)
                level.append(node)
                next.append(contentsOf: analysis.dependencies(of: id).map(\.node.id))
            }
            if !level.isEmpty { levels.append(level.sorted { $0.name < $1.name }) }
            frontier = next
            depth += 1
        }
        let columnWidth: CGFloat = 230, rowHeight: CGFloat = 44
        var positions: [String: CGPoint] = [:]
        for (column, level) in levels.enumerated() {
            for (row, node) in level.enumerated() {
                positions[node.id] = CGPoint(x: 100 + CGFloat(column) * columnWidth,
                                             y: 30 + CGFloat(row) * rowHeight)
            }
        }
        let rows = levels.map(\.count).max() ?? 1
        let edges = analysis.edges.filter { positions[$0.from] != nil && positions[$0.to] != nil }
        return Diagram(levels: levels, positions: positions, edges: edges,
                       size: CGSize(width: 100 + CGFloat(max(levels.count, 1)) * columnWidth,
                                    height: 60 + CGFloat(rows) * rowHeight),
                       hidden: hidden)
    }

    private func graph(_ analysis: MachOBundleAnalysis) -> some View {
        let diagram = diagram(analysis)
        return VStack(alignment: .leading, spacing: 8) {
            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        for edge in diagram.edges {
                            guard let from = diagram.positions[edge.from], let to = diagram.positions[edge.to] else { continue }
                            var path = Path()
                            let start = CGPoint(x: from.x + 90, y: from.y + 14)
                            let end = CGPoint(x: to.x - 90, y: to.y + 14)
                            path.move(to: start)
                            path.addCurve(to: end,
                                          control1: CGPoint(x: start.x + 50, y: start.y),
                                          control2: CGPoint(x: end.x - 50, y: end.y))
                            context.stroke(path, with: .color(.secondary.opacity(edge.isWeak ? 0.25 : 0.5)),
                                           style: StrokeStyle(lineWidth: 1, dash: edge.isWeak ? [3, 3] : []))
                        }
                    }
                    .frame(width: diagram.size.width, height: diagram.size.height)
                    ForEach(diagram.levels.flatMap { $0 }) { node in
                        graphNode(node)
                            .position(x: (diagram.positions[node.id]?.x ?? 0), y: (diagram.positions[node.id]?.y ?? 0) + 14)
                    }
                }
                .frame(width: diagram.size.width, height: diagram.size.height)
                .padding(8)
            }
            .frame(height: min(max(diagram.size.height + 24, 180), 380))
            .background(.background.secondary)
            HStack(spacing: 14) {
                ForEach([MachOBundleAnalysis.Node.Kind.bundleBinary, .systemFramework, .external, .unresolved], id: \.self) { kind in
                    Label(kind.rawValue, systemImage: symbol(kind)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("A dashed line is a weak link. Columns are steps away from this binary; \(diagram.hidden > 0 ? "\(diagram.hidden) further nodes are not drawn" : "everything reachable within three steps is drawn"). Click a node to open its own analysis.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func graphNode(_ node: MachOBundleAnalysis.Node) -> some View {
        Button {
            if let path = node.path { open(URL(fileURLWithPath: path)) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol(node.kind)).font(.caption2)
                Text(node.name).font(.caption).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(width: 180, alignment: .leading)
            .background(node.id == currentPath ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.background),
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(
                node.id == currentPath ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                style: StrokeStyle(lineWidth: 1, dash: node.kind == .unresolved ? [3, 2] : [])))
        }
        .buttonStyle(.plain)
        .disabled(node.path == nil)
        .help(node.path ?? node.id)
        .onHover { hovered = $0 ? node.id : (hovered == node.id ? nil : hovered) }
    }

    // MARK: - Findings

    @ViewBuilder
    private func duplicates(_ analysis: MachOBundleAnalysis) -> some View {
        let duplicates = analysis.duplicates
        if !duplicates.isEmpty {
            GroupBox("Shipped More Than Once (\(duplicates.count))") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(duplicates) { duplicate in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(duplicate.name).font(.callout.weight(.medium))
                                Spacer(minLength: 0)
                                Text("\(duplicate.copies.count) copies · \(FileSize.string(duplicate.redundantBytes)) duplicated")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(duplicate.copies) { copy in
                                Text(copy.path ?? copy.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Text(duplicate.isSameBuild
                                 ? "The copies share a UUID, so they are the same build in more than one place."
                                 : "The copies do not share a UUID, so they are different builds.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("Shipping a framework in several places is normal for helper applications that must run on their own. It is listed because it is where an application's size often goes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func unsigned(_ analysis: MachOBundleAnalysis) -> some View {
        let unsigned = analysis.unsignedBundleBinaries
        if !unsigned.isEmpty {
            GroupBox("Binaries Without a Signature (\(unsigned.count))") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(unsigned.prefix(12)) { node in
                        Text(node.path ?? node.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    if unsigned.count > 12 {
                        Text("and \(unsigned.count - 12) more").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("These carry no LC_CODE_SIGNATURE of their own. Inside a signed application they are still covered by the outer signature's sealed resources; on their own they are not.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func limits(_ analysis: MachOBundleAnalysis) -> some View {
        GroupBox("Limits of This Walk") {
            VStack(alignment: .leading, spacing: 6) {
                if analysis.isTruncated {
                    Label("The walk stopped at its budget, so this picture is partial.", systemImage: "hourglass")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(analysis.issues.prefix(8), id: \.self) { issue in
                    Text(issue).font(.caption).foregroundStyle(.secondary)
                }
                if analysis.issues.count > 8 {
                    Text("and \(analysis.issues.count - 8) more").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func symbol(_ kind: MachOBundleAnalysis.Node.Kind) -> String {
        switch kind {
        case .bundleBinary: "cube.transparent"
        case .systemFramework, .privateFramework: "square.stack.3d.up"
        case .systemLibrary: "building.columns"
        case .external: "arrow.up.forward.square"
        case .unresolved: "questionmark.square.dashed"
        }
    }
}
