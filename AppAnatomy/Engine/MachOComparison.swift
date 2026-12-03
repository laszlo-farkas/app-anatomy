import Foundation

/// What changed between two binaries.
///
/// The useful comparison is almost never "are these files different" — a rebuild changes every
/// byte. It is which of the things a developer cares about moved: the architectures shipped, the
/// minimum system, the frameworks added or dropped, and where the size went.
struct MachOComparison: Sendable, Equatable {
    struct Change: Sendable, Equatable, Identifiable {
        enum Kind: String, Sendable {
            case added = "Added", removed = "Removed", changed = "Changed", unchanged = "Unchanged"
        }

        let field: String
        let before: String?
        let after: String?
        let kind: Kind
        var id: String { "\(field)\u{1}\(before ?? "")\u{1}\(after ?? "")" }
    }

    let leftName: String
    let rightName: String
    let changes: [Change]

    var differences: [Change] { changes.filter { $0.kind != .unchanged } }
    var hasDifferences: Bool { !differences.isEmpty }

    static func compare(_ left: MachOBinary, _ right: MachOBinary,
                        leftName: String, rightName: String) -> MachOComparison {
        var changes: [Change] = []

        func compare(_ field: String, _ before: String?, _ after: String?) {
            let kind: Change.Kind
            switch (before, after) {
            case let (a?, b?) where a == b: kind = .unchanged
            case (nil, _?): kind = .added
            case (_?, nil): kind = .removed
            default: kind = .changed
            }
            changes.append(.init(field: field, before: before, after: after, kind: kind))
        }

        let sizeDelta = right.fileSize - left.fileSize
        changes.append(.init(
            field: "File Size",
            before: FileSize.string(left.fileSize),
            after: FileSize.string(right.fileSize)
                + (sizeDelta == 0 ? "" : " (\(sizeDelta > 0 ? "+" : "-")\(FileSize.string(abs(sizeDelta))))"),
            kind: sizeDelta == 0 ? .unchanged : .changed))

        compare("Architectures", left.architectures.joined(separator: ", "), right.architectures.joined(separator: ", "))
        compare("Type", left.primarySlice?.header.fileType.title, right.primarySlice?.header.fileType.title)
        compare("Platform", left.primarySlice?.platform, right.primarySlice?.platform)
        compare("Minimum OS", left.primarySlice?.minimumOS, right.primarySlice?.minimumOS)
        compare("SDK", left.primarySlice?.sdk, right.primarySlice?.sdk)
        compare("Source Version", left.primarySlice?.build.sourceVersion, right.primarySlice?.build.sourceVersion)
        compare("UUID", left.primarySlice?.build.uuid, right.primarySlice?.build.uuid)
        compare("Position Independent", left.primarySlice.map { $0.security.isPositionIndependent ? "Yes" : "No" },
                right.primarySlice.map { $0.security.isPositionIndependent ? "Yes" : "No" })
        compare("Swift", left.primarySlice?.runtime.swift.rawValue, right.primarySlice?.runtime.swift.rawValue)

        // Dependencies are compared by install name, which is the identity dyld itself uses.
        let before = Set(left.primarySlice?.dependencies.map(\.installName) ?? [])
        let after = Set(right.primarySlice?.dependencies.map(\.installName) ?? [])
        for name in after.subtracting(before).sorted() {
            changes.append(.init(field: "Linked Library", before: nil, after: name, kind: .added))
        }
        for name in before.subtracting(after).sorted() {
            changes.append(.init(field: "Linked Library", before: name, after: nil, kind: .removed))
        }

        // Segment sizes, which is where a size change is actually explained.
        let leftSegments = Dictionary(uniqueKeysWithValues: (left.primarySlice?.segments ?? []).map { ($0.name, $0.fileSize) })
        let rightSegments = Dictionary(uniqueKeysWithValues: (right.primarySlice?.segments ?? []).map { ($0.name, $0.fileSize) })
        for name in Set(leftSegments.keys).union(rightSegments.keys).sorted() {
            let before = leftSegments[name], after = rightSegments[name]
            guard before != after else { continue }
            changes.append(.init(
                field: "Segment \(name)",
                before: before.map { FileSize.string(Int64($0)) },
                after: after.map { FileSize.string(Int64($0)) },
                kind: before == nil ? .added : (after == nil ? .removed : .changed)))
        }

        compare("Symbol Table Entries", left.primarySlice?.symbols.map { "\($0.total)" },
                right.primarySlice?.symbols.map { "\($0.total)" })

        return MachOComparison(leftName: leftName, rightName: rightName, changes: changes)
    }
}
