import Foundation

/// How the binaries in one application relate to each other.
///
/// A single binary's dependency list answers "what does this load". It cannot answer "who loads
/// this", "is this framework shipped twice" or "what does the whole application actually pull
/// in", because those are questions about the bundle, not about one file. This is that second
/// structure: every Mach-O in the bundle, the links between them, and the libraries outside the
/// bundle they reach for.
///
/// Apple's own frameworks are leaves by design. Following them would mean walking the entire
/// system, the answer would be the same for every application, and the reader learns nothing
/// from seeing AppKit's own dependencies here.
struct MachOBundleAnalysis: Sendable, Equatable {
    struct Node: Sendable, Equatable, Identifiable {
        enum Kind: String, Sendable {
            case bundleBinary = "In this application"
            case systemFramework = "Apple System Framework"
            case privateFramework = "Apple Private Framework"
            case systemLibrary = "Apple System Library"
            case external = "External Dependency"
            case unresolved = "Unresolved Dependency"

            var isInBundle: Bool { self == .bundleBinary }
        }

        /// The resolved path when there is one, otherwise the install name.
        let id: String
        let name: String
        let path: String?
        let kind: Kind
        let architectures: [String]
        let bytes: Int64
        /// `nil` where the file was not parsed, which is every Apple framework.
        let hasCodeSignature: Bool?
        let uuid: String?
        /// The bundle-relative component id, so a node can be opened in its own analysis.
        let componentID: String?
    }

    struct Edge: Sendable, Equatable {
        let from: Node.ID
        let to: Node.ID
        let isWeak: Bool
        /// The install name as the load command spells it, which is not the same as where it
        /// led. `@rpath/Sparkle.framework/Versions/B/Sparkle` and the file it resolved to are
        /// two halves of one answer, and an inspector that kept only the second could not show
        /// its working.
        let installName: String
        /// How the install name was followed, step by step.
        let resolution: [String]

        init(from: Node.ID, to: Node.ID, isWeak: Bool, installName: String = "",
             resolution: [String] = []) {
            self.from = from
            self.to = to
            self.isWeak = isWeak
            self.installName = installName
            self.resolution = resolution
        }
    }

    /// The same library shipped more than once inside one application.
    struct Duplicate: Sendable, Equatable, Identifiable {
        let name: String
        let copies: [Node]
        var id: String { name }
        /// Identical UUIDs mean the same build in two places; different ones mean two builds.
        var isSameBuild: Bool {
            let uuids = Set(copies.compactMap(\.uuid))
            return uuids.count == 1 && copies.allSatisfy { $0.uuid != nil }
        }
        var totalBytes: Int64 { copies.reduce(0) { $0 + $1.bytes } }
        /// What could be saved if the copies were shared rather than duplicated.
        var redundantBytes: Int64 { totalBytes - (copies.map(\.bytes).max() ?? 0) }
    }

    let nodes: [Node]
    let edges: [Edge]
    let issues: [String]
    /// True when the budget stopped the walk, so nothing here is presented as complete.
    let isTruncated: Bool

    private let byID: [Node.ID: Node]
    private let childEdges: [Node.ID: [Edge]]
    private let parentEdges: [Node.ID: [Edge]]

    init(nodes: [Node], edges: [Edge], issues: [String], isTruncated: Bool) {
        self.nodes = nodes
        self.edges = edges
        self.issues = issues
        self.isTruncated = isTruncated
        self.byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.childEdges = Dictionary(grouping: edges, by: \.from)
        self.parentEdges = Dictionary(grouping: edges, by: \.to)
    }

    static func == (lhs: MachOBundleAnalysis, rhs: MachOBundleAnalysis) -> Bool {
        lhs.nodes == rhs.nodes && lhs.edges == rhs.edges && lhs.issues == rhs.issues
            && lhs.isTruncated == rhs.isTruncated
    }

    func node(_ id: Node.ID) -> Node? { byID[id] }

    /// What this binary loads, in a stable order.
    func dependencies(of id: Node.ID) -> [(node: Node, isWeak: Bool)] {
        (childEdges[id] ?? [])
            .compactMap { edge in byID[edge.to].map { ($0, edge.isWeak) } }
            .sorted { ($0.0.kind.rawValue, $0.0.name) < ($1.0.kind.rawValue, $1.0.name) }
    }

    /// Which binaries in this application load it — the question a shared framework raises.
    func usedBy(_ id: Node.ID) -> [Node] {
        (parentEdges[id] ?? [])
            .compactMap { byID[$0.from] }
            .sorted { $0.name < $1.name }
    }

    /// One node of the dependency tree, resolved for display.
    ///
    /// The identity is the whole path to the node, not the file: the same framework legitimately
    /// appears under several parents, and collapsing those into one row would misrepresent the
    /// structure. A library already open higher in the same branch is marked rather than
    /// expanded again, which is what keeps a cycle from running away.
    struct TreeNode: Identifiable, Sendable, Equatable {
        let id: String
        let node: Node
        let isWeak: Bool
        /// True when this library already appears higher in the same branch.
        let isRepeat: Bool
        /// Children not shown because the depth limit was reached.
        let hiddenChildren: Int
        let children: [TreeNode]?
    }

    /// The dependency tree rooted at one binary, with cycles cut and depth bounded.
    func tree(from root: Node.ID, maximumDepth: Int = 6) -> TreeNode? {
        func build(_ id: Node.ID, path: String, isWeak: Bool, depth: Int, visited: Set<Node.ID>) -> TreeNode? {
            guard let node = byID[id] else { return nil }
            let identity = path.isEmpty ? id : path + "\u{1}" + id
            let children = dependencies(of: id)
            if visited.contains(id) {
                return TreeNode(id: identity, node: node, isWeak: isWeak, isRepeat: true,
                                hiddenChildren: 0, children: nil)
            }
            if children.isEmpty {
                return TreeNode(id: identity, node: node, isWeak: isWeak, isRepeat: false,
                                hiddenChildren: 0, children: nil)
            }
            if depth >= maximumDepth {
                return TreeNode(id: identity, node: node, isWeak: isWeak, isRepeat: false,
                                hiddenChildren: children.count, children: nil)
            }
            let resolved = children.compactMap {
                build($0.node.id, path: identity, isWeak: $0.isWeak, depth: depth + 1,
                      visited: visited.union([id]))
            }
            return TreeNode(id: identity, node: node, isWeak: isWeak, isRepeat: false,
                            hiddenChildren: 0, children: resolved.isEmpty ? nil : resolved)
        }
        return build(root, path: "", isWeak: false, depth: 0, visited: [])
    }

    /// Libraries the application ships more than once, largest waste first.
    ///
    /// The unit is the library bundle, not the file. Sparkle.framework contains an updater
    /// application and two XPC services alongside its own dylib; those are four binaries in one
    /// shipped framework, and reporting them as four copies of Sparkle would be nonsense. A
    /// duplicate is the same library bundle name appearing at two or more distinct paths.
    var duplicates: [Duplicate] {
        var containers: [String: Node] = [:]
        for node in nodes where node.kind.isInBundle {
            guard let path = node.path else { continue }
            let container = Self.libraryContainer(path)
            let principal = Self.principalName(of: container)
            let isPrincipal = (path as NSString).lastPathComponent == principal
            guard let existing = containers[container] else {
                containers[container] = node
                continue
            }
            // The framework's own dylib represents it; failing that, its largest binary does.
            let existingIsPrincipal = ((existing.path ?? "") as NSString).lastPathComponent == principal
            if isPrincipal || (!existingIsPrincipal && node.bytes > existing.bytes) {
                containers[container] = node
            }
        }
        return Dictionary(grouping: containers.keys) { (($0) as NSString).lastPathComponent }
            .filter { $0.value.count > 1 }
            .map { name, paths in
                Duplicate(name: name, copies: paths.compactMap { containers[$0] }.sorted { $0.bytes > $1.bytes })
            }
            .sorted { $0.redundantBytes > $1.redundantBytes }
    }

    /// The library bundle a binary belongs to: its innermost enclosing framework, or itself.
    private static func libraryContainer(_ path: String) -> String {
        var components: [String] = []
        for component in (path as NSString).pathComponents {
            components.append(component)
            if component.hasSuffix(".framework") { break }
        }
        guard components.last?.hasSuffix(".framework") == true else { return path }
        var remaining = (path as NSString).pathComponents.dropFirst(components.count)
        // A framework nested inside another is its own shipping unit.
        while let index = remaining.firstIndex(where: { $0.hasSuffix(".framework") }) {
            components.append(contentsOf: remaining[remaining.startIndex...index])
            remaining = remaining.dropFirst(remaining.distance(from: remaining.startIndex, to: index) + 1)
        }
        return NSString.path(withComponents: components)
    }

    /// `Sparkle.framework` is represented by the file named `Sparkle`.
    private static func principalName(of container: String) -> String {
        let name = (container as NSString).lastPathComponent
        return name.hasSuffix(".framework") ? String(name.dropLast(".framework".count)) : name
    }

    /// Bundle binaries that carry no signature of their own.
    var unsignedBundleBinaries: [Node] {
        nodes.filter { $0.kind.isInBundle && $0.hasCodeSignature == false }.sorted { $0.name < $1.name }
    }

    var bundleBinaryCount: Int { nodes.count { $0.kind.isInBundle } }
}

/// Builds the bundle-wide picture, one bounded walk at a time.
struct MachOBundleAnalyzer: Sendable {
    /// Ceilings, because Xcode ships thousands of binaries and an inspector may not hang on it.
    var maximumBinaries = 250
    var maximumDepth = 8

    /// - Parameters:
    ///   - entry: the binary the reader is looking at; always analysed, always the root.
    ///   - components: the bundle's other Mach-O components, when a bundle scan is available.
    ///     Supplying them is what makes "used by" answerable across the whole application.
    func analyze(entry: URL, components: [AnatomyNode] = [], inspectionRoot: URL? = nil) throws -> MachOBundleAnalysis {
        if let inspectionRoot, !MachODependencyResolver.contained(entry, in: inspectionRoot) {
            throw CocoaError(.fileReadNoPermission)
        }
        let entry = entry.standardizedFileURL
        var nodes: [String: MachOBundleAnalysis.Node] = [:]
        var edges: [MachOBundleAnalysis.Edge] = []
        var issues: [String] = []
        var analysed = Set<String>()
        var truncated = false

        // Bundle components are looked up by path so a dependency that resolves into the bundle
        // can be named with the id the rest of the app already uses for it.
        let componentIDs = Dictionary(
            components.filter { !$0.architectures.isEmpty }
                .map { ($0.url.standardizedFileURL.path, $0.id) },
            uniquingKeysWith: { first, _ in first })

        var queue: [(url: URL, depth: Int)] = [(entry, 0)]
        queue.append(contentsOf: components
            .filter { component in !component.architectures.isEmpty && component.url.standardizedFileURL != entry &&
                (inspectionRoot.map { root in MachODependencyResolver.contained(component.url, in: root) } ?? true) }
            .map { ($0.url.standardizedFileURL, 1) })

        var index = 0
        while index < queue.count {
            try Task.checkCancellation()
            let (url, depth) = queue[index]
            index += 1
            let path = url.path
            guard !analysed.contains(path) else { continue }
            guard analysed.count < maximumBinaries else {
                truncated = true
                break
            }
            analysed.insert(path)

            let binary: MachOBinary
            do {
                binary = try MachOInspector.details(at: url, inspectionRoot: inspectionRoot)
            } catch {
                issues.append("\(url.lastPathComponent): \(error.localizedDescription)")
                continue
            }
            guard let slice = binary.primarySlice else { continue }
            nodes[path] = .init(
                id: path, name: displayName(for: url), path: path, kind: .bundleBinary,
                architectures: binary.architectures, bytes: binary.fileSize,
                hasCodeSignature: slice.security.hasCodeSignature, uuid: slice.build.uuid,
                componentID: componentIDs[path])

            for dependency in slice.dependencies {
                let child: MachOBundleAnalysis.Node
                if let resolved = dependency.resolvedPath, dependency.classification == .embeddedFramework
                    || dependency.classification == .embeddedLibrary || dependency.classification == .external {
                    // Something real on disk: follow it, unless the budget or depth says stop.
                    let resolvedURL = URL(fileURLWithPath: resolved)
                    if depth < maximumDepth, !analysed.contains(resolved) {
                        queue.append((resolvedURL, depth + 1))
                    } else if depth >= maximumDepth {
                        truncated = true
                    }
                    child = nodes[resolved] ?? .init(
                        id: resolved, name: displayName(for: resolvedURL),
                        path: resolved,
                        kind: dependency.classification == .external ? .external : .bundleBinary,
                        architectures: [], bytes: 0, hasCodeSignature: nil, uuid: nil,
                        componentID: componentIDs[resolved])
                } else {
                    child = .init(id: dependency.installName, name: dependency.name, path: nil,
                                  kind: leafKind(dependency.classification), architectures: [],
                                  bytes: 0, hasCodeSignature: nil, uuid: nil, componentID: nil)
                }
                // A node already filled in by its own analysis is never replaced by a stub.
                if nodes[child.id] == nil || (nodes[child.id]?.architectures.isEmpty == true && !child.architectures.isEmpty) {
                    nodes[child.id] = child
                }
                if !edges.contains(where: { $0.from == path && $0.to == child.id }) {
                    edges.append(.init(from: path, to: child.id, isWeak: dependency.isWeak,
                                       installName: dependency.installName,
                                       resolution: dependency.resolution))
                }
            }
        }
        if index < queue.count { truncated = true }

        return MachOBundleAnalysis(nodes: nodes.values.sorted { $0.name < $1.name },
                                   edges: edges, issues: issues, isTruncated: truncated)
    }

    /// A framework is named by its bundle; everything else by its file.
    private func displayName(for url: URL) -> String {
        let components = url.pathComponents
        return components.first { $0.hasSuffix(".framework") } ?? url.lastPathComponent
    }

    private func leafKind(_ classification: MachOBinary.Dependency.Classification) -> MachOBundleAnalysis.Node.Kind {
        switch classification {
        case .systemFramework: .systemFramework
        case .privateFramework: .privateFramework
        case .systemLibrary: .systemLibrary
        case .external: .external
        case .embeddedFramework, .embeddedLibrary: .bundleBinary
        case .unresolved: .unresolved
        }
    }
}
