import Foundation

/// A planning-only extension for real macOS bundles containing framework and
/// signing symlinks. No filesystem access. Create all directories/regular files
/// first and symlinks last in a private workspace when reconstruction is added.
enum ArchiveContainedLinkPolicy {
    struct Entry: Equatable, Sendable {
        let metadata: ArchiveEntryPolicy.Entry
        let target: String?

        init(_ metadata: ArchiveEntryPolicy.Entry, target: String? = nil) {
            self.metadata = metadata
            self.target = target
        }
    }

    struct Link: Equatable, Sendable {
        let path: String
        let rawTarget: String
        let resolvedTarget: String
    }

    struct Plan: Equatable, Sendable {
        let entries: [Entry]
        let links: [Link]
        let expandedBytes: UInt64
    }

    enum Rejection: Error, Equatable, Sendable {
        case unexpectedTarget, invalidLink, outsideBundle, missingTarget
        case notDirectory, alias, cyclicOrExcessive
    }

    private struct Node {
        let path: String
        let kind: ArchiveEntryPolicy.Kind
        let target: String?
    }

    static func plan(_ entries: [Entry], limits: ArchiveEntryPolicy.Limits = .init()) throws -> Plan {
        // Treat symlinks as leaf files for the structural validator. This
        // rejects any member that would write through a link in either order.
        let placeholders = try entries.map { entry -> ArchiveEntryPolicy.Entry in
            let meta = entry.metadata
            if meta.kind == .symbolicLink {
                guard let target = entry.target, !target.isEmpty, target.utf8.count <= limits.pathBytes,
                      UInt64(target.utf8.count) == meta.expandedBytes else { throw Rejection.invalidLink }
                _ = try targetParts(target, limits: limits)
                return .init(path: meta.path, kind: .regularFile, expandedBytes: meta.expandedBytes)
            }
            guard entry.target == nil else { throw Rejection.unexpectedTarget }
            return meta
        }
        let index = try ArchiveEntryPolicy.plan(placeholders, limits: limits)
        let normalized = zip(entries, index.entries).map { source, checked in
            Entry(.init(path: checked.path, kind: source.metadata.kind,
                        expandedBytes: checked.expandedBytes), target: source.target)
        }
        var nodes: [String: Node] = [:]
        for entry in normalized {
            let path = entry.metadata.path
            let parts = path.split(separator: "/").map(String.init)
            for i in parts.indices {
                let name = parts.prefix(i + 1).joined(separator: "/")
                if i == parts.count - 1 {
                    nodes[name] = Node(path: name, kind: entry.metadata.kind, target: entry.target)
                } else if nodes[name] == nil {
                    nodes[name] = Node(path: name, kind: .directory, target: nil)
                }
            }
        }
        var links: [Link] = []
        for entry in normalized where entry.metadata.kind == .symbolicLink {
            let source = entry.metadata.path.split(separator: "/").map(String.init)
            guard let index = source.firstIndex(where: { $0.lowercased().hasSuffix(".app") }),
                  index < source.count - 1 else { throw Rejection.outsideBundle }
            let boundary = Array(source.prefix(index + 1))
            var visited = Set<String>()
            var hops = 0
            let resolved = try resolve(try targetParts(entry.target!, limits: limits),
                                       from: Array(source.dropLast()), boundary: boundary,
                                       nodes: nodes, visited: &visited, hops: &hops, limits: limits)
            links.append(.init(path: entry.metadata.path, rawTarget: entry.target!,
                               resolvedTarget: resolved.joined(separator: "/")))
        }
        try rejectDirectoryCycles(nodes, links: links)
        return Plan(entries: normalized, links: links, expandedBytes: index.expandedBytes)
    }

    /// Recursive tree scanners must not encounter a directory cycle through
    /// aliases. Include physical parent/child edges and every directory link,
    /// then use an iterative topological check (no recursive tree walk).
    private static func rejectDirectoryCycles(_ nodes: [String: Node], links: [Link]) throws {
        var incoming: [String: Int] = [:]
        var edges: [String: [String]] = [:]
        for node in nodes.values where node.kind == .directory { incoming[node.path] = 0 }
        func parent(_ path: String) -> String {
            path.split(separator: "/").dropLast().joined(separator: "/")
        }
        func add(_ from: String, _ to: String) {
            guard incoming[from] != nil, incoming[to] != nil else { return }
            edges[from, default: []].append(to)
            incoming[to, default: 0] += 1
        }
        for directory in Array(incoming.keys) {
            add(parent(directory), directory)
        }
        for link in links where nodes[link.resolvedTarget]?.kind == .directory {
            add(parent(link.path), link.resolvedTarget)
        }
        var ready = incoming.compactMap { $0.value == 0 ? $0.key : nil }
        var removed = 0
        while let node = ready.popLast() {
            removed += 1
            for target in edges[node] ?? [] {
                incoming[target, default: 0] -= 1
                if incoming[target] == 0 { ready.append(target) }
            }
        }
        guard removed == incoming.count else { throw Rejection.cyclicOrExcessive }
    }

    private static func targetParts(_ raw: String, limits: ArchiveEntryPolicy.Limits) throws -> [String] {
        guard !raw.isEmpty, raw.utf8.count <= limits.pathBytes,
              !raw.hasPrefix("/"), !raw.contains("\\"), !raw.contains(":"),
              !raw.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || CharacterSet.illegalCharacters.contains($0)
              }) else { throw Rejection.invalidLink }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= limits.depth, parts.allSatisfy({
            !$0.isEmpty && $0.utf8.count <= limits.componentBytes
        }) else { throw Rejection.invalidLink }
        return parts
    }

    private static func at(_ parts: [String], nodes: [String: Node]) throws -> Node {
        let path = parts.joined(separator: "/")
        guard let node = nodes[path] else { throw Rejection.missingTarget }
        guard node.path.utf8.elementsEqual(path.utf8) else { throw Rejection.alias }
        return node
    }

    /// Keep POSIX order: resolve a link before interpreting the following "..".
    /// A target that temporarily leaves its enclosing app is refused, even if it
    /// would eventually return. A file cannot serve as an intermediate directory.
    private static func resolve(_ parts: [String], from parent: [String], boundary: [String],
                                nodes: [String: Node], visited: inout Set<String>, hops: inout Int,
                                limits: ArchiveEntryPolicy.Limits) throws -> [String] {
        var current = parent
        for part in parts {
            guard try at(current, nodes: nodes).kind == .directory else { throw Rejection.notDirectory }
            if part == "." { continue }
            if part == ".." {
                guard current.count > boundary.count else { throw Rejection.outsideBundle }
                current.removeLast()
                continue
            }
            current.append(part)
            guard current.count <= limits.depth else { throw Rejection.cyclicOrExcessive }
            let node = try at(current, nodes: nodes)
            if let target = node.target {
                guard hops < 64, visited.insert(node.path).inserted else {
                    throw Rejection.cyclicOrExcessive
                }
                hops += 1
                current = try resolve(try targetParts(target, limits: limits),
                                      from: Array(current.dropLast()), boundary: boundary,
                                      nodes: nodes, visited: &visited, hops: &hops, limits: limits)
                visited.remove(node.path)
            }
        }
        _ = try at(current, nodes: nodes)
        return current
    }
}
