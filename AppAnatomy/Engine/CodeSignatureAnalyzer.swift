import Foundation
import Security

/// Takes one signature apart through the system's own APIs, and says where each answer came from.
///
/// Three rules shape this file.
///
/// *Structured API first.* Everything below comes from Security.framework. No `codesign`,
/// `spctl` or `security` output is parsed: those formats are not API, they change between
/// releases and they can be localized, so a check built on `contains("accepted")` is a check
/// that will one day be wrong in a language nobody tested.
///
/// *Separate questions get separate answers.* Cryptographic integrity, sealed resources, the
/// designated requirement and nested code are four checks, and one word for all four would hide
/// which of them failed and which was never asked. Online trust is a fifth, and this inspector
/// does not ask it — so it reports that it did not, rather than reporting a local pass as trust.
///
/// *Unknown is never Invalid.* A requirement that will not compile, a file that cannot be read
/// and a format the system declines to verify all end in states of their own.
struct CodeSignatureAnalyzer: Sendable {
    /// The most nested components one bundle will be enumerated for.
    var nestedLimit = 200
    /// For an uninstalled bundle on a validated private read-only mount.
    var inspectionRoot: URL? = nil
    private static let noNetworkFlag = SecCSFlags.noNetworkAccess.rawValue
    private var offlineFlags: UInt32 {
        inspectionRoot == nil ? 0 : Self.noNetworkFlag
    }
    private func allowed(_ url: URL) -> Bool {
        guard let inspectionRoot else { return true }
        return MachODependencyResolver.contained(url, in: inspectionRoot)
    }

    // MARK: - Entry points

    /// Everything about one signature except its nested code, which costs more and is asked for
    /// separately.
    func analyze(at url: URL, now: Date = Date()) throws -> CodeSignatureAnatomy {
        try Task.checkCancellation()
        guard allowed(url) else { throw CocoaError(.fileReadNoPermission) }
        let name = url.lastPathComponent
        var code: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(url.standardizedFileURL as CFURL, [], &code)
        guard created == errSecSuccess, let code else {
            return unavailable(url: url, name: name, signature: determination(forCreation: created),
                               code: created, now: now)
        }

        var dictionary: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
        let read = SecCodeCopySigningInformation(code, flags, &dictionary)
        guard read == errSecSuccess, let info = dictionary as? [String: Any] else {
            return unavailable(url: url, name: name, signature: determination(forCreation: read),
                               code: read, now: now)
        }
        try Task.checkCancellation()

        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        let rawFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value
        let isAdHoc = rawFlags.map { $0 & SecCodeSignatureFlags.adhoc.rawValue != 0 } ?? false
        let isUnsigned = identifier == nil
        let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        let secured = info[kSecCodeInfoPList as String] as? [String: Any]
        let bundleIdentifier = secured?["CFBundleIdentifier"] as? String
        let bundleVersion = (secured?["CFBundleShortVersionString"] as? String)
            ?? (secured?["CFBundleVersion"] as? String)
        let isBundle = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true

        var evidence: [SignatureEvidence] = []
        var issues: [String] = []

        // Verification. Each check is run on its own so that a resource edit and a broken
        // signature cannot be reported as the same thing.
        let unchecked = Verification(outcome: .notChecked, status: errSecSuccess, error: nil)
        let crypto = isUnsigned ? unchecked
            : verify(code, flags: kSecCSCheckAllArchitectures | kSecCSDoNotValidateResources)
        try Task.checkCancellation()
        let resources = isUnsigned || !isBundle ? unchecked
            : verify(code, flags: kSecCSDoNotValidateExecutable)
        try Task.checkCancellation()

        let signature = determination(unsigned: isUnsigned, adHoc: isAdHoc, crypto: crypto,
                                      resources: resources)
        let seal = resourceSeal(isBundle: isBundle, unsigned: isUnsigned, resources: resources)

        if crypto.outcome == .passed {
            evidence.append(.init(source: .verification, subject: "Cryptographic signature verifies",
                                  detail: "Checked across all architectures, resources excluded."))
        } else if let message = crypto.message {
            evidence.append(.init(source: .verification, subject: "Cryptographic signature does not verify",
                                  detail: message))
        }
        if seal.state == .valid {
            evidence.append(.init(source: .verification, subject: "Resource seal verifies",
                                  detail: "Every sealed file matches the manifest signed with the code."))
        } else if let detail = seal.detail {
            evidence.append(.init(source: .verification, subject: "Resource seal does not verify", detail: detail))
        }

        // Identity.
        let teamIdentifier = info[kSecCodeInfoTeamIdentifier as String] as? String
        let chain = SigningCertificateReader.chain(certificates, now: now)
        let type = signatureType(code, unsigned: isUnsigned, adHoc: isAdHoc, certificates: certificates,
                                 evidence: &evidence)
        let signer = signerIdentity(leaf: chain.first, teamIdentifier: teamIdentifier, type: type,
                                    unsigned: isUnsigned, adHoc: isAdHoc)
        if let teamIdentifier {
            evidence.append(.init(source: .certificate, subject: "Team identifier \(teamIdentifier)",
                                  detail: "Read from the signing certificate's organizational unit."))
        }
        if let leaf = chain.first {
            evidence.append(.init(source: .certificate, subject: "Signed by \(leaf.commonName)",
                                  detail: "Leaf certificate, SHA-256 \(leaf.fingerprintSHA256.prefix(23))…"))
        }
        try Task.checkCancellation()

        // Timestamps and the CMS envelope around the signature.
        let secureTimestamp = info[kSecCodeInfoTimestamp as String] as? Date
        let signingTime = info[kSecCodeInfoTime as String] as? Date
        if let secureTimestamp {
            evidence.append(.init(source: .signature, subject: "Secure timestamp present",
                                  detail: "Countersigned \(secureTimestamp.formatted(date: .abbreviated, time: .standard))."))
        }
        let digests = (info[kSecCodeInfoDigestAlgorithms as String] as? [NSNumber] ?? []).map { digestName($0.intValue) }
        let cmsData = info[kSecCodeInfoCMS as String] as? Data
        let cms = cmsData.map {
            CMSSummary(byteCount: $0.count, certificateCount: certificates.count, digestAlgorithms: digests,
                       signingTime: signingTime, secureTimestamp: secureTimestamp)
        }

        // The code directory, which no API returns and only the bytes hold.
        var directories: [SignatureCodeDirectory] = []
        var directoryArchitecture: String?
        var cdHash = (info[kSecCodeInfoUnique as String] as? Data)?.map { String(format: "%02x", $0) }.joined()
        if !isUnsigned {
            let executable = info[kSecCodeInfoMainExecutable as String] as? URL ?? url
            do {
                // Matching against the hash the system reported is what keeps the numbers below
                // describing the same slice as everything else on screen.
                guard allowed(executable) else { throw CocoaError(.fileReadNoPermission) }
                let read = try CodeDirectoryReader.read(at: executable, matching: cdHash)
                directories = read.directories
                directoryArchitecture = read.architecture
                if cdHash == nil { cdHash = read.directories.first { $0.isPrimary }?.cdHash }
                if let primary = read.directories.first(where: { $0.isPrimary }) {
                    evidence.append(.init(source: .codeDirectory,
                                          subject: "\(primary.codeSlots) code pages sealed",
                                          detail: "\(primary.hashType), \(primary.pageSizeText) per page, version \(primary.versionText)."))
                }
            } catch CodeDirectoryReader.ReadError.noSignature {
                // A bundle whose executable carries a detached signature is an ordinary case.
            } catch {
                issues.append("The embedded code directory could not be read: \(error.localizedDescription)")
            }
        }
        // Prefer the flags word the code directory carries; fall back to what the API reports.
        let effectiveFlags = directories.first { $0.isPrimary }?.rawFlags ?? rawFlags
        let signingFlags = effectiveFlags.map { SigningFlag.decode($0) } ?? []
        try Task.checkCancellation()

        // Entitlements, which are part of the signature rather than something beside it.
        let rawDictionary = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        let values = rawDictionary?.mapValues(PlistValue.parse) ?? [:]
        if rawDictionary == nil, info[kSecCodeInfoEntitlements as String] != nil {
            issues.append("Entitlements are present in a format this inspector cannot read.")
        }
        let entitlements = values.keys.sorted().map { Entitlement(key: $0, value: values[$0]!) }
        let rawEntitlements = rawDictionary
            .flatMap { try? PropertyListSerialization.data(fromPropertyList: $0, format: .xml, options: 0) }
            .flatMap { String(data: $0, encoding: .utf8) }

        let hardenedRuntime: EvidenceState
        if isUnsigned || effectiveFlags == nil {
            hardenedRuntime = .unknown
        } else {
            hardenedRuntime = effectiveFlags! & SecCodeSignatureFlags.runtime.rawValue != 0 ? .yes : .no
        }
        if hardenedRuntime == .yes {
            evidence.append(.init(source: .codeDirectory, subject: "Hardened Runtime enabled",
                                  detail: "CS_RUNTIME is set in the code directory flags."))
        }
        let sandbox: EvidenceState = isUnsigned ? .unknown
            : (values["com.apple.security.app-sandbox"].map { CodeSignature.booleanEvidence($0) } ?? .no)
        if sandbox != .unknown {
            evidence.append(.init(source: .entitlements, subject: "App Sandbox \(sandbox == .yes ? "enabled" : "not enabled")",
                                  detail: sandbox == .yes
                                      ? "com.apple.security.app-sandbox is true in the signed entitlements."
                                      : "The signed entitlements do not set com.apple.security.app-sandbox."))
        }
        let libraryValidation = self.libraryValidation(flags: effectiveFlags, entitlements: values, unsigned: isUnsigned)
        // Unsigned code carries no entitlements at all, so "not requested" would be a claim
        // about a list that was never there.
        let exceptions = isUnsigned ? [] : CodeSignatureAnatomy.RuntimeException.read(values)

        // Requirements, both as the system states them and as sentences.
        let designated = designatedRequirement(code)
        let others = internalRequirements(info)
        if let designated {
            evidence.append(.init(source: .requirement, subject: "Designated requirement present",
                                  detail: designated.rawValue))
        }
        let requirementOutcome: SignatureVerification.Outcome = isUnsigned ? .notChecked
            : (designated == nil ? .unavailable : satisfiesDesignated(code))

        let distribution = isUnsigned || inspectionRoot != nil ? CodeSignature.Distribution.unknown : Self.distribution(of: code)
        let ticket = stapledTicket(at: url, isBundle: isBundle)
        if ticket == .yes {
            evidence.append(.init(source: .bundle, subject: "Stapled notarization ticket present",
                                  detail: "Contents/CodeResources begins with the ticket marker s8ch."))
        }

        let verification = SignatureVerification(
            cryptographicIntegrity: crypto.outcome,
            resourceIntegrity: seal.state == .valid ? .passed : (seal.state == .invalid ? .failed : .notChecked),
            nestedCode: .notChecked,
            designatedRequirement: requirementOutcome,
            certificateChain: isUnsigned || isAdHoc ? .notChecked : (crypto.outcome == .passed ? .passed : .failed),
            onlineTrust: .notChecked,
            overall: signature.value)

        var anatomy = CodeSignatureAnatomy(
            url: url, name: name, signature: signature, signatureType: type,
            signingIdentifier: identifier, bundleIdentifier: bundleIdentifier, bundleVersion: bundleVersion,
            teamIdentifier: teamIdentifier, signer: signer, certificates: chain, secureTimestamp: secureTimestamp, signingTime: signingTime,
            cms: cms, codeDirectories: directories, codeDirectoryArchitecture: directoryArchitecture,
            cdHash: cdHash, rawFlags: effectiveFlags, flags: signingFlags,
            hardenedRuntime: hardenedRuntime, libraryValidation: libraryValidation, sandbox: sandbox,
            runtimeExceptions: exceptions, entitlements: entitlements, rawEntitlements: rawEntitlements,
            designatedRequirement: designated, requirements: others, resourceSeal: seal,
            nestedCode: [], nestedCodeIssue: nil, distribution: distribution, stapledTicket: ticket,
            gatekeeper: .notChecked, onlineTrust: .notChecked,
            verification: verification, evidence: evidence, observations: [],
            issue: issues.isEmpty ? nil : issues.joined(separator: " "), inspectedAt: now)
        anatomy = anatomy.with(observations: observations(anatomy))
        return anatomy
    }

    /// The bundle's own nested code, checked one component at a time.
    ///
    /// Separate from `analyze` because it is the expensive half: every framework and helper is
    /// a signature of its own to verify, and a reader should see the application's answer
    /// before this one is ready.
    ///
    /// Only code is asked whether it is signed. A component established to bear no executable is
    /// counted and named rather than examined, because "unsigned" said about a directory of
    /// images is a false positive in the one pane where a false positive does the most damage:
    /// a reader scanning a signature list for the single unsigned row would find one, and it
    /// would be a folder of pictures.
    ///
    ///     NO CODE != UNSIGNED CODE
    ///
    /// `unknown` is deliberately not treated as `no`. A component the scan could not classify is
    /// still examined, and whatever the signature says about it is reported as it stands.
    func nestedCode(of url: URL, teamIdentifier: String?) throws
        -> (components: [NestedCodeSignature], nonCode: [String], issue: String?) {
        guard allowed(url) else { throw CocoaError(.fileReadNoPermission) }
        var mainExecutable: URL?
        var code: SecStaticCode?
        if SecStaticCodeCreateWithPath(url.standardizedFileURL as CFURL, [], &code) == errSecSuccess, let code {
            var dictionary: CFDictionary?
            if SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dictionary) == errSecSuccess {
                mainExecutable = (dictionary as? [String: Any])?[kSecCodeInfoMainExecutable as String] as? URL
            }
        }
        if let mainExecutable, !allowed(mainExecutable) { throw CocoaError(.fileReadNoPermission) }
        let found = NestedCodeScanner.scan(bundle: url, mainExecutable: mainExecutable, limit: nestedLimit)
        var result: [NestedCodeSignature] = []
        var nonCode: [String] = []
        for component in found.components {
            try Task.checkCancellation()
            guard allowed(component.url) else { throw CocoaError(.fileReadNoPermission) }
            guard component.bearsCode != .no else {
                nonCode.append(component.path)
                continue
            }
            result.append(summarise(component, parentTeam: teamIdentifier))
        }
        return (result, nonCode, found.truncated
                ? "More than \(nestedLimit) components were found; the list below stops there."
                : nil)
    }

    /// Folds a nested-code pass into a report that was produced without one.
    ///
    /// The observations and the nested-code verdict both read the component list, so both are
    /// recomputed rather than left describing the smaller report.
    func merging(_ anatomy: CodeSignatureAnatomy, nested: [NestedCodeSignature],
                 nonCode: [String] = [], issue: String?) -> CodeSignatureAnatomy {
        let merged = anatomy.with(nestedCode: nested, issue: issue, nonCode: nonCode, observations: [])
        return merged.with(observations: observations(merged))
    }

    /// One nested component, with the relationship to its parent worked out.
    private func summarise(_ component: NestedCodeScanner.Component, parentTeam: String?) -> NestedCodeSignature {
        func result(signature: Determination<SignatureStatus>, type: SignatureType = .unknown,
                    team: String? = nil, signer: String? = nil, identifier: String? = nil,
                    issue: String? = nil) -> NestedCodeSignature {
            NestedCodeSignature(path: component.path, url: component.url, componentType: component.type,
                                signature: signature, signatureType: type, teamIdentifier: team,
                                signerName: signer, identifier: identifier,
                                relationship: relationship(team: team, type: type,
                                                           status: signature.value, parentTeam: parentTeam),
                                issue: issue)
        }

        var code: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(component.url.standardizedFileURL as CFURL, [], &code)
        guard created == errSecSuccess, let code else {
            return result(signature: determination(forCreation: created), type: .unknown,
                          issue: Self.message(created))
        }
        var dictionary: CFDictionary?
        let read = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dictionary)
        guard read == errSecSuccess, let info = dictionary as? [String: Any] else {
            return result(signature: determination(forCreation: read), issue: Self.message(read))
        }
        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        guard identifier != nil else {
            return result(signature: .known(.unsigned, Self.reading("The code carries no signing identifier.")),
                          type: .unsigned)
        }
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value
        let isAdHoc = flags.map { $0 & SecCodeSignatureFlags.adhoc.rawValue != 0 } ?? false
        let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        var evidence: [SignatureEvidence] = []
        let type = signatureType(code, unsigned: false, adHoc: isAdHoc, certificates: certificates, evidence: &evidence)
        var check = verify(code, flags: kSecCSCheckAllArchitectures)
        var note: String?
        // A component can be sealed perfectly while the envelope around it is not — a main
        // executable inside a bundle nobody signed is the ordinary case. Reporting that as a
        // broken signature would blame the wrong thing, so the code's own seal is asked about
        // separately and the envelope problem is reported as what it is.
        if check.outcome == .failed, Self.envelopeCodes.contains(check.status) {
            let own = verify(code, flags: kSecCSCheckAllArchitectures | kSecCSDoNotValidateResources)
            if own.outcome == .passed {
                note = "The code itself verifies. Its enclosing bundle's sealed resources do not: \(Self.message(check.status))"
                check = own
            }
        }
        let signature: Determination<SignatureStatus> = switch check.outcome {
        case .passed:
            .known(isAdHoc ? .adHoc : .valid,
                   Self.reading("The system verified this component's signature."))
        case .failed:
            .known(.invalid, Self.reading(
                "The system verified this component's signature and it did not pass: \(check.message ?? "no reason was reported")."))
        case .unavailable:
            .absent(Self.unverifiable(check))
        case .notChecked:
            .absent(.unknown(because: "The system did not check this component's signature."))
        }
        var signer: String?
        if let leaf = certificates.first {
            var name: CFString?
            SecCertificateCopyCommonName(leaf, &name)
            signer = name as String? ?? SecCertificateCopySubjectSummary(leaf) as String?
        }
        return result(signature: signature, type: type,
                      team: info[kSecCodeInfoTeamIdentifier as String] as? String,
                      signer: signer, identifier: identifier,
                      issue: note ?? (check.outcome == .failed ? check.message : nil))
    }

    /// Whether an embedded component belongs to the same signer as the application.
    ///
    /// A different team is reported as a third-party component, not as a problem. Vendored
    /// frameworks are signed by the people who wrote them, which is how signing is meant to work.
    private func relationship(team: String?, type: SignatureType, status: SignatureStatus?,
                              parentTeam: String?) -> SignatureRelationship {
        if type == .appleSystem { return .appleSigned }
        switch status {
        case .unsigned: return .unsigned
        case .adHoc: return .adHoc
        default: break
        }
        guard let team, let parentTeam else { return .unknown }
        return team == parentTeam ? .sameTeam : .differentTeam
    }

    // MARK: - Verification

    private struct Verification {
        let outcome: SignatureVerification.Outcome
        let status: OSStatus
        let error: CFError?
        var message: String? {
            guard let error else { return nil }
            return CFErrorCopyDescription(error) as String?
        }
    }

    private func verify(_ code: SecStaticCode, flags: UInt32) -> Verification {
        var error: Unmanaged<CFError>?
        // The system API is synchronous and cannot be interrupted; a cancelled inspection
        // discards the result rather than stopping the call.
        let status = SecStaticCodeCheckValidityWithErrors(code, SecCSFlags(rawValue: flags | offlineFlags), nil, &error)
        let value = error?.takeRetainedValue()
        switch status {
        case errSecSuccess: return Verification(outcome: .passed, status: status, error: nil)
        case errSecCSUnsigned: return Verification(outcome: .notChecked, status: status, error: value)
        case errSecCSSignatureNotVerifiable, errSecCSSignatureUnsupported, errSecCSNotSupported:
            return Verification(outcome: .unavailable, status: status, error: value)
        default: return Verification(outcome: .failed, status: status, error: value)
        }
    }

    /// The code-signing state, or the reason there is none.
    ///
    /// The order matters and is the whole invariant. A verification that could not run is peeled
    /// off *before* anything is called invalid, so an API that refused to answer can never be
    /// reported as a signature that failed. Only a verification that ran and came back negative
    /// produces `.invalid`.
    ///
    ///     known(.invalid)  the check completed and the signature did not pass
    ///     absent(...)      the check could not produce an answer at all
    private func determination(unsigned: Bool, adHoc: Bool, crypto: Verification,
                               resources: Verification) -> Determination<SignatureStatus> {
        if unsigned {
            return .known(.unsigned, Self.reading("The code carries no signing identifier."))
        }
        switch crypto.outcome {
        case .unavailable:
            return .absent(Self.unverifiable(crypto))
        case .notChecked:
            return .absent(.unknown(
                because: "The system reported the code as unsigned while its signature names an identifier, so the two readings disagree."))
        case .failed:
            return .known(.invalid, Self.reading(
                "The system verified the signature and it did not pass: \(crypto.message ?? "no reason was reported")."))
        case .passed:
            break
        }
        if resources.outcome == .failed {
            return .known(.invalid, Self.reading(
                "The code verifies and its sealed resources do not: \(resources.message ?? "no reason was reported")."))
        }
        return .known(adHoc ? .adHoc : .valid, Self.reading(
            adHoc ? "The code is sealed ad hoc: a signature with no signing identity."
                  : "The system verified the signature and the sealed resources."))
    }

    /// Derived, never asserted: the system's own verification is the evidence for it.
    private static func reading(_ detail: String) -> Confidence {
        .observed(detail, by: .codeSignature, kind: .systemReport, origin: .signature)
    }

    /// A verification that could not be completed, told apart by why it could not.
    private static func unverifiable(_ verification: Verification) -> Absence {
        switch verification.status {
        case errSecCSSignatureUnsupported, errSecCSNotSupported:
            .unavailable(because: "The system does not verify code in this form.")
        default:
            .unreadable(because: "The signature could not be examined: \(verification.message ?? "no reason was reported").")
        }
    }

    /// What a failure to even open the code means — and, in one case, what it establishes.
    ///
    /// `errSecCSUnsigned` is the exception worth naming: the system did not fail to look, it
    /// looked and found no signature. That is a determination, and the only one on this path.
    private func determination(forCreation status: OSStatus) -> Determination<SignatureStatus> {
        switch status {
        case errSecCSUnsigned:
            return .known(.unsigned, Self.reading("The system reports this code as unsigned."))
        case errSecCSSignatureNotVerifiable:
            // No remediation: this is not a permission anybody can grant.
            return .absent(.accessRestricted(
                because: "The signature could not be examined with the rights this inspector has."))
        case errSecCSBadObjectFormat, errSecCSBadBundleFormat:
            // Verified against the system: a plain directory answers with badBundleFormat, and a
            // file the loader cannot read as code with badObjectFormat. Neither is a signature
            // that failed; both are subjects the question does not apply to.
            return .absent(.notApplicable(
                because: "This is not code in a form that carries a signature, so there is no signature to examine."))
        case errSecCSSignatureUnsupported, errSecCSNotSupported:
            return .absent(.unavailable(because: "The system does not read signatures of this form."))
        default:
            return .absent(.unreadable(
                because: "The code could not be opened for examination: \(Self.message(status) ?? "no reason was reported")."))
        }
    }

    /// What the system disagreed about, named file by file where it named them.
    private func resourceSeal(isBundle: Bool, unsigned: Bool, resources: Verification) -> ResourceSeal {
        guard isBundle else {
            return ResourceSeal(state: .notApplicable, modified: [], added: [], missing: [],
                                detail: "A single file has no sealed resource manifest; the seal covers the file itself.")
        }
        guard !unsigned else { return ResourceSeal(state: .notSealed, modified: [], added: [], missing: [], detail: nil) }
        switch resources.outcome {
        case .passed: return ResourceSeal(state: .valid, modified: [], added: [], missing: [], detail: nil)
        case .notChecked: return .unchecked
        case .unavailable:
            return ResourceSeal(state: .unknown, modified: [], added: [], missing: [], detail: resources.message)
        case .failed:
            let info = resources.error.flatMap { CFErrorCopyUserInfo($0) as? [String: Any] } ?? [:]
            return ResourceSeal(state: .invalid,
                                modified: paths(info, kSecCFErrorResourceAltered),
                                added: paths(info, kSecCFErrorResourceAdded),
                                missing: paths(info, kSecCFErrorResourceMissing),
                                detail: resources.message)
        }
    }

    /// The error dictionary carries either one URL or several, depending on the failure.
    private func paths(_ info: [String: Any], _ key: CFString) -> [String] {
        switch info[key as String] {
        case let url as URL: [url.path]
        case let urls as [URL]: urls.map(\.path)
        case let text as String: [text]
        default: []
        }
    }

    // MARK: - Classification

    /// The signature's kind, decided by asking the system whether the code satisfies the
    /// requirement that defines each channel.
    ///
    /// Certificate common names are display strings and anybody can put anything in one. A leaf
    /// marker is the field Apple's own policy tests, so that is what is tested here — and the
    /// requirement that answered is recorded as the evidence.
    private func signatureType(_ code: SecStaticCode, unsigned: Bool, adHoc: Bool,
                               certificates: [SecCertificate], evidence: inout [SignatureEvidence]) -> SignatureType {
        if unsigned { return .unsigned }
        if adHoc { return .adHoc }
        if Self.satisfies(code, "anchor apple", offline: inspectionRoot != nil) == true {
            evidence.append(.init(source: .requirement, subject: "Apple system code",
                                  detail: "Satisfies the requirement anchor apple."))
            return .appleSystem
        }
        let markers: [(String, SignatureType)] = [
            ("1.2.840.113635.100.6.1.13", .developerID),
            ("1.2.840.113635.100.6.1.14", .developerIDInstaller),
            ("1.2.840.113635.100.6.1.9", .macAppStore),
            ("1.2.840.113635.100.6.1.7", .macAppDistribution),
            ("1.2.840.113635.100.6.1.8", .macInstallerDistribution),
            ("1.2.840.113635.100.6.1.12", .appleDevelopment),
            ("1.2.840.113635.100.6.1.2", .appleDevelopment),
            ("1.2.840.113635.100.6.1.4", .appleDistribution)
        ]
        for (oid, type) in markers {
            let requirement = "anchor apple generic and certificate leaf[field.\(oid)]"
            if Self.satisfies(code, requirement, offline: inspectionRoot != nil) == true {
                evidence.append(.init(source: .requirement, subject: "\(type.rawValue) signature",
                                      detail: "Satisfies \(requirement)."))
                return type
            }
        }
        return certificates.isEmpty ? .unknown : .unknownCertificate
    }

    private func signerIdentity(leaf: SigningCertificate?, teamIdentifier: String?, type: SignatureType,
                                unsigned: Bool, adHoc: Bool) -> SignerIdentity? {
        if unsigned { return nil }
        if adHoc {
            return SignerIdentity(commonName: nil, organization: nil, organizationalUnit: nil,
                                  teamIdentifier: nil, classification: .adHoc)
        }
        guard let leaf else {
            return SignerIdentity(commonName: nil, organization: nil, organizationalUnit: nil,
                                  teamIdentifier: teamIdentifier, classification: .unknown)
        }
        return SignerIdentity(commonName: leaf.commonName, organization: leaf.organization,
                              organizationalUnit: leaf.organizationalUnit,
                              teamIdentifier: teamIdentifier ?? leaf.organizationalUnit,
                              classification: type == .appleSystem ? .apple : .identifiedDeveloper)
    }

    private func libraryValidation(flags: UInt32?, entitlements: [String: PlistValue],
                                   unsigned: Bool) -> CodeSignatureAnatomy.LibraryValidation {
        if unsigned { return .unknown }
        if case .boolean(true) = entitlements["com.apple.security.cs.disable-library-validation"] {
            return .disabledByEntitlement
        }
        guard let flags else { return .unknown }
        // Either the requirement bit or the forced bit turns it on.
        return flags & 0x2000 != 0 || flags & 0x0004 != 0 ? .enabled : .notEnabled
    }

    private func stapledTicket(at url: URL, isBundle: Bool) -> EvidenceState {
        guard isBundle else { return .unknown }
        let ticket = url.appendingPathComponent("Contents/CodeResources")
        guard let handle = try? FileHandle(forReadingFrom: ticket) else { return .no }
        defer { try? handle.close() }
        // Stapled tickets begin with the marker "s8ch". The resource seal of the same name
        // lives in Contents/_CodeSignature, so the two are never confused.
        return (try? handle.read(upToCount: 4)) == Data("s8ch".utf8) ? .yes : .no
    }

    // MARK: - Requirements

    private func designatedRequirement(_ code: SecStaticCode) -> CodeRequirement? {
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess,
              let requirement else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess,
              let source = text as String? else { return nil }
        return CodeRequirement(kind: .designated, rawValue: source, clauses: CodeRequirement.explain(source))
    }

    private func satisfiesDesignated(_ code: SecStaticCode) -> SignatureVerification.Outcome {
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess,
              let requirement else { return .unavailable }
        switch SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly | offlineFlags), requirement) {
        case errSecSuccess: return .passed
        case errSecCSReqFailed: return .failed
        default: return .unavailable
        }
    }

    /// The requirements the signature carries beyond the designated one.
    ///
    /// `kSecCodeInfoRequirements` returns them as requirement source, one `kind => expression`
    /// per line. That is a structured format defined by the requirement language rather than a
    /// tool's printed output, so reading it here is not the localized-output parsing this
    /// feature otherwise refuses to do.
    private func internalRequirements(_ info: [String: Any]) -> [CodeRequirement] {
        guard let source = info[kSecCodeInfoRequirements as String] as? String else { return [] }
        let kinds: [String: CodeRequirement.Kind] = [
            "designated": .designated, "library": .library, "host": .host,
            "guest": .guest, "client": .client
        ]
        var result: [CodeRequirement] = []
        for line in source.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=>", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            guard let kind = kinds[name], kind != .designated else { continue }
            let expression = parts[1].trimmingCharacters(in: .whitespaces)
            result.append(CodeRequirement(kind: kind, rawValue: expression,
                                          clauses: CodeRequirement.explain(expression)))
        }
        return result
    }

    // MARK: - Observations

    /// Facts worth pointing out, in flat language, with the reason attached.
    ///
    /// None of these is a finding against the application. The list exists so that a reader who
    /// wants the interesting parts does not have to read every field to find them.
    private func observations(_ anatomy: CodeSignatureAnatomy) -> [SignatureObservation] {
        var result: [SignatureObservation] = []
        switch anatomy.status {
        case .valid:
            result.append(.init(tone: .confirmed, title: "Signature verifies",
                                evidence: "The cryptographic signature and the sealed resources both check out."))
        case .adHoc:
            result.append(.init(tone: .information, title: "Ad hoc signature",
                                evidence: "The contents are sealed, but no certificate and therefore no developer identity is attached."))
        case .unsigned:
            result.append(.init(tone: .information, title: "Not signed",
                                evidence: "No signature is present. Unsigned is not the same as damaged."))
        case .invalid:
            result.append(.init(tone: .notable, title: "Signature does not verify",
                                evidence: anatomy.resourceSeal.state == .invalid
                                    ? "The sealed resources no longer match the signature."
                                    : "Verification ran and did not pass."))
        default:
            result.append(.init(tone: .information, title: "Signature could not be verified",
                                evidence: anatomy.statusExplanation))
        }
        if anatomy.identifiersDiffer, let signing = anatomy.signingIdentifier, let bundle = anatomy.bundleIdentifier {
            result.append(.init(tone: .information, title: "Signing and bundle identifiers differ",
                                evidence: "Signed as \(signing); the Info.plist declares \(bundle). Ordinary in some build setups, and worth knowing."))
        }
        if anatomy.libraryValidation == .disabledByEntitlement {
            result.append(.init(tone: .notable, title: "Library validation disabled",
                                evidence: "com.apple.security.cs.disable-library-validation is set, so libraries signed by other teams may be loaded."))
        }
        for exception in anatomy.runtimeExceptions where exception.isRequested && exception.key != "com.apple.security.cs.disable-library-validation" {
            result.append(.init(tone: .information, title: "Hardened Runtime exception: \(exception.title)",
                                evidence: "\(exception.key) is set. \(exception.meaning)"))
        }
        if anatomy.hardenedRuntime == .no, anatomy.signatureType == .developerID {
            result.append(.init(tone: .notable, title: "Developer ID signature without Hardened Runtime",
                                evidence: "CS_RUNTIME is not set. Notarization has required it for new software since 2019."))
        }
        if let expired = anatomy.certificates.first(where: { $0.state == .expired }) {
            result.append(.init(tone: anatomy.secureTimestamp == nil ? .notable : .information,
                                title: "Signing certificate has expired",
                                evidence: anatomy.secureTimestamp == nil
                                    ? "\(expired.commonName) expired and there is no secure timestamp to show the code was signed while it was valid."
                                    : "\(expired.commonName) has expired, but a secure timestamp records that signing happened while it was still valid."))
        }
        if anatomy.secureTimestamp == nil, anatomy.status == .valid, anatomy.signatureType != .appleSystem {
            result.append(.init(tone: .information, title: "No secure timestamp",
                                evidence: "Without one, the signature cannot be shown to predate the certificate's expiry."))
        }
        if anatomy.stapledTicket == .no, anatomy.distribution == .notarized {
            result.append(.init(tone: .information, title: "Notarized without a stapled ticket",
                                evidence: "The ticket was accepted, but none is stored in the bundle. A stapled ticket is what lets the check work offline."))
        }
        if anatomy.codeDirectories.count > 1 {
            result.append(.init(tone: .information, title: "\(anatomy.codeDirectories.count) code directories",
                                evidence: "Hashed as \(anatomy.codeDirectories.map(\.hashType).joined(separator: " and ")), so older systems can read the same signature."))
        }
        let thirdParty = anatomy.nestedCode.filter { $0.relationship == .differentTeam }
        if !thirdParty.isEmpty {
            result.append(.init(tone: .information,
                                title: "\(thirdParty.count) third-party signed component\(thirdParty.count == 1 ? "" : "s")",
                                evidence: thirdParty.prefix(4).map { "\($0.url.lastPathComponent) (\($0.teamIdentifier ?? "no team"))" }
                                    .joined(separator: ", ")))
        }
        let adHocNested = anatomy.nestedCode.filter { $0.status == .adHoc }
        if !adHocNested.isEmpty {
            result.append(.init(tone: .information,
                                title: "\(adHocNested.count) ad hoc signed component\(adHocNested.count == 1 ? "" : "s")",
                                evidence: adHocNested.prefix(4).map(\.url.lastPathComponent).joined(separator: ", ")))
        }
        let unsignedNested = anatomy.nestedCode.filter { $0.status == .unsigned }
        if !unsignedNested.isEmpty {
            result.append(.init(tone: .notable,
                                title: "\(unsignedNested.count) unsigned component\(unsignedNested.count == 1 ? "" : "s")",
                                evidence: unsignedNested.prefix(4).map(\.url.lastPathComponent).joined(separator: ", ")))
        }
        if anatomy.invalidNestedCount > 0 {
            result.append(.init(tone: .notable, title: "Nested code does not verify",
                                evidence: anatomy.nestedCode.filter { $0.status == .invalid }
                                    .prefix(4).map(\.path).joined(separator: ", ")))
        }
        return result
    }

    // MARK: - Distribution

    /// Asks the system's own requirement language, in order of specificity.
    ///
    /// Shared with the summary inspector's reasoning: Apple's operating-system code carries no
    /// notarization ticket and is identified first, so its absence is never reported as a
    /// failed check.
    static func distribution(of code: SecStaticCode) -> CodeSignature.Distribution {
        switch satisfies(code, "anchor apple") {
        case .some(true): return .appleSystem
        case nil: return .unknown
        case .some(false): break
        }
        switch satisfies(code, "notarized") {
        case .some(true): return .notarized
        case nil: return .unknown
        case .some(false): break
        }
        switch satisfies(code, "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9]") {
        case .some(true): return .appStore
        case nil: return .unknown
        case .some(false): return .notNotarized
        }
    }

    /// `nil` when the question could not be asked, rather than a false negative.
    static func satisfies(_ code: SecStaticCode, _ requirement: String, offline: Bool = false) -> Bool? {
        var parsed: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess,
              let parsed else { return nil }
        switch SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly | (offline ? Self.noNetworkFlag : 0)), parsed) {
        case errSecSuccess: return true
        case errSecCSReqFailed, errSecCSUnsigned: return false
        default: return nil
        }
    }

    // MARK: - Failure

    private func unavailable(url: URL, name: String, signature: Determination<SignatureStatus>,
                             code: OSStatus,
                             now: Date) -> CodeSignatureAnatomy {
        CodeSignatureAnatomy(
            url: url, name: name, signature: signature,
            signatureType: signature.value == .unsigned ? .unsigned : .unknown,
            signingIdentifier: nil, bundleIdentifier: nil, bundleVersion: nil, teamIdentifier: nil,
            signer: nil, certificates: [],
            secureTimestamp: nil, signingTime: nil, cms: nil, codeDirectories: [],
            codeDirectoryArchitecture: nil, cdHash: nil, rawFlags: nil,
            flags: [], hardenedRuntime: .unknown, libraryValidation: .unknown, sandbox: .unknown,
            runtimeExceptions: [], entitlements: [], rawEntitlements: nil, designatedRequirement: nil,
            requirements: [], resourceSeal: .unchecked, nestedCode: [], nestedCodeIssue: nil,
            distribution: .unknown, stapledTicket: .unknown, gatekeeper: .notChecked, onlineTrust: .notChecked,
            verification: SignatureVerification(cryptographicIntegrity: .notChecked, resourceIntegrity: .notChecked,
                                                nestedCode: .notChecked, designatedRequirement: .notChecked,
                                                certificateChain: .notChecked, onlineTrust: .notChecked,
                                                overall: signature.value),
            evidence: [], observations: [.init(tone: .information, title: "Signature could not be read",
                                               evidence: Self.message(code))],
            issue: Self.message(code), inspectedAt: now)
    }

    /// Failures that are about the resource envelope rather than about the sealed code.
    private static let envelopeCodes: Set<OSStatus> = [
        errSecCSResourcesNotFound, errSecCSResourcesNotSealed, errSecCSResourceDirectoryFailed,
        errSecCSResourcesInvalid, errSecCSUnsealedAppRoot, errSecCSUnsealedFrameworkRoot
    ]

    static func message(_ status: OSStatus) -> String {
        "\(SecCopyErrorMessageString(status, nil) as String? ?? "Security information unavailable") (\(status))"
    }

    private func digestName(_ value: Int) -> String {
        switch value {
        case 1: "SHA-1"
        case 2: "SHA-256"
        case 3: "SHA-256 (truncated)"
        case 4: "SHA-384"
        default: "Digest \(value)"
        }
    }
}

extension CodeSignatureAnatomy {
    /// Replaces the derived parts of the report once nested code has been checked.
    ///
    /// The observations and the overall verification both read the nested results, so they are
    /// recomputed here rather than left describing a report that has since grown.
    func with(nestedCode components: [NestedCodeSignature], issue: String?,
              nonCode: [String] = [], observations extra: [SignatureObservation]) -> CodeSignatureAnatomy {
        let outcome: SignatureVerification.Outcome = components.isEmpty ? .notChecked
            : (components.contains { $0.status == .invalid } ? .failed
               : (components.allSatisfy { $0.status?.verified == true } ? .passed : .notChecked))
        return copy(nestedCode: components, nestedCodeIssue: issue, nonCode: nonCode,
                    observations: extra,
                    verification: SignatureVerification(
                        cryptographicIntegrity: verification.cryptographicIntegrity,
                        resourceIntegrity: verification.resourceIntegrity,
                        nestedCode: outcome,
                        designatedRequirement: verification.designatedRequirement,
                        certificateChain: verification.certificateChain,
                        onlineTrust: verification.onlineTrust,
                        overall: verification.overall))
    }

    func with(observations extra: [SignatureObservation]) -> CodeSignatureAnatomy {
        copy(nestedCode: nestedCode, nestedCodeIssue: nestedCodeIssue, nonCode: nonCodeComponents,
             observations: extra, verification: verification)
    }

    /// The Gatekeeper verdict, folded in after it was asked for.
    func with(gatekeeper assessment: GatekeeperAssessment) -> CodeSignatureAnatomy {
        copy(nestedCode: nestedCode, nestedCodeIssue: nestedCodeIssue, observations: observations,
             verification: verification, gatekeeper: assessment)
    }

    /// The online trust result, likewise, with the local verdict left exactly as it was.
    func with(onlineTrust check: OnlineTrustCheck) -> CodeSignatureAnatomy {
        let outcome: SignatureVerification.Outcome = switch check.verdict {
        case .valid: .passed
        case .revoked, .rejected: .failed
        case .unknown, .unableToCheck: .unavailable
        case .notChecked: .notChecked
        }
        let updated = SignatureVerification(
            cryptographicIntegrity: verification.cryptographicIntegrity,
            resourceIntegrity: verification.resourceIntegrity, nestedCode: verification.nestedCode,
            designatedRequirement: verification.designatedRequirement,
            certificateChain: verification.certificateChain,
            onlineTrust: outcome, overall: verification.overall)
        return copy(nestedCode: nestedCode, nestedCodeIssue: nestedCodeIssue, observations: observations,
                    verification: updated, onlineTrust: check)
    }

    func archivePresentation(memberPath: String) -> CodeSignatureAnatomy {
        let base = url.path
        func redact(_ value: String) -> String { value.replacingOccurrences(of: base, with: memberPath) }
        func address(_ relative: String) -> URL {
            var value = URLComponents()
            value.scheme = "app-anatomy-archive"
            value.path = "/" + memberPath + (relative.isEmpty ? "" : "/" + relative)
            return value.url ?? URL(string: "app-anatomy-archive:unavailable")!
        }
        let components = nestedCode.map { old in
            NestedCodeSignature(path: old.path, url: address(old.path), componentType: old.componentType,
                signature: old.signature, signatureType: old.signatureType,
                teamIdentifier: old.teamIdentifier, signerName: old.signerName, identifier: old.identifier,
                relationship: old.relationship, issue: old.issue.map(redact))
        }
        return copy(nestedCode: components, nestedCodeIssue: nestedCodeIssue.map(redact),
                    nonCode: nonCodeComponents, observations: observations, verification: verification,
                    archiveURL: address(""))
    }

    private func copy(nestedCode components: [NestedCodeSignature], nestedCodeIssue issue: String?,
                      nonCode: [String] = [],
                      observations: [SignatureObservation], verification: SignatureVerification,
                      gatekeeper: GatekeeperAssessment? = nil,
                      onlineTrust: OnlineTrustCheck? = nil, archiveURL: URL? = nil) -> CodeSignatureAnatomy {
        CodeSignatureAnatomy(
            url: archiveURL ?? url, name: name, signature: signature, signatureType: signatureType,
            signingIdentifier: signingIdentifier, bundleIdentifier: bundleIdentifier,
            bundleVersion: bundleVersion,
            teamIdentifier: teamIdentifier, signer: signer, certificates: certificates,
            secureTimestamp: secureTimestamp, signingTime: signingTime, cms: cms,
            codeDirectories: codeDirectories, codeDirectoryArchitecture: codeDirectoryArchitecture,
            cdHash: cdHash, rawFlags: rawFlags, flags: flags,
            hardenedRuntime: hardenedRuntime, libraryValidation: libraryValidation, sandbox: sandbox,
            runtimeExceptions: runtimeExceptions, entitlements: entitlements, rawEntitlements: rawEntitlements,
            designatedRequirement: designatedRequirement, requirements: requirements, resourceSeal: resourceSeal,
            nestedCode: components, nestedCodeIssue: issue, nonCodeComponents: nonCode,
            distribution: distribution,
            stapledTicket: stapledTicket, gatekeeper: gatekeeper ?? self.gatekeeper,
            onlineTrust: onlineTrust ?? self.onlineTrust,
            verification: verification, evidence: evidence,
            observations: observations, issue: self.issue, inspectedAt: inspectedAt)
    }
}
