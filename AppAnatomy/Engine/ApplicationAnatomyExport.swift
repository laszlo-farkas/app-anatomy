import Foundation

/// The application anatomy as text, for a script, a report or a diff.
///
/// Three shapes, for three readers. JSON carries the graph as it stands, nodes and
/// relationships with their evidence intact, so a pipeline can ask questions of it that this
/// interface does not offer. Markdown is for a person reading it later without the app.
/// Graphviz is for anyone who already has a graph tool and would rather use theirs.
///
/// None of them drops the evidence. A relationship that arrives in somebody's CI log labelled
/// `possible` has its reasons with it, because a confidence word separated from what produced
/// it is worse than no word at all.
enum ApplicationAnatomyExport {
    // MARK: JSON

    /// A flat, stable shape rather than the model's own.
    ///
    /// The domain model is free to grow; a document somebody's script parses is not. Encoding a
    /// separate type is what keeps those two facts from fighting.
    struct Document: Codable, Sendable {
        struct Application: Codable, Sendable {
            let name: String
            let bundleIdentifier: String?
            let version: String?
            let build: String?
            let path: String
            let bytes: Int64?
            let signingIdentity: String?
            let teamIdentifier: String?
        }

        struct Attribute: Codable, Sendable {
            let name: String
            let value: String
            let source: String
        }

        struct Node: Codable, Sendable {
            let id: String
            let type: String
            let cluster: String
            let title: String
            let subtitle: String?
            let path: String?
            let bundleIdentifier: String?
            let componentID: String?
            let machOUUID: String?
            let identifier: String?
            let processIdentifier: Int32?
            /// The start time that separates two executions that shared a number. Absent when
            /// the kernel would not report it, which is exactly when the number alone is not
            /// an identity — so a consumer that needs one must treat its absence as a caveat.
            let processStartedAt: Date?
            /// The kernel's own identity for a filesystem object, `device:inode`.
            let filesystemObject: String?
            let bytes: Int64?
            let memberCount: Int
            let analysisState: String
            let sources: [String]
            let attributes: [Attribute]
            /// Attribute names two analyzers answered differently. Never resolved, only reported.
            let conflicts: [String]
        }

        struct Evidence: Codable, Sendable {
            let kind: String
            let source: String
            let detail: String
            let value: String?
            let strength: String
            let isDirect: Bool
        }

        struct Relationship: Codable, Sendable {
            let id: String
            let source: String
            let target: String
            let type: String
            let confidence: String
            let evidenceCount: Int
            let isDirect: Bool
            let isRuntime: Bool
            let provenance: [String]
            let evidence: [Evidence]
            /// When the sample that saw this edge was taken. Absent on static structure,
            /// which is not observed at a moment.
            let observedAt: Date?
            /// When the relationship is derived to have held from, where the system reports a
            /// start. Absent for anything merely sampled.
            let heldSince: Date?
        }

        struct Observation: Codable, Sendable {
            let tone: String
            let title: String
            let evidence: String
            let source: String
            let subjects: [String]
        }

        struct Contribution: Codable, Sendable {
            let analyzer: String
            let state: String
            let entities: Int
            let relationships: Int
            let issues: [String]
        }

        /// The written-down schema, so a document already parsed keeps parsing.
        let schema = "appanatomy.anatomy/2"
        let application: Application
        let createdAt: Date
        let nodes: [Node]
        let relationships: [Relationship]
        let observations: [Observation]
        let contributions: [Contribution]
    }

    static func document(_ anatomy: ApplicationAnatomy) -> Document {
        Document(
            application: Document.Application(
                name: anatomy.application.name,
                bundleIdentifier: anatomy.application.bundleIdentifier,
                version: anatomy.application.version,
                build: anatomy.application.build,
                path: anatomy.application.path,
                bytes: anatomy.application.bytes,
                signingIdentity: anatomy.application.signingIdentity,
                teamIdentifier: anatomy.application.teamIdentifier),
            createdAt: anatomy.createdAt,
            nodes: anatomy.entities.map { entity in
                Document.Node(
                    id: entity.id, type: entity.type.rawValue, cluster: entity.cluster.rawValue,
                    title: entity.title, subtitle: entity.subtitle,
                    path: entity.identity.canonicalPath,
                    bundleIdentifier: entity.identity.bundleIdentifier,
                    componentID: entity.identity.componentID,
                    machOUUID: entity.identity.machOUUID,
                    identifier: entity.identity.identifier,
                    processIdentifier: entity.identity.processIdentity?.pid,
                    processStartedAt: entity.identity.processIdentity?.startedAt,
                    filesystemObject: entity.identity.filesystemObject?.description,
                    bytes: entity.bytes, memberCount: entity.memberCount,
                    analysisState: entity.analysisState.rawValue,
                    sources: entity.sources.map(\.rawValue),
                    attributes: entity.attributes.map {
                        Document.Attribute(name: $0.name, value: $0.value, source: $0.source.rawValue)
                    },
                    conflicts: entity.conflicts)
            },
            relationships: anatomy.relationships.map { relationship in
                Document.Relationship(
                    id: relationship.id, source: relationship.source, target: relationship.target,
                    type: relationship.type.rawValue,
                    confidence: relationship.confidence.rawValue,
                    evidenceCount: relationship.evidenceCount,
                    isDirect: relationship.isDirect,
                    isRuntime: relationship.type.isRuntime,
                    provenance: relationship.provenance.map(\.rawValue),
                    evidence: relationship.orderedEvidence.map {
                        Document.Evidence(kind: $0.kind.rawValue, source: $0.source.rawValue,
                                          detail: $0.detail, value: $0.value,
                                          strength: $0.strength.rawValue, isDirect: $0.kind.isDirect)
                    },
                    observedAt: relationship.observation?.observedAt,
                    heldSince: relationship.observation?.heldSince)
            },
            observations: anatomy.observations.map {
                Document.Observation(tone: $0.tone.rawValue, title: $0.title, evidence: $0.evidence,
                                     source: $0.source.rawValue, subjects: $0.subjects)
            },
            contributions: anatomy.contributions.map {
                Document.Contribution(analyzer: $0.analyzer.rawValue, state: $0.state.rawValue,
                                      entities: $0.entityCount, relationships: $0.relationshipCount,
                                      issues: $0.issues)
            })
    }

    static func json(_ anatomy: ApplicationAnatomy) -> String {
        guard let data = try? encoder().encode(document(anatomy)),
              let text = String(data: data, encoding: .utf8) else {
            return "{\"error\":\"The anatomy could not be encoded.\"}"
        }
        return text
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    // MARK: Markdown

    static func markdown(_ anatomy: ApplicationAnatomy) -> String {
        var lines: [String] = []
        let application = anatomy.application
        lines.append("# Application Anatomy — \(application.name)")
        lines.append("")
        lines.append("- **Bundle identifier:** \(application.bundleIdentifier ?? "None")")
        lines.append("- **Version:** \(application.displayVersion)")
        lines.append("- **Path:** `\(application.path)`")
        if let team = application.teamIdentifier { lines.append("- **Team:** \(team)") }
        if let identity = application.signingIdentity { lines.append("- **Signed by:** \(identity)") }
        lines.append("- **Assembled:** \(application.bytes.map { FileSize.string($0) } ?? "Size not measured") · \(anatomy.entities.count) entities · \(anatomy.relationships.count) relationships")
        lines.append("")

        lines.append("## Analysis")
        lines.append("")
        lines.append("| Analyzer | State | Entities | Relationships |")
        lines.append("| --- | --- | --: | --: |")
        for contribution in anatomy.contributions {
            lines.append("| \(contribution.analyzer.rawValue) | \(contribution.state.rawValue) | \(contribution.entityCount) | \(contribution.relationshipCount) |")
        }
        lines.append("")

        for cluster in anatomy.populatedClusters {
            let members = anatomy.entities(in: cluster).filter { $0.type != .application }
            guard !members.isEmpty else { continue }
            lines.append("## \(cluster.rawValue)")
            lines.append("")
            for entity in members.sorted(by: { $0.title < $1.title }) {
                let suffix = entity.subtitle.map { " — \($0)" } ?? ""
                lines.append("- **\(entity.title)** (\(entity.type.rawValue))\(suffix)")
            }
            lines.append("")
        }

        lines.append("## Relationships")
        lines.append("")
        lines.append("Every connection with the reasons behind it. Confidence is derived from those reasons, never stated apart from them.")
        lines.append("")
        for relationship in anatomy.relationships {
            let source = anatomy.entity(relationship.source)?.title ?? relationship.source
            let target = anatomy.entity(relationship.target)?.title ?? relationship.target
            lines.append("### \(source) — \(relationship.type.rawValue.lowercased()) → \(target)")
            lines.append("")
            lines.append("- **Confidence:** \(relationship.confidence.rawValue) (\(relationship.evidenceCount) \(relationship.evidenceCount == 1 ? "reason" : "reasons"))")
            lines.append("- **Established by:** \(relationship.provenance.map(\.rawValue).joined(separator: ", "))")
            for evidence in relationship.orderedEvidence {
                lines.append("- \(evidence.strength.rawValue): \(evidence.detail)")
            }
            lines.append("")
        }

        if !anatomy.observations.isEmpty {
            lines.append("## Observations")
            lines.append("")
            lines.append("Facts, not findings. Nothing here is a judgement about the application.")
            lines.append("")
            for observation in anatomy.observations {
                lines.append("- **\(observation.title)** (\(observation.tone.rawValue)) — \(observation.evidence)")
            }
            lines.append("")
        }

        let issues = anatomy.issues
        if !issues.isEmpty {
            lines.append("## What could not be read")
            lines.append("")
            for issue in issues { lines.append("- \(issue)") }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Graphviz

    /// The graph in DOT, for anyone who would rather lay it out with their own tools.
    ///
    /// Clusters become subgraphs, confidence becomes line style — solid for confirmed, dashed
    /// for likely, dotted for possible — so a picture drawn from this is honest about which of
    /// its lines are certain even though the labels have gone.
    static func graphviz(_ anatomy: ApplicationAnatomy) -> String {
        var lines = ["digraph ApplicationAnatomy {",
                     "  graph [rankdir=LR, fontname=\"Helvetica\", label=\(quoted(anatomy.application.name))];",
                     "  node [shape=box, style=rounded, fontname=\"Helvetica\"];",
                     "  edge [fontname=\"Helvetica\", fontsize=9];"]
        var names: [AnatomyEntity.ID: String] = [:]
        for (index, entity) in anatomy.entities.enumerated() { names[entity.id] = "n\(index)" }

        for cluster in AnatomyCluster.presentationOrder {
            let members = anatomy.entities(in: cluster)
            guard !members.isEmpty else { continue }
            lines.append("  subgraph \(quoted("cluster_" + cluster.rawValue)) {")
            lines.append("    label = \(quoted(cluster.rawValue));")
            for entity in members {
                guard let name = names[entity.id] else { continue }
                let label = entity.subtitle.map { "\(entity.title)\\n\($0)" } ?? entity.title
                lines.append("    \(name) [label=\(quoted(label)), tooltip=\(quoted(entity.type.rawValue))];")
            }
            lines.append("  }")
        }

        for relationship in anatomy.relationships {
            guard let from = names[relationship.source], let to = names[relationship.target] else { continue }
            let style: String
            switch relationship.confidence {
            case .confirmed: style = "solid"
            case .likely: style = "dashed"
            case .possible, .unknown: style = "dotted"
            }
            lines.append("  \(from) -> \(to) [label=\(quoted(relationship.type.rawValue)), style=\(style), tooltip=\(quoted(relationship.reason))];")
        }
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    private static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n") + "\""
    }
}
