import Foundation

/// Fail-closed planning for a future private archive workspace. This type
/// performs no I/O, extraction, mounting, signature checks or execution.
/// Only regular files and directories are admitted in this first increment.
/// Links require a separate in-root graph validation before they can be
/// faithfully reconstructed; an incomplete bundle must not be called verified.
enum ArchiveEntryPolicy {
    enum Kind: Equatable, Sendable {
        case regularFile, directory, symbolicLink, unsupported
    }

    struct Entry: Equatable, Sendable {
        let path: String
        let kind: Kind
        let expandedBytes: UInt64
    }

    struct Limits: Equatable, Sendable {
        var entries = 20_000
        var nodes = 40_000
        var perFileBytes: UInt64 = 512 << 20
        var totalBytes: UInt64 = 2 << 30
        var pathBytes = 1024
        var componentBytes = 255
        var depth = 32
    }

    struct Plan: Equatable, Sendable {
        let entries: [Entry]
        let expandedBytes: UInt64
    }

    enum Rejection: Error, Equatable, Sendable {
        case invalidLimits, tooManyEntries, tooManyNodes, unsafePath
        case unsupportedEntry, duplicateOrAlias, pathTypeConflict, sizeLimit
    }

    private struct Node {
        let spelling: String
        let kind: Kind
        var explicit: Bool
    }

    /// Validate the complete index before any write. Normalized and case-folded
    /// aliases collide even on a case-sensitive target: archives must behave
    /// consistently across common macOS filesystems.
    static func plan(_ entries: [Entry], limits: Limits = Limits()) throws -> Plan {
        guard limits.entries > 0, limits.nodes > 0, limits.depth > 0,
              limits.pathBytes > 0, limits.componentBytes > 0,
              limits.perFileBytes > 0, limits.totalBytes > 0 else { throw Rejection.invalidLimits }
        guard entries.count <= limits.entries else { throw Rejection.tooManyEntries }
        var nodes: [String: Node] = [:]
        var total: UInt64 = 0
        var accepted: [Entry] = []
        for entry in entries {
            guard entry.kind == .regularFile || entry.kind == .directory else {
                throw Rejection.unsupportedEntry
            }
            guard entry.expandedBytes <= limits.perFileBytes,
                  entry.expandedBytes <= limits.totalBytes - total,
                  entry.kind != .directory || entry.expandedBytes == 0 else {
                throw Rejection.sizeLimit
            }
            total += entry.expandedBytes
            let parts = try components(entry, limits: limits)
            for index in parts.indices {
                let spelling = parts.prefix(index + 1).joined(separator: "/")
                let key = collisionKey(spelling)
                let explicit = index == parts.count - 1
                let kind = explicit ? entry.kind : .directory
                if var node = nodes[key] {
                    guard node.spelling.utf8.elementsEqual(spelling.utf8) else {
                        throw Rejection.duplicateOrAlias
                    }
                    guard node.kind == kind else { throw Rejection.pathTypeConflict }
                    if explicit {
                        guard !node.explicit else { throw Rejection.duplicateOrAlias }
                        node.explicit = true
                        nodes[key] = node
                    }
                } else {
                    guard nodes.count < limits.nodes else { throw Rejection.tooManyNodes }
                    nodes[key] = Node(spelling: spelling, kind: kind, explicit: explicit)
                }
            }
            accepted.append(Entry(path: parts.joined(separator: "/"), kind: entry.kind,
                                  expandedBytes: entry.expandedBytes))
        }
        return Plan(entries: accepted, expandedBytes: total)
    }

    private static func components(_ entry: Entry, limits: Limits) throws -> [String] {
        var raw = entry.path
        guard !raw.isEmpty, raw.utf8.count <= limits.pathBytes,
              !raw.hasPrefix("/"), !raw.contains("\\"), !raw.contains(":"),
              !raw.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || CharacterSet.illegalCharacters.contains($0)
              }) else { throw Rejection.unsafePath }
        if raw.hasSuffix("/") && entry.kind == .directory { raw.removeLast() }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.count <= limits.depth,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." &&
                  $0.utf8.count <= limits.componentBytes }) else { throw Rejection.unsafePath }
        return parts
    }

    private static func collisionKey(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }
}
