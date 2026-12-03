import Foundation

/// The bundle's components arranged for visual presentation.
///
/// This is structure only: which nodes exist and what connects to what. Geometry belongs to
/// the view, so the same graph can be drawn several ways. The node identity of a component
/// is its bundle-relative `AnatomyNode` id, which is what lets a click in the diagram select
/// the same component the tree and the live process list refer to.
///
/// Large bundles are bounded rather than truncated silently: each category keeps its biggest
/// members and, when it has more, gains an overflow node that states how many are not drawn.
struct AnatomyGraph: Sendable {
    struct Node: Identifiable, Sendable, Equatable {
        enum Role: Sendable, Equatable {
            case application
            case category
            case component
            /// Stands for the members a category did not draw.
            case overflow
        }

        let role: Role
        /// The category title, the component's bundle-relative id, or the bundle name.
        let key: String
        let title: String
        let subtitle: String?
        let kind: AnatomyNode.Kind?
        let bytes: Int64
        /// How many components this node stands for: 1 for a component, N for a category.
        let memberCount: Int

        /// Distinct across roles, so a category can never collide with a bundle path.
        var id: String {
            switch role {
            case .application: "app"
            case .category: "category\u{1}\(key)"
            case .component: "component\u{1}\(key)"
            case .overflow: "overflow\u{1}\(key)"
            }
        }

        /// The `AnatomyNode` to reveal in the inspector, or `nil` for a grouping node.
        var componentID: String? { role == .component ? key : nil }
    }

    struct Edge: Sendable, Equatable {
        let from: Node.ID
        let to: Node.ID
    }

    let nodes: [Node]
    let edges: [Edge]

    /// Adjacency resolved once, at construction.
    ///
    /// Answering "who are this node's children" by filtering the edge list and then finding
    /// each child in the node array is quadratic, and the view asks it for every node on
    /// every pass. On a 493-node diagram that measured close to five seconds of main-thread
    /// work per layout, which is long enough for the window to ignore a click entirely.
    private let childrenByParent: [Node.ID: [Node]]
    private let parentByChild: [Node.ID: Node]

    init(nodes: [Node], edges: [Edge]) {
        self.nodes = nodes
        self.edges = edges
        let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var children: [Node.ID: [Node]] = [:]
        var parents: [Node.ID: Node] = [:]
        for edge in edges {
            if let child = byID[edge.to] { children[edge.from, default: []].append(child) }
            if let parent = byID[edge.from] { parents[edge.to] = parent }
        }
        self.childrenByParent = children
        self.parentByChild = parents
    }

    var root: Node? { nodes.first { $0.role == .application } }

    func children(of node: Node) -> [Node] { childrenByParent[node.id] ?? [] }

    /// The node this one hangs off, or `nil` for the application at the centre.
    func parent(of node: Node) -> Node? { parentByChild[node.id] }

    /// Categories in the order they are presented, biggest first.
    var categories: [Node] { nodes.filter { $0.role == .category } }

    var isEmpty: Bool { categories.isEmpty }

    /// Categories still holding back members, and whether asking again would reveal more.
    func overflow(for category: Node) -> Node? {
        children(of: category).first { $0.role == .overflow }
    }

    /// Builds the graph from a completed report.
    ///
    /// - Parameters:
    ///   - maximumPerCategory: how many members a category may draw before the rest are
    ///     folded into an overflow node. Keeps a bundle with thousands of components legible
    ///     and bounded rather than unusable.
    ///   - fullyExpanded: categories the reader has asked to see in full, by title.
    ///   - expandedMaximum: the ceiling that still applies to an expanded category. Drawing
    ///     every one of Xcode's 3,783 frameworks would produce thousands of overlapping
    ///     labels and thousands of views, so a category that large keeps an overflow node
    ///     which says plainly that the rest cannot be drawn.
    static func build(from report: AnatomyReport,
                      maximumPerCategory: Int = 18,
                      fullyExpanded: Set<String> = [],
                      expandedMaximum: Int = 400) -> AnatomyGraph {
        let components = (report.root.children ?? []).flatMap(\.components)
        let mainExecutableID = report.metadata?.executable.map { "Contents/MacOS/\($0)" }

        var nodes: [Node] = []
        var edges: [Edge] = []

        let application = Node(
            role: .application,
            key: report.root.url.lastPathComponent,
            title: report.root.url.lastPathComponent,
            subtitle: report.metadata?.identifier,
            kind: .application,
            bytes: report.root.bytes,
            memberCount: components.count
        )
        nodes.append(application)

        // The declared main executable is shown on its own, as the brief's sketch does.
        var grouped: [(title: String, members: [AnatomyNode])] = []
        if let mainExecutableID, let main = components.first(where: { $0.id == mainExecutableID }) {
            grouped.append((Category.mainExecutable, [main]))
        }
        var remaining = components.filter { $0.id != mainExecutableID }
        for title in Category.ordered {
            let members = remaining.filter { Category.title(for: $0.kind) == title }
            guard !members.isEmpty else { continue }
            grouped.append((title, members))
            remaining.removeAll { member in members.contains { $0.id == member.id } }
        }

        for group in grouped {
            // Biggest first: size is the most useful ordering when scanning a diagram.
            let sorted = group.members.sorted {
                $0.bytes == $1.bytes
                    ? $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
                    : $0.bytes > $1.bytes
            }
            let category = Node(
                role: .category,
                key: group.title,
                title: group.title,
                subtitle: "\(sorted.count) \(sorted.count == 1 ? "item" : "items")",
                kind: sorted.first?.kind,
                bytes: sorted.reduce(0) { $0 + $1.bytes },
                memberCount: sorted.count
            )
            nodes.append(category)
            edges.append(Edge(from: application.id, to: category.id))

            let isExpanded = fullyExpanded.contains(group.title)
            let limit = isExpanded ? expandedMaximum : maximumPerCategory
            for member in sorted.prefix(limit) {
                let node = Node(
                    role: .component,
                    key: member.id,
                    title: member.url.lastPathComponent,
                    subtitle: member.architectures.isEmpty
                        ? member.kind.rawValue : member.architectures.joined(separator: ", "),
                    kind: member.kind,
                    bytes: member.bytes,
                    memberCount: 1
                )
                nodes.append(node)
                edges.append(Edge(from: category.id, to: node.id))
            }

            let hidden = sorted.count - min(sorted.count, limit)
            if hidden > 0 {
                let overflow = Node(
                    role: .overflow,
                    key: group.title,
                    title: "\(hidden) more",
                    // Expanded and still over the ceiling means clicking again cannot help.
                    subtitle: isExpanded ? "Too many to draw" : "Show all",
                    kind: nil,
                    bytes: sorted.dropFirst(limit).reduce(0) { $0 + $1.bytes },
                    memberCount: hidden
                )
                nodes.append(overflow)
                edges.append(Edge(from: category.id, to: overflow.id))
            }
        }

        return AnatomyGraph(nodes: nodes, edges: edges)
    }

    enum Category {
        static let mainExecutable = "Main Executable"

        /// Presentation order, chosen so the parts users ask about first come first.
        static let ordered = [
            "Helper Apps", "XPC Services", "Plug-ins", "Frameworks",
            "Dynamic Libraries", "Static Libraries", "Other Executables",
        ]

        static func title(for kind: AnatomyNode.Kind) -> String? {
            switch kind {
            case .application: "Helper Apps"
            case .xpcService: "XPC Services"
            case .plugin: "Plug-ins"
            case .framework: "Frameworks"
            case .library: "Dynamic Libraries"
            case .staticLibrary: "Static Libraries"
            case .executable: "Other Executables"
            default: nil
            }
        }
    }
}
