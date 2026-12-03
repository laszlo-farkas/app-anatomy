import Foundation

/// The entitlements report as text: for a review, a release note, or a build pipeline.
///
/// Like the signature and privacy exports, the JSON is a written-down schema rather than the
/// internal model encoded directly. Something in continuous integration will read these keys,
/// and a field renamed during a refactor should not break somebody's build.
///
/// Every format keeps both levels. The interpreted capability is there for a person, and the raw
/// key and value are there beside it for the one who wants to check the interpretation — an
/// export that carried only the pretty version would hide exactly the part that is verifiable.
enum EntitlementsExport {
    static let schema = "appanatomy.entitlements/1"

    // MARK: - JSON

    static func json(_ inspection: EntitlementsInspection) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(Report(inspection)), as: UTF8.self)
    }

    /// One entitlement as JSON, for the copy command on a single row.
    static func json(_ entitlement: InspectedEntitlement) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(Entry(entitlement)), as: UTF8.self)
    }

    /// A component's entitlements as a property list, in the form `codesign` would accept back.
    ///
    /// Regenerated from the parsed values rather than echoed, so what is copied is what this
    /// build actually read. A value it could not read is omitted and named in a comment above
    /// the list, because writing a placeholder into a plist somebody might feed to a tool would
    /// be worse than leaving it out and saying so.
    static func plist(_ component: EntitlementsComponent) -> String {
        var unreadable: [String] = []
        var values: [String: Any] = [:]
        for entitlement in component.entitlements {
            if let value = propertyList(entitlement.value) {
                values[entitlement.key] = value
            } else {
                unreadable.append(entitlement.key)
            }
        }
        let data = try? PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        let xml = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        guard !unreadable.isEmpty else { return xml }
        return "<!-- Omitted, value not readable by this build: \(unreadable.joined(separator: ", ")) -->\n" + xml
    }

    private static func propertyList(_ value: PlistValue) -> Any? {
        switch value {
        case .string(let text): text
        case .boolean(let flag): flag
        case .number(let number): Int(number) ?? Double(number) ?? number
        case .data(let data): data
        case .date(let date): date
        case .array(let values):
            values.compactMap(propertyList).count == values.count ? values.compactMap(propertyList) : nil
        case .dictionary(let values):
            values.compactMapValues(propertyList).count == values.count ? values.compactMapValues(propertyList) : nil
        case .unknown: nil
        }
    }

    // MARK: - Text

    /// A few lines somebody can paste into a message without reformatting them.
    static func summary(_ inspection: EntitlementsInspection) -> String {
        let counts = inspection.summary
        var lines = ["\(inspection.name) — signed capabilities, not granted permissions"]
        if let main = inspection.main {
            let overview = main.overview
            lines.append("App Sandbox: \(overview.sandbox.rawValue), Hardened Runtime: \(main.hardenedRuntime.rawValue)")
            lines.append("Network: outgoing \(overview.networkClient.rawValue.lowercased()), incoming \(overview.networkServer.rawValue.lowercased())")
            lines.append("User selected files: \(overview.userSelectedFiles)")
        }
        lines.append("Entitlements: \(counts.totalEntitlements) across \(counts.components) component\(counts.components == 1 ? "" : "s") (\(counts.distinctKeys) distinct keys, \(counts.unknownKeys) with no catalog entry)")
        lines.append("Application groups: \(counts.applicationGroups), keychain groups: \(counts.keychainGroups), temporary exceptions: \(counts.temporaryExceptions)")
        lines.append("Security relevant capabilities: \(counts.securityRelevant)")
        for relationship in inspection.sharedRelationships {
            lines.append("  \(relationship.kind.rawValue) \(relationship.identifier): \(relationship.members.count) components")
        }
        return lines.joined(separator: "\n")
    }

    static func text(_ inspection: EntitlementsInspection) -> String {
        var out: [String] = ["\(inspection.name) — Entitlements", inspection.url.path, ""]
        out.append("An entitlement is a capability sealed into a signature. It does not show that")
        out.append("the person using this Mac granted anything, or that the application used it.")
        out.append("")

        // Listed when there is something to say: entitlements read, or a reason there are none
        // beyond the ordinary one of carrying none.
        for component in inspection.components where !component.entitlements.isEmpty
            || !component.wasRead {
            out.append("\(component.path == "." ? component.name : component.path) — \(component.kind.rawValue)")
            out.append("  Entitlements: \(component.summary)")
            if let absence = component.determination.absence {
                out.append("    \(absence.explanation)")
            }
            if let issue = component.issue { out.append("  Issue: \(issue)") }
            var category: EntitlementCategory?
            for entitlement in component.entitlements {
                if entitlement.category != category {
                    category = entitlement.category
                    out.append("  \(entitlement.category.rawValue)")
                }
                out.append("    \(entitlement.displayName): \(entitlement.state.rawValue)")
                out.append("      \(entitlement.key) = \(entitlement.rawDisplay)")
            }
            out.append("")
        }

        if !inspection.sharedRelationships.isEmpty {
            out.append("Shared capabilities")
            for relationship in inspection.sharedRelationships {
                out.append("  \(relationship.kind.rawValue) \(relationship.identifier)")
                for member in relationship.members {
                    out.append("    \(member == "." ? "the application itself" : member)")
                }
            }
            out.append("")
        }

        if !inspection.observations.isEmpty {
            out.append("Observations — statements, not findings")
            for observation in inspection.observations {
                out.append("  [\(observation.tone.rawValue)] \(observation.title)")
                out.append("    \(observation.evidence)")
            }
            out.append("")
        }

        if !inspection.issues.isEmpty {
            out.append("Not established")
            for issue in inspection.issues { out.append("  \(issue)") }
            out.append("")
        }

        out.append("There is no entitlement score here, and there will not be one.")
        return out.joined(separator: "\n")
    }

    // MARK: - Markdown

    static func markdown(_ inspection: EntitlementsInspection) -> String {
        var out = ["# Entitlements — \(inspection.name)", "", "`\(inspection.url.path)`", ""]
        out.append("An entitlement is a capability the signature carries. It is not proof that the person using this Mac granted a permission, and not proof that the application ever used the capability.")
        out.append("")

        let counts = inspection.summary
        out.append("## Summary")
        out.append("")
        out.append("| Field | Value |")
        out.append("| --- | --- |")
        if let main = inspection.main {
            let overview = main.overview
            out.append("| App Sandbox | \(overview.sandbox.rawValue) |")
            out.append("| Hardened Runtime | \(main.hardenedRuntime.rawValue) |")
            out.append("| Outgoing connections | \(overview.networkClient.rawValue) |")
            out.append("| Incoming connections | \(overview.networkServer.rawValue) |")
            out.append("| User selected files | \(overview.userSelectedFiles) |")
        }
        out.append("| Components | \(counts.components)\(inspection.truncated ? " (partial)" : "") |")
        out.append("| Entitlements | \(counts.totalEntitlements) |")
        out.append("| Distinct keys | \(counts.distinctKeys) |")
        out.append("| Keys with no catalog entry | \(counts.unknownKeys) |")
        out.append("| Application groups | \(counts.applicationGroups) |")
        out.append("| Keychain groups | \(counts.keychainGroups) |")
        out.append("| Temporary sandbox exceptions | \(counts.temporaryExceptions) |")
        out.append("| Security relevant | \(counts.securityRelevant) |")
        out.append("")
        out.append("Counts, not a score. Whether a capability matters depends on what the application is.")
        out.append("")

        for component in inspection.components where !component.entitlements.isEmpty {
            out.append("## \(component.path == "." ? component.name : component.path)")
            out.append("")
            out.append("\(component.kind.rawValue) · Entitlements \(component.summary) · Hardened Runtime \(component.hardenedRuntime.rawValue.lowercased())")
            if let absence = component.determination.absence {
                out.append("")
                out.append(absence.explanation)
            }
            out.append("")
            out.append("| Capability | State | Key | Value |")
            out.append("| --- | --- | --- | --- |")
            for entitlement in component.entitlements {
                out.append("| \(entitlement.displayName) | \(entitlement.state.rawValue) | `\(entitlement.key)` | \(escape(entitlement.rawDisplay)) |")
            }
            out.append("")
        }

        if !inspection.sharedRelationships.isEmpty {
            out.append("## Shared capabilities")
            out.append("")
            out.append("| Kind | Identifier | Components |")
            out.append("| --- | --- | --- |")
            for relationship in inspection.sharedRelationships {
                out.append("| \(relationship.kind.rawValue) | `\(relationship.identifier)` | \(relationship.members.map { $0 == "." ? "app" : $0 }.joined(separator: ", ")) |")
            }
            out.append("")
        }

        if !inspection.observations.isEmpty {
            out.append("## Observations")
            out.append("")
            out.append("An observation is not a vulnerability.")
            out.append("")
            for observation in inspection.observations {
                out.append("- **\(observation.title)** (\(observation.tone.rawValue)). \(observation.evidence)")
            }
            out.append("")
        }

        if !inspection.issues.isEmpty {
            out.append("## Not established")
            out.append("")
            for issue in inspection.issues { out.append("- \(issue)") }
            out.append("")
        }

        out.append("Generated by App Anatomy · \(inspection.inspectedAt.formatted(date: .abbreviated, time: .standard))")
        return out.joined(separator: "\n")
    }

    /// Markdown for a difference between two builds.
    static func markdown(_ comparison: EntitlementsComparison) -> String {
        var out = ["# Entitlement changes", "",
                   "`\(comparison.leftName)` → `\(comparison.rightName)`", ""]
        guard comparison.hasDifferences else {
            out.append("No differences in the entitlements of the two.")
            return out.joined(separator: "\n")
        }
        for (title, rows) in [("Added", comparison.added), ("Removed", comparison.removed),
                              ("Changed", comparison.changed)] where !rows.isEmpty {
            out.append("## \(title)")
            out.append("")
            for row in rows {
                switch row.kind {
                case .added: out.append("- `+ \(row.field)` = \(escape(row.after ?? ""))")
                case .removed: out.append("- `- \(row.field)` = \(escape(row.before ?? ""))")
                case .changed: out.append("- `\(row.field)`: \(escape(row.before ?? "none")) → \(escape(row.after ?? "none"))")
                case .unchanged: break
                }
            }
            out.append("")
        }
        let capabilities = comparison.capabilityChanges.filter { $0.kind == .changed }
        if !capabilities.isEmpty {
            out.append("## Capabilities")
            out.append("")
            out.append("| Capability | \(comparison.leftName) | \(comparison.rightName) |")
            out.append("| --- | --- | --- |")
            for row in capabilities {
                out.append("| \(row.field) | \(row.before ?? "—") | \(row.after ?? "—") |")
            }
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }

    // MARK: - The written-down schema

    private struct Report: Encodable {
        let schema: String
        let application: String
        let path: String
        let bundleIdentifier: String?
        let version: String?
        let inspectedAt: Date
        let truncated: Bool
        let note: String
        let summary: Summary
        let components: [Component]
        let notInspected: NotInspected?
        let relationships: [Relationship]
        let observations: [Observation]
        let issues: [String]

        init(_ inspection: EntitlementsInspection) {
            let counts = inspection.summary
            schema = EntitlementsExport.schema
            application = inspection.name
            path = inspection.url.path
            bundleIdentifier = inspection.bundleIdentifier
            version = inspection.version
            inspectedAt = inspection.inspectedAt
            truncated = inspection.truncated
            note = "Entitlements are capabilities carried by a code signature. They are not evidence of a granted permission, and not evidence of use."
            summary = Summary(counts)
            components = inspection.components.map(Component.init)
            notInspected = inspection.nonCodeComponents.isEmpty
                ? nil : NotInspected(components: inspection.nonCodeComponents)
            relationships = inspection.relationships.map(Relationship.init)
            observations = inspection.observations.map(Observation.init)
            issues = inspection.issues
        }
    }

    private struct Summary: Encodable {
        let components: Int
        let componentsWithEntitlements: Int
        let totalEntitlements: Int
        let distinctKeys: Int
        let knownKeys: Int
        let unknownKeys: Int
        let securityRelevant: Int
        let applicationGroups: Int
        let keychainGroups: Int
        let temporaryExceptions: Int
        let sharedRelationships: Int

        init(_ counts: EntitlementsSummary) {
            components = counts.components
            componentsWithEntitlements = counts.componentsWithEntitlements
            totalEntitlements = counts.totalEntitlements
            distinctKeys = counts.distinctKeys
            knownKeys = counts.knownKeys
            unknownKeys = counts.unknownKeys
            securityRelevant = counts.securityRelevant
            applicationGroups = counts.applicationGroups
            keychainGroups = counts.keychainGroups
            temporaryExceptions = counts.temporaryExceptions
            sharedRelationships = counts.sharedRelationships
        }
    }

    /// Not a per-component field: a resource directory gets no entitlement row at all. What it
    /// gets is a mention here, so a reader can see that the scan was narrowed and why.
    private struct NotInspected: Encodable {
        let reason = "The component bears no executable, and entitlements are sealed into a code signature."
        let components: [String]
    }

    private struct Component: Encodable {
        let path: String
        let name: String
        let kind: String
        let hardenedRuntime: String
        let teamIdentifier: String?
        let sandbox: String
        /// The answer itself: a list where one was read — including an empty one — and a reason
        /// where none was. A document reader can tell "carries none" from "could not be read"
        /// without knowing anything about App Anatomy's internals.
        let entitlements: Determination<[Entry]>
        let issue: String?

        init(_ component: EntitlementsComponent) {
            path = component.path
            name = component.name
            kind = component.kind.rawValue
            hardenedRuntime = component.hardenedRuntime.rawValue
            teamIdentifier = component.teamIdentifier
            sandbox = component.state(of: EntitlementCatalog.sandboxKey).rawValue
            entitlements = component.determination.map { $0.map(Entry.init) }
            issue = component.issue
        }
    }

    private struct Entry: Codable {
        let key: String
        let displayName: String
        let category: String
        let state: String
        let classification: String
        let known: Bool
        let securityRelevant: Bool
        let valueType: String
        /// The value as a reader would see it, which is stable across builds.
        let value: String
        /// The strings it names, where it names any.
        let values: [String]
        let meaning: String?
        let securityContext: String?
        let valueIssue: String?
        let source: String

        init(_ entitlement: InspectedEntitlement) {
            key = entitlement.key
            displayName = entitlement.displayName
            category = entitlement.category.rawValue
            state = entitlement.state.rawValue
            classification = entitlement.classification.rawValue
            known = entitlement.isKnown
            securityRelevant = entitlement.securityRelevant
            valueType = entitlement.valueKind
            value = entitlement.rawDisplay
            values = entitlement.values
            meaning = entitlement.meaning
            securityContext = entitlement.securityContext
            valueIssue = entitlement.valueMismatch
            source = entitlement.evidence.source.rawValue
        }
    }

    private struct Relationship: Encodable {
        let kind: String
        let identifier: String
        let members: [String]
        let entitlementKey: String
        let shared: Bool
        let meaning: String

        init(_ relationship: EntitlementRelationship) {
            kind = relationship.kind.rawValue
            identifier = relationship.identifier
            members = relationship.members
            entitlementKey = relationship.entitlementKey
            shared = relationship.isShared
            meaning = relationship.kind.meaning
        }
    }

    private struct Observation: Encodable {
        let tone: String
        let title: String
        let evidence: String
        let component: String?
        let category: String?

        init(_ observation: EntitlementObservation) {
            tone = observation.tone.rawValue
            title = observation.title
            evidence = observation.evidence
            component = observation.component
            category = observation.category?.rawValue
        }
    }
}
