import Foundation

/// The bundle inspection as text, for a bug report, a release note or a build pipeline.
///
/// JSON carries the analysis as it stands, so a script reads the same values the interface
/// shows. Markdown is for a person: the same facts in the order the interface presents them,
/// without the interface. Neither invents anything the analysis did not establish, and the
/// qualifications travel with the facts — a declaration is still labelled a declaration when
/// it lands in somebody's CI log.
enum BundleExport {
    // MARK: JSON

    /// A flat, stable shape rather than the model's own.
    ///
    /// `BundleAnatomy` is free to change as the feature grows; a document somebody's script
    /// parses is not. Encoding a separate type is what keeps those two facts from fighting.
    struct Document: Codable, Sendable {
        struct Identity: Codable, Sendable {
            let name: String
            let displayName: String?
            let bundleIdentifier: String?
            let version: String?
            let build: String?
            let packageType: String?
            let signingIdentifier: String?
            let teamIdentifier: String?
            let identifierAgreement: String
        }

        struct Component: Codable, Sendable {
            let path: String
            let name: String
            let type: String
            let role: String
            let bundleIdentifier: String?
            let version: String?
            let executable: String?
            let extensionPoint: String?
            let parent: String?
            let bytes: Int64
            let architectures: [String]
            let declaredMinimumSystem: String?
            let builtMinimumSystem: String?
            let carriesPrivacyManifest: Bool
            let signingPresence: String?
            let signingIdentifier: String?
            let teamIdentifier: String?
            let modifiedAt: Date?
            /// Present only when digests were asked for; hashing is never automatic.
            let sha256: String?
        }

        struct Observation: Codable, Sendable {
            let type: String
            let weight: String
            let title: String
            let detail: String
            let evidence: [String]
        }

        struct Relationship: Codable, Sendable {
            let source: String
            let target: String
            let kind: String
            let evidence: [String]
        }

        struct ResourceCategory: Codable, Sendable {
            let category: String
            let fileCount: Int
            let bytes: Int64
        }

        struct Localization: Codable, Sendable {
            let code: String
            let name: String
            let fileCount: Int
            let bytes: Int64
        }

        struct Duplicate: Codable, Sendable {
            let name: String
            let kind: String
            let copies: Int
            let paths: [String]
            let totalBytes: Int64
            let redundantBytes: Int64
            let sameVersion: Bool
        }

        struct Runtime: Codable, Sendable {
            let name: String
            let evidence: [String]
        }

        struct Script: Codable, Sendable {
            let path: String
            let language: String
            let interpreter: String?
            let isExecutable: Bool
            let bytes: Int64
        }

        struct DocumentTypeEntry: Codable, Sendable {
            let name: String?
            let role: String?
            let extensions: [String]
            let contentTypes: [String]
        }

        let path: String
        let bundleType: String
        let health: String
        let identity: Identity
        let minimumSystemVersion: String?
        let effectiveMinimumSystem: String?
        let developmentRegion: String?
        let launchBehavior: String?
        let launchEnvironment: [String: String]
        let privilegedExecutables: [String]
        let totalBytes: Int64
        let fileCount: Int
        let architectures: [String]
        let components: [Component]
        let relationships: [Relationship]
        let observations: [Observation]
        let urlSchemes: [String]
        let fileExtensions: [String]
        let documentTypes: [DocumentTypeEntry]
        let exportedTypes: [String]
        let importedTypes: [String]
        let resourceCategories: [ResourceCategory]
        let localizations: [Localization]
        let privacyManifests: [String]
        let iconPath: String?
        let runtimes: [Runtime]
        let duplicates: [Duplicate]
        let scripts: [Script]
        let issues: [String]
        /// The written-down schema, so a document already parsed keeps parsing.
        let schema = "appanatomy.bundle/1"
        let inspectedAt: Date
        /// States in the document itself what the document is and is not, so a reader who only
        /// ever sees the JSON is told the same thing the interface tells everyone else.
        let disclaimer: String

        static let standardDisclaimer = """
            Static inspection of a bundle's structure and declarations. Nothing was executed, \
            loaded or run. Declarations are what the bundle asks for, never what was granted, \
            and an observation is a fact worth knowing rather than a fault or a security verdict.
            """
    }

    /// - Parameter digests: component digests to include, keyed by component path. Empty by
    ///   default, because reading every byte of a bundle is a cost the caller has to choose.
    static func document(_ anatomy: BundleAnatomy,
                         digests: [String: BundleContentHash.Digest] = [:]) -> Document {
        Document(
            path: anatomy.url.path,
            bundleType: anatomy.kind.rawValue,
            health: anatomy.health.rawValue,
            identity: .init(
                name: anatomy.identity.name, displayName: anatomy.identity.displayName,
                bundleIdentifier: anatomy.identity.bundleIdentifier, version: anatomy.identity.version,
                build: anatomy.identity.build, packageType: anatomy.identity.packageType,
                signingIdentifier: anatomy.identity.signingIdentifier,
                teamIdentifier: anatomy.identity.teamIdentifier,
                identifierAgreement: anatomy.identity.identifierAgreement.rawValue),
            minimumSystemVersion: anatomy.metadata?.minimumSystemVersion,
            effectiveMinimumSystem: anatomy.effectiveMinimumSystem,
            developmentRegion: anatomy.metadata?.developmentRegion,
            launchBehavior: anatomy.metadata?.launchBehavior.rawValue,
            launchEnvironment: Dictionary(
                (anatomy.metadata?.launchEnvironment ?? []).map { ($0.name, $0.value) },
                uniquingKeysWith: { first, _ in first }),
            privilegedExecutables: anatomy.metadata?.privilegedExecutables ?? [],
            totalBytes: anatomy.totalBytes,
            fileCount: anatomy.fileCount,
            architectures: anatomy.allArchitectures,
            components: anatomy.components.map { component in
                .init(path: component.id, name: component.name, type: component.type.rawValue,
                      role: component.role.rawValue, bundleIdentifier: component.bundleIdentifier,
                      version: component.version, executable: component.executableName,
                      extensionPoint: component.extensionPoint, parent: component.parentID,
                      bytes: component.bytes, architectures: component.architectures,
                      declaredMinimumSystem: component.declaredMinimumSystem,
                      builtMinimumSystem: component.builtMinimumSystem,
                      carriesPrivacyManifest: component.carriesPrivacyManifest,
                      signingPresence: component.signing?.presence.rawValue,
                      signingIdentifier: component.signing?.identifier,
                      teamIdentifier: component.signing?.teamID,
                      modifiedAt: component.modifiedAt,
                      sha256: digests[component.id]?.hex)
            },
            relationships: anatomy.relationships.map {
                .init(source: $0.source, target: $0.target, kind: $0.kind.rawValue, evidence: $0.evidence)
            },
            observations: anatomy.observations.map {
                .init(type: $0.type.rawValue, weight: $0.weight.rawValue, title: $0.title,
                      detail: $0.detail, evidence: $0.evidence)
            },
            urlSchemes: anatomy.urlSchemes,
            fileExtensions: anatomy.fileExtensions,
            documentTypes: (anatomy.metadata?.documentTypes ?? []).map {
                .init(name: $0.name, role: $0.role, extensions: $0.extensions, contentTypes: $0.contentTypes)
            },
            exportedTypes: (anatomy.metadata?.exportedTypes ?? []).map(\.identifier),
            importedTypes: (anatomy.metadata?.importedTypes ?? []).map(\.identifier),
            resourceCategories: anatomy.resources.categories.map {
                .init(category: $0.category.rawValue, fileCount: $0.fileCount, bytes: $0.bytes)
            },
            localizations: anatomy.resources.localizations.map {
                .init(code: $0.code, name: $0.displayName, fileCount: $0.fileCount, bytes: $0.bytes)
            },
            privacyManifests: anatomy.resources.privacyManifests.map(\.path),
            iconPath: anatomy.iconPath,
            runtimes: anatomy.runtimes.map { .init(name: $0.kind.rawValue, evidence: $0.evidence) },
            duplicates: anatomy.duplicates.map {
                .init(name: $0.name, kind: $0.kind.rawValue, copies: $0.copies, paths: $0.paths,
                      totalBytes: $0.totalBytes, redundantBytes: $0.redundantBytes,
                      sameVersion: $0.isSameVersion)
            },
            scripts: anatomy.scripts.map {
                .init(path: $0.path, language: $0.language.rawValue, interpreter: $0.interpreter,
                      isExecutable: $0.isExecutable, bytes: $0.bytes)
            },
            issues: anatomy.issues,
            inspectedAt: anatomy.inspectedAt,
            disclaimer: Document.standardDisclaimer)
    }

    static func json(_ anatomy: BundleAnatomy,
                     digests: [String: BundleContentHash.Digest] = [:]) throws -> String {
        String(decoding: try encoder().encode(document(anatomy, digests: digests)), as: UTF8.self)
    }

    /// Reads a document this type wrote.
    ///
    /// The pair exists so the format is symmetric. A schema whose only writer encodes dates one
    /// way and whose readers have to guess is not a schema, it is a habit — and the first person
    /// to find that out is whoever is parsing the output in a pipeline.
    static func decode(_ json: String) throws -> Document {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Document.self, from: Data(json.utf8))
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    // MARK: Markdown

    static func markdown(_ anatomy: BundleAnatomy) -> String {
        func size(_ bytes: Int64) -> String {
            FileSize.string(bytes)
        }

        var out = ["# \(anatomy.identity.name)", ""]
        out.append("\(anatomy.kind.rawValue) · \(size(anatomy.totalBytes)) · \(anatomy.components.count) components")
        out.append("")
        out.append("## Identity")
        out.append("")
        out.append("| Field | Value |")
        out.append("| --- | --- |")
        func row(_ name: String, _ value: String?) {
            out.append("| \(name) | \(value ?? "Not declared") |")
        }
        row("Path", anatomy.url.path)
        row("Bundle Identifier", anatomy.identity.bundleIdentifier)
        row("Version", anatomy.identity.version)
        row("Build", anatomy.identity.build)
        row("Executable", anatomy.metadata?.executable)
        row("Minimum macOS", anatomy.metadata?.minimumSystemVersion)
        row("Effective Minimum", anatomy.effectiveMinimumSystem.map { "macOS \($0)" })
        row("Package Type", BundleKind.packageTypeName(anatomy.identity.packageType))
        row("Development Region", anatomy.metadata?.developmentRegion)
        row("Launch Behavior", anatomy.metadata?.launchBehavior.rawValue)
        row("Signing Identifier", anatomy.identity.signingIdentifier)
        row("Team Identifier", anatomy.identity.teamIdentifier)
        row("Identifier Agreement", anatomy.identity.identifierAgreement.rawValue)
        row("Architectures", anatomy.allArchitectures.isEmpty ? nil : anatomy.allArchitectures.joined(separator: ", "))
        row("Bundle Health", anatomy.health.rawValue)
        out.append("")

        if !anatomy.structure.isEmpty {
            out.append("## Structure")
            out.append("")
            out.append("| Kind | Count | Size |")
            out.append("| --- | ---: | ---: |")
            for group in anatomy.structure {
                out.append("| \(group.type.plural) | \(group.count) | \(size(group.bytes)) |")
            }
            if anatomy.resources.fileCount > 0 {
                out.append("| Resources | \(anatomy.resources.fileCount) files | \(size(anatomy.resources.totalBytes)) |")
            }
            out.append("")
        }

        let largest = anatomy.largestComponents()
        if !largest.isEmpty {
            out.append("## Largest Components")
            out.append("")
            for component in largest {
                out.append("- \(component.name) — \(size(component.bytes)) · \(component.role.rawValue)")
            }
            out.append("")
        }

        if !anatomy.components.isEmpty {
            out.append("## Components")
            out.append("")
            out.append("| Component | Role | Bundle ID | Arch | Size |")
            out.append("| --- | --- | --- | --- | ---: |")
            for component in anatomy.components.sorted(by: { $0.bytes > $1.bytes }) {
                out.append("| \(component.name) | \(component.role.rawValue) | "
                           + "\(component.bundleIdentifier ?? "—") | "
                           + "\(component.architectures.isEmpty ? "—" : component.architectures.joined(separator: ", ")) | "
                           + "\(size(component.bytes)) |")
            }
            out.append("")
        }

        out.append("## Integrations")
        out.append("")
        out.append("- URL schemes: \(anatomy.urlSchemes.isEmpty ? "none" : anatomy.urlSchemes.map { "`\($0)://`" }.joined(separator: ", "))")
        out.append("- File types: \(anatomy.fileExtensions.isEmpty ? "none" : anatomy.fileExtensions.map { ".\($0)" }.joined(separator: ", "))")
        out.append("- Document types: \(anatomy.metadata?.documentTypes.count ?? 0)")
        out.append("- Exported type identifiers: \((anatomy.metadata?.exportedTypes ?? []).map(\.identifier).joined(separator: ", ").ifEmpty("none"))")
        out.append("- Imported type identifiers: \((anatomy.metadata?.importedTypes ?? []).map(\.identifier).joined(separator: ", ").ifEmpty("none"))")
        out.append("- Localizations: \(anatomy.resources.languageCount) "
                   + "(\(anatomy.resources.localizations.map(\.displayName).joined(separator: ", ").ifEmpty("none")))")
        out.append("- Privacy manifests: \(anatomy.privacyManifestCount)")
        out.append("")

        if !anatomy.runtimes.isEmpty {
            out.append("## Technology")
            out.append("")
            for runtime in anatomy.runtimes {
                out.append("- **\(runtime.kind.rawValue)** — \(runtime.kind.explanation)")
                for piece in runtime.evidence.prefix(6) { out.append("  - `\(piece)`") }
            }
            out.append("")
        }

        if !anatomy.duplicates.isEmpty {
            out.append("## Shipped More Than Once")
            out.append("")
            for duplicate in anatomy.duplicates {
                out.append("- **\(duplicate.name)** — \(duplicate.copies) copies, \(duplicate.versionSummary), "
                           + "\(size(duplicate.redundantBytes)) redundant")
                for path in duplicate.paths.prefix(6) { out.append("  - `\(path)`") }
            }
            out.append("")
        }

        if !anatomy.executableScripts.isEmpty {
            out.append("## Executable Scripts")
            out.append("")
            for script in anatomy.executableScripts.prefix(40) {
                out.append("- `\(script.path)` — \(script.interpreter ?? script.language.rawValue)")
            }
            out.append("")
        }

        if !anatomy.observations.isEmpty {
            out.append("## Observations")
            out.append("")
            out.append("An observation is something worth knowing about this bundle. It is not a problem, a warning or a security verdict.")
            out.append("")
            for observation in anatomy.observations {
                out.append("### \(observation.title)")
                out.append("")
                out.append(observation.detail)
                out.append("")
                for piece in observation.evidence { out.append("- `\(piece)`") }
                out.append("")
            }
        }

        if !anatomy.issues.isEmpty {
            out.append("## Inspection Issues")
            out.append("")
            for issue in anatomy.issues.prefix(20) { out.append("- \(issue)") }
            out.append("")
        }

        out.append("---")
        out.append("")
        out.append(Document.standardDisclaimer)
        return out.joined(separator: "\n")
    }
}

private extension String {
    /// A placeholder where an empty join would otherwise print nothing at all.
    func ifEmpty(_ replacement: String) -> String { isEmpty ? replacement : self }
}
