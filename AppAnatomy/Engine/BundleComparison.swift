import Foundation

/// What changed between two bundles.
///
/// The useful comparison is almost never "are these different" — every rebuild changes every
/// byte. It is which of the things a person cares about moved: the version, the size, the
/// frameworks added or dropped, a new XPC service, a privacy manifest that appeared, a
/// component that stopped being signed.
///
/// Both sides are analysed the same way by the same code, so a difference reported here is a
/// difference between the bundles and not between two ways of looking at them.
struct BundleComparison: Sendable {
    /// One field that moved, or one component that appeared or went away.
    struct Change: Sendable, Identifiable {
        enum Kind: String, Sendable {
            case added = "Added", removed = "Removed", changed = "Changed", unchanged = "Unchanged"

            var symbol: String {
                switch self {
                case .added: "plus.circle"
                case .removed: "minus.circle"
                case .changed: "arrow.left.arrow.right.circle"
                case .unchanged: "equal.circle"
                }
            }
        }

        /// The area the change belongs to, so a long list can be read in sections.
        enum Group: String, Sendable, CaseIterable {
            case identity = "Identity"
            case size = "Size"
            case components = "Components"
            case integrations = "Integrations"
            case privacy = "Privacy"
            case security = "Security"
            case technology = "Technology"
        }

        let group: Group
        let field: String
        let before: String?
        let after: String?
        let kind: Kind
        var id: String { "\(group.rawValue)\u{1}\(field)\u{1}\(before ?? "")\u{1}\(after ?? "")" }
    }

    let leftName: String
    let rightName: String
    let leftBytes: Int64
    let rightBytes: Int64
    let changes: [Change]

    var differences: [Change] { changes.filter { $0.kind != .unchanged } }
    var hasDifferences: Bool { !differences.isEmpty }

    func differences(in group: Change.Group) -> [Change] {
        differences.filter { $0.group == group }
    }

    /// How much bigger or smaller the right side is. Signed on purpose: "grew by 33 MB" and
    /// "shrank by 33 MB" are different facts and a magnitude alone loses which one happened.
    var sizeDelta: Int64 { rightBytes - leftBytes }

    /// Content digests for each side, keyed by component path.
    ///
    /// Empty by default. Hashing two whole applications to answer a question the reader has not
    /// asked is exactly the cost this feature refuses to impose by default, so the comparison
    /// works without them and says more when they are supplied.
    struct Digests: Sendable {
        var left: [String: BundleContentHash.Digest] = [:]
        var right: [String: BundleContentHash.Digest] = [:]
        static let none = Digests()

        var isEmpty: Bool { left.isEmpty && right.isEmpty }
    }

    /// Whether the comparison was given digests, so the interface can say which question it is
    /// answering: "the version changed" or "the bytes changed".
    let hasContentDigests: Bool

    static func compare(_ left: BundleAnatomy, _ right: BundleAnatomy,
                        digests: Digests = .none) -> BundleComparison {
        var changes: [Change] = []

        func field(_ group: Change.Group, _ name: String, _ before: String?, _ after: String?) {
            let kind: Change.Kind = switch (before, after) {
            case let (a?, b?) where a == b: .unchanged
            case (nil, nil): .unchanged
            case (nil, _?): .added
            case (_?, nil): .removed
            default: .changed
            }
            changes.append(.init(group: group, field: name, before: before, after: after, kind: kind))
        }

        /// Two sets of names, reported as what appeared and what went away.
        ///
        /// Names rather than paths: a framework that moved from `PlugIns` to `Frameworks` is
        /// the same framework, and reporting it as one removal and one addition would be true
        /// of the paths and misleading about the bundle.
        func set(_ group: Change.Group, _ name: String, _ before: [String], _ after: [String]) {
            let old = Set(before), new = Set(after)
            for gone in old.subtracting(new).sorted() {
                changes.append(.init(group: group, field: name, before: gone, after: nil, kind: .removed))
            }
            for arrived in new.subtracting(old).sorted() {
                changes.append(.init(group: group, field: name, before: nil, after: arrived, kind: .added))
            }
        }

        field(.identity, "Bundle Identifier", left.identity.bundleIdentifier, right.identity.bundleIdentifier)
        field(.identity, "Version", left.identity.version, right.identity.version)
        field(.identity, "Build", left.identity.build, right.identity.build)
        field(.identity, "Bundle Type", left.kind.rawValue, right.kind.rawValue)
        field(.identity, "Minimum macOS", left.metadata?.minimumSystemVersion, right.metadata?.minimumSystemVersion)
        field(.identity, "Main Executable", left.mainExecutable?.name, right.mainExecutable?.name)
        field(.identity, "Launch Behavior", left.metadata?.launchBehavior.rawValue,
              right.metadata?.launchBehavior.rawValue)

        field(.size, "Bundle Size",
              FileSize.string(left.totalBytes),
              FileSize.string(right.totalBytes))
        field(.size, "Files", left.fileCount.formatted(), right.fileCount.formatted())
        for type in BundleComponentType.presentationOrder {
            let before = left.structure.first { $0.type == type }
            let after = right.structure.first { $0.type == type }
            guard before != nil || after != nil else { continue }
            field(.size, type.plural,
                  before.map { "\($0.count) · \(FileSize.string($0.bytes))" },
                  after.map { "\($0.count) · \(FileSize.string($0.bytes))" })
        }

        // Components are compared by name within their type, so "a framework was added" does
        // not also read as "a bundle was removed" when something was reclassified.
        for type in BundleComponentType.presentationOrder where type != .mainExecutable {
            set(.components, type.rawValue,
                left.components.filter { $0.type == type }.map(\.name),
                right.components.filter { $0.type == type }.map(\.name))
        }
        // Components present on both sides. Absence and arrival are covered above; this is the
        // third thing a release diff has to answer — what stayed and changed underneath.
        for name in Set(left.components.map(\.name)).intersection(right.components.map(\.name)).sorted() {
            guard let before = left.components.first(where: { $0.name == name }),
                  let after = right.components.first(where: { $0.name == name }) else { continue }
            if let a = before.version, let b = after.version, a != b {
                changes.append(.init(group: .components, field: "\(name) version",
                                     before: a, after: b, kind: .changed))
            }
            if before.bytes != after.bytes {
                changes.append(.init(group: .components, field: "\(name) size",
                                     before: FileSize.string(before.bytes),
                                     after: FileSize.string(after.bytes),
                                     kind: .changed))
            }
            // A digest is the only thing that separates "rebuilt with the same version" from
            // "untouched", and it is the only one of these three answers that costs anything —
            // so it is here when the reader asked for it and absent when they did not.
            if let a = digests.left[before.id], let b = digests.right[after.id] {
                changes.append(.init(
                    group: .components, field: "\(name) contents",
                    before: a.short, after: b.short,
                    kind: a.hex == b.hex ? .unchanged : .changed))
            }
            if before.signing?.teamID != after.signing?.teamID,
               before.signing != nil || after.signing != nil {
                changes.append(.init(group: .security, field: "\(name) team",
                                     before: before.signing?.teamID, after: after.signing?.teamID,
                                     kind: .changed))
            }
        }

        set(.integrations, "URL Scheme", left.urlSchemes, right.urlSchemes)
        set(.integrations, "File Type", left.fileExtensions, right.fileExtensions)
        set(.integrations, "Exported Type", (left.metadata?.exportedTypes ?? []).map(\.identifier),
            (right.metadata?.exportedTypes ?? []).map(\.identifier))
        set(.integrations, "Imported Type", (left.metadata?.importedTypes ?? []).map(\.identifier),
            (right.metadata?.importedTypes ?? []).map(\.identifier))
        set(.integrations, "Localization", left.resources.localizations.map(\.code),
            right.resources.localizations.map(\.code))

        set(.privacy, "Privacy Manifest", left.resources.privacyManifests.map(\.owner),
            right.resources.privacyManifests.map(\.owner))
        set(.privacy, "Usage Description", (left.metadata?.privacyDeclarations ?? []).map(\.key),
            (right.metadata?.privacyDeclarations ?? []).map(\.key))

        field(.security, "Signing Identifier", left.identity.signingIdentifier, right.identity.signingIdentifier)
        field(.security, "Team Identifier", left.identity.teamIdentifier, right.identity.teamIdentifier)
        field(.security, "Architectures", left.allArchitectures.joined(separator: ", "),
              right.allArchitectures.joined(separator: ", "))
        set(.security, "Privileged Helper", left.metadata?.privilegedExecutables ?? [],
            right.metadata?.privilegedExecutables ?? [])
        set(.security, "Unsigned Component", left.unsignedComponents.map(\.name),
            right.unsignedComponents.map(\.name))

        set(.technology, "Runtime", left.runtimes.map(\.kind.rawValue), right.runtimes.map(\.kind.rawValue))
        set(.technology, "Duplicate", left.duplicates.map(\.name), right.duplicates.map(\.name))
        set(.technology, "Executable Script", left.executableScripts.map(\.path),
            right.executableScripts.map(\.path))

        return BundleComparison(
            leftName: left.identity.name, rightName: right.identity.name,
            leftBytes: left.totalBytes, rightBytes: right.totalBytes, changes: changes,
            hasContentDigests: !digests.isEmpty)
    }

    /// The comparison as Markdown, for a release note or a pull request.
    func markdown() -> String {
        var lines = ["# \(leftName) → \(rightName)", ""]
        let delta = sizeDelta
        lines.append("Bundle size \(FileSize.string(leftBytes)) → "
                     + "\(FileSize.string(rightBytes)) "
                     + "(\(delta >= 0 ? "+" : "−")\(FileSize.string(abs(delta))))")
        lines.append("")
        guard hasDifferences else {
            lines.append("No differences were found in the compared fields.")
            return lines.joined(separator: "\n")
        }
        for group in Change.Group.allCases {
            let entries = differences(in: group)
            guard !entries.isEmpty else { continue }
            lines.append("## \(group.rawValue)")
            lines.append("")
            for change in entries {
                switch change.kind {
                case .added: lines.append("- **\(change.field)** added: \(change.after ?? "")")
                case .removed: lines.append("- **\(change.field)** removed: \(change.before ?? "")")
                case .changed, .unchanged:
                    lines.append("- **\(change.field)**: \(change.before ?? "none") → \(change.after ?? "none")")
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
