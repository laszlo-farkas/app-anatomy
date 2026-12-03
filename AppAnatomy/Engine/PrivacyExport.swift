import Foundation

/// The privacy report as text: for a review, a release note, or a build pipeline.
///
/// Like the signature export, the JSON is a written-down schema rather than the internal model
/// encoded directly, because something in continuous integration will read these keys and a field
/// renamed during a refactor should not break somebody's build. The four layers stay four fields.
/// Nothing collapses a declaration and a permission into one "access", in any format — that would
/// undo in the output what the whole feature does in the model.
enum PrivacyExport {
    static let schema = "appanatomy.privacy/1"

    static func json(_ inspection: PrivacyInspection) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(Report(inspection)), as: UTF8.self)
    }

    /// A few lines somebody can paste into a message without reformatting them.
    static func summary(_ inspection: PrivacyInspection) -> String {
        let counts = inspection.summary
        var lines = ["\(inspection.name) — privacy declarations, not permissions"]
        lines.append("Declarations: \(counts.declarations), capabilities: \(counts.capabilities)")
        lines.append("Permissions: \(counts.grantedPermissions) granted, \(counts.deniedPermissions) denied, \(counts.unknownPermissions) unknown")
        lines.append("Observed runtime access: \(counts.observedActivity)")
        lines.append("Privacy manifests: \(counts.manifests) across \(counts.components) component\(counts.components == 1 ? "" : "s")")
        if counts.manifests > 0 {
            lines.append("Tracking declared: \(inspection.aggregate.declaresTracking ? "yes, by \(inspection.aggregate.trackingDeclaredBy.joined(separator: ", "))" : "no")")
            lines.append("Tracking domains: \(counts.trackingDomains), collected data types: \(counts.collectedDataTypes), required-reason APIs: \(counts.requiredReasonAPIs)")
        }
        for summary in inspection.declaredCategories {
            lines.append("  \(summary.category.rawValue): declaration \(summary.declarationState.summary.lowercased()), capability \(summary.capabilityState == .available ? "available" : "not detected"), permission \(summary.permission.state.summaryLabel.lowercased()), activity \(summary.activity.state.rawValue.lowercased())")
        }
        return lines.joined(separator: "\n")
    }

    static func markdown(_ inspection: PrivacyInspection) -> String {
        var out = ["# Privacy — \(inspection.name)", "", "`\(inspection.url.path)`", ""]
        out.append("Declaration, capability, permission and activity are four different things. This report keeps them apart and never infers one from another.")
        out.append("")

        let counts = inspection.summary
        out.append("## Privacy summary")
        out.append("")
        out.append("| Field | Value |")
        out.append("| --- | --- |")
        out.append("| Declarations | \(counts.declarations) |")
        out.append("| Capabilities | \(counts.capabilities) |")
        out.append("| Granted permissions | \(counts.grantedPermissions) |")
        out.append("| Denied permissions | \(counts.deniedPermissions) |")
        out.append("| Unknown permissions | \(counts.unknownPermissions) |")
        out.append("| Observed runtime access | \(counts.observedActivity) |")
        out.append("| Components inspected | \(counts.components)\(inspection.truncated ? " (partial)" : "") |")
        out.append("| Privacy manifests | \(counts.manifests) |")
        out.append("")
        out.append("There is no privacy score here, and there will not be one.")
        out.append("")

        out.append("## Categories")
        out.append("")
        for summary in inspection.categories {
            out.append("### \(summary.category.rawValue)")
            out.append("")
            out.append("- Declaration: \(summary.declarationState.rawValue)")
            if let description = summary.primaryUsageDescription {
                out.append("- Usage description: \"\(description)\"")
            }
            for declaration in summary.declarations {
                out.append("  - `\(declaration.key)` — \(declaration.component == "." ? "the application" : declaration.component)")
            }
            for variant in summary.variants {
                out.append("  - \(variant.name): \(variant.state)\(variant.deprecated ? " (legacy key)" : "")")
            }
            out.append("- Capability: \(summary.capabilityState.rawValue)")
            for capability in summary.capabilities {
                out.append("  - `\(capability.key)`\(capability.values.isEmpty ? "" : " — \(capability.values.joined(separator: ", "))")")
            }
            for fact in summary.facts {
                out.append("- \(fact.label): \(fact.values.joined(separator: ", "))")
            }
            out.append("- Permission: \(summary.permission.state.rawValue) (source: \(summary.permission.source.rawValue))")
            out.append("- Activity: \(summary.activity.state.rawValue)")
            out.append("")
        }

        if !inspection.manifests.isEmpty {
            out.append("## Privacy manifests")
            out.append("")
            for manifest in inspection.manifests {
                out.append("### \(manifest.component == "." ? "Main app" : manifest.component)")
                out.append("")
                out.append("`\(manifest.path)`")
                out.append("")
                out.append("- Tracking: \(manifest.tracking.map { $0 ? "Declared" : "Not declared" } ?? "Not stated")")
                if !manifest.trackingDomains.isEmpty {
                    out.append("- Tracking domains: \(manifest.trackingDomains.joined(separator: ", "))")
                }
                for type in manifest.collectedDataTypes {
                    out.append("- \(type.displayName) (\(type.group)) — linked to user: \(type.linkedToUser ? "yes" : "no"), used for tracking: \(type.usedForTracking ? "yes" : "no")\(type.purposes.isEmpty ? "" : ", purposes: \(type.purposes.joined(separator: ", "))")")
                }
                for api in manifest.requiredReasonAPIs {
                    out.append("- \(api.displayName): \(api.reasons.map(\.code).joined(separator: ", "))")
                    for reason in api.reasons {
                        out.append("  - `\(reason.code)` — \(reason.explanation ?? "no description in this build's catalog")")
                    }
                }
                if !manifest.unknownKeys.isEmpty {
                    out.append("- Unrecognised keys kept as written: \(manifest.unknownKeys.joined(separator: ", "))")
                }
                if let issue = manifest.issue { out.append("- Issue: \(issue)") }
                out.append("")
            }
            out.append("A manifest is what a developer wrote down. It is not evidence of what the code does.")
            out.append("")
        }

        if !inspection.observations.isEmpty {
            out.append("## Observations")
            out.append("")
            for observation in inspection.observations {
                out.append("- **\(observation.title)** (\(observation.tone.rawValue)) — \(observation.evidence)")
            }
            out.append("")
        }

        if !inspection.evidence.isEmpty {
            out.append("## Evidence")
            out.append("")
            for piece in inspection.evidence {
                let key = piece.key.map { "`\($0)`" } ?? "—"
                out.append("- \(piece.kind.rawValue) · \(piece.source.rawValue) · \(piece.location ?? "—") · \(key) — \(piece.detail)")
            }
            out.append("")
        }

        if !inspection.issues.isEmpty {
            out.append("## What could not be read")
            out.append("")
            for issue in inspection.issues { out.append("- \(issue)") }
            out.append("")
        }

        out.append("Inspected \(inspection.inspectedAt.formatted(date: .abbreviated, time: .standard)).")
        return out.joined(separator: "\n")
    }

    // MARK: - Schema

    private struct Report: Encodable {
        let schema: String
        let path: String
        let name: String
        let bundleIdentifier: String?
        let version: String?
        let summary: Counts
        let categories: [Category]
        let components: [Component]
        let manifests: [Manifest]
        let aggregate: Aggregate
        let observations: [Note]
        let evidence: [Piece]
        let issues: [String]
        let partial: Bool
        let inspectedAt: Date

        struct Counts: Encodable {
            let declarations, capabilities, grantedPermissions, deniedPermissions: Int
            let unknownPermissions, observedRuntimeAccess, components, manifests: Int
            let trackingDomains, collectedDataTypes, requiredReasonAPIs: Int
        }

        struct Category: Encodable {
            let category: String
            let declaration: String
            let capability: String
            let permission: String
            let permissionSource: String
            let activity: String
            let activitySource: String
            let declarations: [Declaration]
            let capabilities: [Capability]
            let variants: [Variant]
            let facts: [Fact]
        }

        struct Declaration: Encodable {
            let key: String
            let usageDescription: String
            let component: String
            let known: Bool
            let deprecated: Bool
            let replacementKey: String?
            let availability: String
            let source: String
        }

        struct Capability: Encodable {
            let key: String
            let displayName: String
            let values: [String]
            let component: String
        }

        struct Variant: Encodable {
            let name: String
            let key: String
            let declared: Bool
        }

        struct Fact: Encodable {
            let label: String
            let values: [String]
            let component: String
        }

        struct Component: Encodable {
            let path: String
            let name: String
            let kind: String
            let bundleIdentifier: String?
        }

        struct Manifest: Encodable {
            let path: String
            let component: String
            let componentKind: String
            let tracking: Bool?
            let trackingDomains: [String]
            let collectedDataTypes: [DataType]
            let requiredReasonAPIs: [API]
            let unknownKeys: [String]
            let issue: String?
        }

        struct DataType: Encodable {
            let identifier: String
            let displayName: String
            let group: String
            let linkedToUser: Bool
            let usedForTracking: Bool
            let purposes: [String]
            let known: Bool
        }

        struct API: Encodable {
            let identifier: String
            let displayName: String
            let reasons: [Reason]
            let known: Bool
        }

        struct Reason: Encodable {
            let code: String
            let explanation: String?
        }

        struct Aggregate: Encodable {
            let trackingDeclaredBy: [String]
            let trackingDomains: [String: [String]]
            let collectedDataTypes: [String: [String]]
            let requiredReasonAPIs: [String: [String]]
            let componentsWithoutManifest: [String]
        }

        struct Note: Encodable {
            let tone: String
            let title: String
            let evidence: String
            let category: String?
        }

        struct Piece: Encodable {
            let kind: String
            let source: String
            let location: String?
            let key: String?
            let value: String?
            let detail: String
        }

        init(_ inspection: PrivacyInspection) {
            let counts = inspection.summary
            schema = PrivacyExport.schema
            path = inspection.url.path
            name = inspection.name
            bundleIdentifier = inspection.bundleIdentifier
            version = inspection.version
            summary = Counts(declarations: counts.declarations, capabilities: counts.capabilities,
                             grantedPermissions: counts.grantedPermissions,
                             deniedPermissions: counts.deniedPermissions,
                             unknownPermissions: counts.unknownPermissions,
                             observedRuntimeAccess: counts.observedActivity,
                             components: counts.components, manifests: counts.manifests,
                             trackingDomains: counts.trackingDomains,
                             collectedDataTypes: counts.collectedDataTypes,
                             requiredReasonAPIs: counts.requiredReasonAPIs)
            categories = inspection.categories.map { summary in
                Category(category: summary.category.rawValue,
                         declaration: summary.declarationState.rawValue,
                         capability: summary.capabilityState.rawValue,
                         permission: summary.permission.state.rawValue,
                         permissionSource: summary.permission.source.rawValue,
                         activity: summary.activity.state.rawValue,
                         activitySource: summary.activity.source.rawValue,
                         declarations: summary.declarations.map {
                             Declaration(key: $0.key, usageDescription: $0.usageDescription,
                                         component: $0.component, known: $0.isKnown,
                                         deprecated: $0.deprecated, replacementKey: $0.replacementKey,
                                         availability: $0.availability.rawValue,
                                         source: $0.evidence.location ?? "")
                         },
                         capabilities: summary.capabilities.map {
                             Capability(key: $0.key, displayName: $0.displayName, values: $0.values,
                                        component: $0.component)
                         },
                         variants: summary.variants.map {
                             Variant(name: $0.name, key: $0.key, declared: $0.declared)
                         },
                         facts: summary.facts.map {
                             Fact(label: $0.label, values: $0.values, component: $0.component)
                         })
            }
            components = inspection.components.map {
                Component(path: $0.path, name: $0.name, kind: $0.kind.rawValue,
                          bundleIdentifier: $0.bundleIdentifier)
            }
            manifests = inspection.manifests.map { manifest in
                Manifest(path: manifest.path, component: manifest.component,
                         componentKind: manifest.componentKind.rawValue, tracking: manifest.tracking,
                         trackingDomains: manifest.trackingDomains,
                         collectedDataTypes: manifest.collectedDataTypes.map {
                             DataType(identifier: $0.identifier, displayName: $0.displayName,
                                      group: $0.group, linkedToUser: $0.linkedToUser,
                                      usedForTracking: $0.usedForTracking, purposes: $0.purposes,
                                      known: $0.isKnown)
                         },
                         requiredReasonAPIs: manifest.requiredReasonAPIs.map { api in
                             API(identifier: api.identifier, displayName: api.displayName,
                                 reasons: api.reasons.map { Reason(code: $0.code, explanation: $0.explanation) },
                                 known: api.isKnown)
                         },
                         unknownKeys: manifest.unknownKeys, issue: manifest.issue)
            }
            aggregate = Aggregate(trackingDeclaredBy: inspection.aggregate.trackingDeclaredBy,
                                  trackingDomains: inspection.aggregate.trackingDomains,
                                  collectedDataTypes: inspection.aggregate.collectedDataTypes,
                                  requiredReasonAPIs: inspection.aggregate.requiredReasonAPIs,
                                  componentsWithoutManifest: inspection.aggregate.componentsWithoutManifest)
            observations = inspection.observations.map {
                Note(tone: $0.tone.rawValue, title: $0.title, evidence: $0.evidence,
                     category: $0.category?.rawValue)
            }
            evidence = inspection.evidence.map {
                Piece(kind: $0.kind.rawValue, source: $0.source.rawValue, location: $0.location,
                      key: $0.key, value: $0.value, detail: $0.detail)
            }
            issues = inspection.issues
            partial = inspection.truncated
            inspectedAt = inspection.inspectedAt
        }
    }
}
