import Foundation

/// The signature report as text: for a bug report, a release note, or a build pipeline.
///
/// The JSON is a written-down schema rather than the internal model encoded directly. That is
/// the point: something in continuous integration will read these keys, and a field renamed
/// during a refactor should not silently break somebody's build. Markdown is the same facts for
/// a person, in the order the interface presents them. Neither invents anything the analysis did
/// not establish — a value that was never determined is `null` or "unknown", never a default.
enum CodeSignatureExport {
    static func json(_ anatomy: CodeSignatureAnatomy) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(Report(anatomy)), as: UTF8.self)
    }

    /// A few lines someone can paste into a message without reformatting them.
    static func summary(_ anatomy: CodeSignatureAnatomy) -> String {
        var lines = ["\(anatomy.name) — \(anatomy.statusLabel) · \(anatomy.signatureType.rawValue)"]
        lines.append("Signer: \(anatomy.signer?.displayName ?? "none")")
        lines.append("Team ID: \(anatomy.teamIdentifier ?? "none")")
        lines.append("Signing identifier: \(anatomy.signingIdentifier ?? "none")")
        lines.append("Hardened Runtime: \(anatomy.hardenedRuntime.rawValue), App Sandbox: \(anatomy.sandbox.rawValue)")
        lines.append("Notarization: \(anatomy.distribution.rawValue), stapled ticket: \(anatomy.stapledTicket.rawValue)")
        if let cdHash = anatomy.cdHash { lines.append("CDHash: \(cdHash)") }
        lines.append("Entitlements: \(anatomy.entitlements.count)")
        if !anatomy.nestedCode.isEmpty {
            lines.append("Nested code: \(anatomy.nestedCode.count) components, \(anatomy.validNestedCount) verify")
        }
        if !anatomy.nonCodeComponents.isEmpty {
            lines.append("Not inspected: \(anatomy.nonCodeComponents.count) components bear no executable")
        }
        return lines.joined(separator: "\n")
    }

    static func markdown(_ anatomy: CodeSignatureAnatomy) -> String {
        var out = ["# Code signature — \(anatomy.name)", "", "`\(anatomy.url.path)`", ""]

        out.append("## Overview")
        out.append("")
        func row(_ name: String, _ value: String?) { out.append("| \(name) | \(value ?? "—") |") }
        out.append("| Field | Value |")
        out.append("| --- | --- |")
        row("Status", anatomy.statusLabel)
        row("Signature type", anatomy.signatureType.rawValue)
        row("Signer", anatomy.signer?.displayName)
        row("Team ID", anatomy.teamIdentifier)
        row("Signing identifier", anatomy.signingIdentifier)
        row("Bundle identifier", anatomy.bundleIdentifier)
        row("Version", anatomy.bundleVersion)
        row("Secure timestamp", anatomy.secureTimestamp?.formatted(date: .abbreviated, time: .standard))
        row("Hardened Runtime", anatomy.hardenedRuntime.rawValue)
        row("Library validation", anatomy.libraryValidation.rawValue)
        row("App Sandbox", anatomy.sandbox.rawValue)
        row("Notarization", anatomy.distribution.rawValue)
        row("Stapled ticket", anatomy.stapledTicket.rawValue)
        row("Gatekeeper", anatomy.gatekeeper.verdict.rawValue)
        row("Online trust", anatomy.onlineTrust.verdict.rawValue)
        row("CDHash", anatomy.cdHash)
        out.append("")

        out.append("## What was checked")
        out.append("")
        for check in anatomy.verification.checks {
            out.append("- **\(check.name)** — \(check.outcome.rawValue). \(check.explanation)")
        }
        out.append("")

        out.append("## Trust summary")
        out.append("")
        for statement in anatomy.trustSummary {
            out.append("- [\(statement.state.rawValue)] \(statement.text)")
        }
        out.append("")
        out.append("These are statements, not a score. A signature shows who sealed the code and that the seal is intact; it is not evidence that the program is safe.")
        out.append("")

        if !anatomy.certificates.isEmpty {
            out.append("## Certificate chain")
            out.append("")
            for (index, certificate) in anatomy.certificates.enumerated() {
                let position = index == 0 ? "Leaf" : (index == anatomy.certificates.count - 1 ? "Root" : "Intermediate")
                out.append("### \(position) — \(certificate.commonName)")
                out.append("")
                out.append("- State: \(certificate.state.rawValue)")
                out.append("- Issuer: \(certificate.issuer ?? "—")")
                out.append("- Serial: \(certificate.serialNumber ?? "—")")
                out.append("- Valid: \(certificate.validFrom?.formatted(date: .abbreviated, time: .omitted) ?? "—") to \(certificate.validUntil?.formatted(date: .abbreviated, time: .omitted) ?? "—")")
                out.append("- Key: \(certificate.publicKeyAlgorithm ?? "—")\(certificate.keySizeBits.map { ", \($0) bits" } ?? "")")
                out.append("- Signature algorithm: \(certificate.signatureAlgorithm ?? "—")")
                out.append("- SHA-256: `\(certificate.fingerprintSHA256)`")
                out.append("")
            }
        }

        if let designated = anatomy.designatedRequirement {
            out.append("## Designated requirement")
            out.append("")
            for clause in designated.clauses { out.append("- **\(clause.title)** — \(clause.detail)") }
            out.append("")
            out.append("```")
            out.append(designated.rawValue)
            out.append("```")
            out.append("")
        }

        if let directory = anatomy.primaryCodeDirectory {
            out.append("## Code directory")
            out.append("")
            out.append("- Version: \(directory.versionText)")
            out.append("- Hash type: \(directory.hashType)")
            out.append("- Page size: \(directory.pageSizeText)")
            out.append("- Code slots: \(directory.codeSlots), special slots: \(directory.specialSlots)")
            if let architecture = anatomy.codeDirectoryArchitecture {
                out.append("- Architecture described: \(architecture)")
            }
            out.append("- Flags: \(anatomy.flags.map(\.constant).joined(separator: ", "))")
            out.append("")
        }

        if !anatomy.entitlements.isEmpty {
            out.append("## Entitlements")
            out.append("")
            for entitlement in anatomy.entitlements {
                out.append("- `\(entitlement.key)` = \(entitlement.value.display)")
            }
            out.append("")
        }

        if !anatomy.nestedCode.isEmpty {
            out.append("## Nested code")
            out.append("")
            out.append("\(anatomy.nestedCode.count) components, \(anatomy.validNestedCount) verify, \(anatomy.invalidNestedCount) do not.")
            if !anatomy.nonCodeComponents.isEmpty {
                out.append("")
                out.append("\(anatomy.nonCodeComponents.count) further components bear no executable and were not asked whether they are signed.")
            }
            out.append("")
            out.append("| Component | Type | Status | Relationship | Team |")
            out.append("| --- | --- | --- | --- | --- |")
            for component in anatomy.nestedCode {
                out.append("| `\(component.path)` | \(component.componentType.rawValue) | \(component.statusLabel) | \(component.relationship.rawValue) | \(component.teamIdentifier ?? "—") |")
            }
            out.append("")
        }

        if !anatomy.observations.isEmpty {
            out.append("## Observations")
            out.append("")
            out.append("An observation is something worth knowing, not a fault.")
            out.append("")
            for observation in anatomy.observations {
                out.append("- **\(observation.title)** (\(observation.tone.rawValue)) — \(observation.evidence)")
            }
            out.append("")
        }

        out.append("## Evidence")
        out.append("")
        for piece in anatomy.evidence {
            out.append("- **\(piece.subject)** — \(piece.detail) *(from \(piece.source.rawValue.lowercased()))*")
        }
        out.append("")
        out.append("Checked \(anatomy.inspectedAt.formatted(date: .abbreviated, time: .standard)) by App Anatomy. Local check only; online trust is reported separately and is not consulted unless asked for.")
        return out.joined(separator: "\n")
    }

    // MARK: - The written-down schema

    /// The JSON shape, kept deliberately separate from the internal model.
    private struct Report: Encodable {
        struct Certificate: Encodable {
            let commonName: String, subject: String?, issuer: String?, organization: String?
            let organizationalUnit: String?, serialNumber: String?, fingerprintSHA256: String
            let validFrom: Date?, validUntil: Date?, publicKeyAlgorithm: String?
            let keySizeBits: Int?, signatureAlgorithm: String?, state: String
        }
        struct Directory: Encodable {
            let version: String, hashType: String, pageSize: Int, codeSlots: Int
            let specialSlots: Int, cdHash: String, identifier: String?, teamIdentifier: String?
            let isPrimary: Bool
        }
        struct Requirement: Encodable {
            let kind: String, source: String, clauses: [String]
        }
        struct Nested: Encodable {
            let path: String, type: String
            let signature: Determination<SignatureStatus>
            let signatureType: String
            let teamIdentifier: String?, signer: String?, identifier: String?
            let relationship: String, issue: String?
        }
        struct Statement: Encodable { let state: String, text: String }
        struct Note: Encodable { let tone: String, title: String, evidence: String }
        struct Piece: Encodable { let source: String, subject: String, detail: String }
        struct Seal: Encodable {
            let state: String, modified: [String], added: [String], missing: [String], detail: String?
        }
        struct Checks: Encodable {
            let cryptographicIntegrity: String, resourceIntegrity: String, nestedCode: String
            let designatedRequirement: String, certificateChain: String, onlineTrust: String
        }

        let schema = "appanatomy.code-signature/1"
        let path: String
        let name: String
        let signature: Determination<SignatureStatus>
        let signatureType: String
        let signingIdentifier: String?
        let bundleIdentifier: String?
        let bundleVersion: String?
        let teamIdentifier: String?
        let signerCommonName: String?
        let signerOrganization: String?
        let certificates: [Certificate]
        let secureTimestamp: Date?
        let signingTime: Date?
        let cdHash: String?
        let codeDirectoryArchitecture: String?
        let codeDirectories: [Directory]
        let signingFlags: [String]
        let hardenedRuntime: String
        let libraryValidation: String
        let appSandbox: String
        let runtimeExceptions: [String]
        let entitlements: [String: String]
        let designatedRequirement: Requirement?
        let requirements: [Requirement]
        let resourceSeal: Seal
        let nestedCode: [Nested]
        let nestedCodeIssue: String?
        /// Components that bear no executable and were therefore never asked whether they are
        /// signed. Named so the narrowing is visible, and never counted as unsigned.
        let notInspected: [String]?
        let notarization: String
        let stapledTicket: String
        let gatekeeper: String
        let onlineTrust: String
        let onlineRevocationChecked: Bool
        let checks: Checks
        let trustSummary: [Statement]
        let observations: [Note]
        let evidence: [Piece]
        let issue: String?
        let inspectedAt: Date

        init(_ anatomy: CodeSignatureAnatomy) {
            path = anatomy.url.path
            name = anatomy.name
            signature = anatomy.signature
            signatureType = anatomy.signatureType.rawValue
            signingIdentifier = anatomy.signingIdentifier
            bundleIdentifier = anatomy.bundleIdentifier
            bundleVersion = anatomy.bundleVersion
            teamIdentifier = anatomy.teamIdentifier
            signerCommonName = anatomy.signer?.commonName
            signerOrganization = anatomy.signer?.organization
            certificates = anatomy.certificates.map {
                Certificate(commonName: $0.commonName, subject: $0.subject, issuer: $0.issuer,
                            organization: $0.organization, organizationalUnit: $0.organizationalUnit,
                            serialNumber: $0.serialNumber, fingerprintSHA256: $0.fingerprintSHA256,
                            validFrom: $0.validFrom, validUntil: $0.validUntil,
                            publicKeyAlgorithm: $0.publicKeyAlgorithm, keySizeBits: $0.keySizeBits,
                            signatureAlgorithm: $0.signatureAlgorithm, state: $0.state.rawValue)
            }
            secureTimestamp = anatomy.secureTimestamp
            signingTime = anatomy.signingTime
            cdHash = anatomy.cdHash
            codeDirectoryArchitecture = anatomy.codeDirectoryArchitecture
            codeDirectories = anatomy.codeDirectories.map {
                Directory(version: $0.versionText, hashType: $0.hashType, pageSize: $0.pageSize,
                          codeSlots: $0.codeSlots, specialSlots: $0.specialSlots, cdHash: $0.cdHash,
                          identifier: $0.identifier, teamIdentifier: $0.teamIdentifier, isPrimary: $0.isPrimary)
            }
            signingFlags = anatomy.flags.map(\.constant)
            hardenedRuntime = anatomy.hardenedRuntime.rawValue
            libraryValidation = anatomy.libraryValidation.rawValue
            appSandbox = anatomy.sandbox.rawValue
            runtimeExceptions = anatomy.runtimeExceptions.filter(\.isRequested).map(\.key)
            entitlements = Dictionary(anatomy.entitlements.map { ($0.key, $0.value.display) },
                                      uniquingKeysWith: { first, _ in first })
            func requirement(_ value: CodeRequirement) -> Requirement {
                Requirement(kind: value.kind.rawValue, source: value.rawValue,
                            clauses: value.clauses.map { "\($0.title): \($0.detail)" })
            }
            designatedRequirement = anatomy.designatedRequirement.map(requirement)
            requirements = anatomy.requirements.map(requirement)
            resourceSeal = Seal(state: anatomy.resourceSeal.state.rawValue,
                                modified: anatomy.resourceSeal.modified, added: anatomy.resourceSeal.added,
                                missing: anatomy.resourceSeal.missing, detail: anatomy.resourceSeal.detail)
            notInspected = anatomy.nonCodeComponents.isEmpty ? nil : anatomy.nonCodeComponents
            nestedCode = anatomy.nestedCode.map {
                Nested(path: $0.path, type: $0.componentType.rawValue, signature: $0.signature,
                       signatureType: $0.signatureType.rawValue, teamIdentifier: $0.teamIdentifier,
                       signer: $0.signerName, identifier: $0.identifier,
                       relationship: $0.relationship.rawValue, issue: $0.issue)
            }
            nestedCodeIssue = anatomy.nestedCodeIssue
            notarization = anatomy.distribution.rawValue
            stapledTicket = anatomy.stapledTicket.rawValue
            gatekeeper = anatomy.gatekeeper.verdict.rawValue
            onlineTrust = anatomy.onlineTrust.verdict.rawValue
            onlineRevocationChecked = anatomy.onlineTrust.revocationChecked
            checks = Checks(cryptographicIntegrity: anatomy.verification.cryptographicIntegrity.rawValue,
                            resourceIntegrity: anatomy.verification.resourceIntegrity.rawValue,
                            nestedCode: anatomy.verification.nestedCode.rawValue,
                            designatedRequirement: anatomy.verification.designatedRequirement.rawValue,
                            certificateChain: anatomy.verification.certificateChain.rawValue,
                            onlineTrust: anatomy.verification.onlineTrust.rawValue)
            trustSummary = anatomy.trustSummary.map { Statement(state: $0.state.rawValue, text: $0.text) }
            observations = anatomy.observations.map { Note(tone: $0.tone.rawValue, title: $0.title, evidence: $0.evidence) }
            evidence = anatomy.evidence.map { Piece(source: $0.source.rawValue, subject: $0.subject, detail: $0.detail) }
            issue = anatomy.issue
            inspectedAt = anatomy.inspectedAt
        }
    }
}
