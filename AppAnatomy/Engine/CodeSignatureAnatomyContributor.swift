import Foundation

/// Turns the code signature inspection into anatomy facts.
///
/// The question this answers inside the graph is who vouches for what runs. An application is
/// rarely signed by one party: the app is the vendor's, the updater is often Sparkle's, a
/// crash reporter is often somebody else's again, and each of those is a separate statement of
/// trust that macOS honours separately. Modelling signing identities and teams as entities
/// rather than as strings on a component is what makes that visible — a team becomes something
/// you can select and see everything it signed.
///
/// Nothing here is presented as a fault. Components signed by another team are how third-party
/// SDKs are meant to ship; the graph records the fact and its evidence and stops there.
struct CodeSignatureAnatomyContributor: Sendable {
    let signature: CodeSignatureAnatomy
    /// The bundle root, so nested paths can be stated relative to something the reader knows.
    let applicationPath: String

    init(_ signature: CodeSignatureAnatomy, applicationPath: String) {
        self.signature = signature
        self.applicationPath = applicationPath
    }

    private var analyzer: AnatomyAnalyzer { .codeSignature }

    func facts() -> AnatomyFacts {
        var entities: [AnatomyEntity] = []
        var relationships: [AnatomyRelationship] = []
        var observations: [AnatomyObservation] = []

        let applicationID = AnatomyEntity.identifier(
            type: .application,
            identity: AnatomyIdentity(canonicalPath: applicationPath),
            fallback: signature.name)

        // The application entity, described again from the signature's side. Resolution folds
        // this into the one the bundle inspector established, and both descriptions survive —
        // which is how an Info.plist identifier that differs from the sealed one stays visible.
        var application = AnatomyEntity(
            id: applicationID, type: .application, title: signature.name,
            identity: AnatomyIdentity(canonicalPath: applicationPath,
                                      bundleIdentifier: signature.bundleIdentifier),
            sources: [analyzer])
        application.add("Bundle Identifier", signature.bundleIdentifier, from: analyzer)
        application.add("Signed Identifier", signature.signingIdentifier, from: analyzer)
        application.add("Signature Status", signature.statusLabel, from: analyzer)
        application.add("Signature Type", signature.signatureType.rawValue, from: analyzer)
        application.add("Team Identifier", signature.teamIdentifier, from: analyzer)
        application.add("Hardened Runtime", signature.hardenedRuntime.rawValue, from: analyzer)
        application.add("Library Validation", signature.libraryValidation.rawValue, from: analyzer)
        application.add("Sandboxed", signature.sandbox.rawValue, from: analyzer)
        application.add("CDHash", signature.cdHash, from: analyzer)
        entities.append(application)

        if let identity = identityEntity(signature.signer, status: signature.status,
                                         type: signature.signatureType) {
            entities.append(identity)
            relationships.append(signedBy(applicationID, identity.id, subject: signature.name,
                                          signer: identity.title, status: signature.status))
            entities += certificateEntities()
            relationships += certificateRelationships(identity: identity.id)
        }

        if let team = teamEntity(signature.teamIdentifier) {
            entities.append(team)
            relationships.append(belongsToTeam(applicationID, team.id, subject: signature.name,
                                               team: signature.teamIdentifier ?? ""))
        }

        for nested in signature.nestedCode {
            let componentID = AnatomyEntity.identifier(
                type: type(of: nested.componentType),
                identity: AnatomyIdentity(canonicalPath: nested.url.canonicalPath),
                fallback: nested.url.lastPathComponent)
            var component = AnatomyEntity(
                id: componentID, type: type(of: nested.componentType),
                title: nested.url.lastPathComponent,
                identity: AnatomyIdentity(canonicalPath: nested.url.canonicalPath,
                                          bundleIdentifier: nested.identifier),
                sources: [analyzer],
                analysisState: nested.issue == nil ? .complete : .partial,
                url: nested.url)
            component.add("Signature Status", nested.statusLabel, from: analyzer)
            component.add("Signature Type", nested.signatureType.rawValue, from: analyzer)
            component.add("Team Identifier", nested.teamIdentifier, from: analyzer)
            component.add("Signed Identifier", nested.identifier, from: analyzer)
            component.add("Signed By", nested.signerName, from: analyzer)
            entities.append(component)

            if let signer = nested.signerName, !signer.isEmpty {
                let identity = AnatomyEntity.make(
                    type: .signingIdentity, title: signer,
                    subtitle: nested.signatureType.rawValue,
                    identity: AnatomyIdentity(identifier: signer),
                    source: analyzer)
                entities.append(identity)
                relationships.append(signedBy(componentID, identity.id,
                                              subject: nested.url.lastPathComponent,
                                              signer: signer, status: nested.status))
            }
            if let team = teamEntity(nested.teamIdentifier) {
                entities.append(team)
                relationships.append(belongsToTeam(componentID, team.id,
                                                   subject: nested.url.lastPathComponent,
                                                   team: nested.teamIdentifier ?? "",
                                                   relationship: nested.relationship))
            }
        }

        observations += signature.observations.map { observation in
            AnatomyObservation(tone(observation.tone), title: observation.title,
                               evidence: observation.evidence, subjects: [applicationID],
                               source: analyzer)
        }

        // A signature that could not be examined makes the contribution partial. A signature that
        // was examined and turned out to be invalid does not: that is a complete answer.
        let state: AnatomyAnalysisState = signature.signature.absence != nil
            ? .partial : (signature.nestedCodeIssue == nil ? .complete : .partial)
        return AnatomyFacts(analyzer: analyzer, entities: entities, relationships: relationships,
                            observations: observations, state: state,
                            issues: [signature.issue, signature.nestedCodeIssue].compactMap { $0 })
    }

    // MARK: Identities, teams and certificates

    private func identityEntity(_ signer: SignerIdentity?, status: SignatureStatus?,
                                type: SignatureType) -> AnatomyEntity? {
        guard let signer, let name = signer.commonName ?? signer.organization else { return nil }
        var entity = AnatomyEntity.make(
            type: .signingIdentity, title: name, subtitle: type.rawValue,
            identity: AnatomyIdentity(identifier: name), source: analyzer)
        entity.add("Organization", signer.organization, from: analyzer)
        entity.add("Organizational Unit", signer.organizationalUnit, from: analyzer)
        entity.add("Classification", signer.classification.rawValue, from: analyzer)
        entity.add("Team Identifier", signer.teamIdentifier, from: analyzer)
        return entity
    }

    private func teamEntity(_ teamIdentifier: String?) -> AnatomyEntity? {
        guard let teamIdentifier, !teamIdentifier.isEmpty else { return nil }
        return AnatomyEntity.make(
            type: .team, title: teamIdentifier, subtitle: "Developer team",
            identity: AnatomyIdentity(identifier: teamIdentifier), source: analyzer)
    }

    private func certificateEntities() -> [AnatomyEntity] {
        signature.certificates.map { certificate in
            var entity = AnatomyEntity.make(
                type: .certificate, title: certificate.commonName,
                subtitle: certificate.state.rawValue,
                identity: AnatomyIdentity(identifier: certificate.fingerprintSHA256),
                source: analyzer)
            entity.add("Issuer", certificate.issuer, from: analyzer)
            entity.add("Organization", certificate.organization, from: analyzer)
            entity.add("Serial Number", certificate.serialNumber, from: analyzer)
            entity.add("SHA-256 Fingerprint", certificate.fingerprintSHA256, from: analyzer)
            if let until = certificate.validUntil {
                entity.add("Valid Until", until.formatted(date: .abbreviated, time: .omitted), from: analyzer)
            }
            return entity
        }
    }

    /// The chain, leaf first, each certificate certified by the next one up.
    private func certificateRelationships(identity: AnatomyEntity.ID) -> [AnatomyRelationship] {
        let certificates = signature.certificates
        guard let leaf = certificates.first else { return [] }
        var result: [AnatomyRelationship] = [AnatomyRelationship(
            from: identity,
            to: AnatomyEntity.identifier(type: .certificate,
                                         identity: AnatomyIdentity(identifier: leaf.fingerprintSHA256),
                                         fallback: leaf.commonName),
            type: .certifiedBy,
            evidence: [RelationshipEvidence(
                .certificateChain, from: analyzer,
                detail: "The signature's leaf certificate is \(leaf.commonName).",
                value: leaf.fingerprintSHA256, strength: .decisive)])]
        for (child, parent) in zip(certificates, certificates.dropFirst()) {
            result.append(AnatomyRelationship(
                from: AnatomyEntity.identifier(type: .certificate,
                                               identity: AnatomyIdentity(identifier: child.fingerprintSHA256),
                                               fallback: child.commonName),
                to: AnatomyEntity.identifier(type: .certificate,
                                             identity: AnatomyIdentity(identifier: parent.fingerprintSHA256),
                                             fallback: parent.commonName),
                type: .certifiedBy,
                evidence: [RelationshipEvidence(
                    .certificateChain, from: analyzer,
                    detail: "\(child.commonName) was issued by \(parent.commonName).",
                    value: child.issuer, strength: .decisive)]))
        }
        return result
    }

    // MARK: Relationships

    /// The signature names this identity, which is a fact about the signature's contents and not
    /// about whether it verifies. The two are kept apart deliberately: an invalid signature still
    /// names who signed it, and a signature nobody could examine says nothing either way — so an
    /// absence adds no evidence here rather than adding evidence against.
    private func signedBy(_ subject: AnatomyEntity.ID, _ identity: AnatomyEntity.ID,
                          subject name: String, signer: String,
                          status: SignatureStatus?) -> AnatomyRelationship {
        var evidence = [RelationshipEvidence(
            .signingIdentity, from: analyzer,
            detail: "\(name) is sealed by a signature naming \(signer).",
            value: signer, strength: .decisive)]
        if let status, !status.verified {
            evidence.append(RelationshipEvidence(
                .unreadable, from: analyzer,
                detail: "The signature did not verify: \(status.rawValue). The identity it names is recorded, and it is not on its own a reason to trust it.",
                value: status.rawValue, strength: .strong, polarity: .contradicts))
        }
        return AnatomyRelationship(from: subject, to: identity, type: .signedBy, evidence: evidence)
    }

    private func belongsToTeam(_ subject: AnatomyEntity.ID, _ team: AnatomyEntity.ID,
                               subject name: String, team identifier: String,
                               relationship: SignatureRelationship? = nil) -> AnatomyRelationship {
        var evidence = [RelationshipEvidence(
            .teamIdentifier, from: analyzer,
            detail: "\(name) carries team identifier \(identifier) in its signature.",
            value: identifier, strength: .decisive)]
        if relationship == .differentTeam {
            evidence.append(RelationshipEvidence(
                .differentTeam, from: analyzer,
                detail: SignatureRelationship.differentTeam.explanation,
                value: identifier, strength: .strong, polarity: .context))
        }
        return AnatomyRelationship(from: subject, to: team, type: .belongsToTeam, evidence: evidence)
    }

    private func type(of component: NestedCodeSignature.ComponentType) -> AnatomyEntityType {
        switch component {
        case .mainExecutable: .executable
        case .framework: .framework
        case .helperApplication: .helperApplication
        case .xpcService: .xpcService
        case .appExtension: .appExtension
        case .plugin: .plugin
        case .loginItem: .loginItem
        default: .unknown
        }
    }

    private func tone(_ tone: SignatureObservation.Tone) -> AnatomyObservation.Tone {
        switch tone {
        case .confirmed: .confirmed
        case .information: .information
        case .notable: .notable
        }
    }
}
