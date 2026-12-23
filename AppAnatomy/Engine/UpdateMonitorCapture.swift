import CryptoKit
import Darwin
import Foundation
import Security

/// One explicitly reviewed installed path and signing identity. No background
/// polling, writes, network inspection, or permission database access here.
/// A replacement between observations is allowed only at the same path and
/// signing identity; a replacement during one observation is not.
enum UpdateMonitorCapture {
    struct SignedVersion: Equatable, Sendable {
        let identifier: String
        let team: String
        let version: String?
        let build: String?
        // The Security.framework code-directory identity for the selected
        // architecture. All architectures are validated independently.
        let codeDirectory: Data
        let codeHashes: [Data]
        var rootCapabilities: UpdateMonitorEvidence.Section<UpdateMonitorEvidence.PrivacyFact> = .unavailable

        /// Derived from the locally returned root code-directory values,
        /// not a whole-file digest or exhaustive per-architecture inventory.
        /// Sorted, length-framed values prevent ordering/concatenation
        /// ambiguity. No raw signature identifiers are retained in history.
        var fingerprint: String? {
            guard (1...64).contains(codeDirectory.count),(1...16).contains(codeHashes.count),
                  codeHashes.allSatisfy({(1...64).contains($0.count)}) else{return nil}
            var input=Data("app-anatomy-root-signature-v1".utf8)
            input.append(UInt8(codeDirectory.count));input.append(codeDirectory)
            let sorted=Set(codeHashes).sorted{$0.lexicographicallyPrecedes($1)}
            input.append(UInt8(sorted.count))
            for hash in sorted {input.append(UInt8(hash.count));input.append(hash)}
            return SHA256.hash(data:input).map{String(format:"%02x",$0)}.joined()
        }

        func summary(at date: Date) -> CodeSignature {
            .init(presence: .signed, validation: .passed, identifier: identifier,
                  teamID: team, certificates: [], hardenedRuntime: .unknown,
                  sandbox: .unknown, entitlements: [], rawEntitlements: nil,
                  distribution: .unknown, issue: nil, inspectedAt: date)
        }
    }

    enum Verification: Equatable, Sendable {
        case valid(SignedVersion)
        case invalid
        case unavailable
    }

    struct Approval: Equatable, Sendable {
        fileprivate let url: URL
        fileprivate let identifier: String
        fileprivate let team: String
        fileprivate let generation: UUID
        let scope: UpdateMonitorEvidence.Scope
        var reviewedPath: String { url.path }
    }

    enum Outcome: Equatable, Sendable {
        case accepted(UpdateMonitorEvidence)
        case notApproved
        case changed
        case signingIdentityChanged
        case invalidSignature
        case unavailable
    }

    private struct Root {
        let fd: Int32
        let initial: stat
        let url: URL

        static func open(_ url: URL) -> Root? {
            guard url.isFileURL, (url.host ?? "").isEmpty,
                  url.pathExtension.lowercased() == "app",
                  url.standardizedFileURL.path == url.path,
                  url.resolvingSymlinksInPath().path == url.path, !Task.isCancelled else { return nil }
            let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            var value = stat()
            guard fstat(fd, &value) == 0, value.st_mode & S_IFMT == S_IFDIR else {
                close(fd); return nil
            }
            let root = Root(fd: fd, initial: value, url: URL(fileURLWithPath: url.path, isDirectory: true))
            guard root.current else { close(fd); return nil }
            return root
        }

        var current: Bool {
            var opened = stat(), named = stat()
            return fstat(fd, &opened) == 0 && lstat(url.path, &named) == 0 &&
                BundleDownloadProvenance.sameIdentity(initial, opened) &&
                BundleDownloadProvenance.sameIdentity(opened, named) &&
                url.resolvingSymlinksInPath().path == url.path
        }
    }

    /// The caller presents the currently selected installed report and
    /// signature for review. Approval is in-memory and is not inferred from
    /// a selection/open action or a matching bundle identifier alone.
    static func approve(subject: BundleDownloadProvenance.Subject,
                        reviewedVersion: String?, reviewedBuild: String?,
                        reviewedSignature: CodeSignature?, explicitlyApproved: Bool,
                        verify: (URL) -> Verification = verifyOffline) -> Approval? {
        guard explicitlyApproved, !Task.isCancelled, let signature = reviewedSignature,
              let id = signature.identifier, let team = signature.teamID,
              signature.inspectedAt >= subject.inspectionDate,
              let approvedScope = UpdateMonitorEvidence.Scope.installed(subject: subject,
                  declaredID: id, signature: signature),
              let root = Root.open(subject.url) else { return nil }
        defer { close(root.fd) }
        guard case .valid(let verified) = verify(root.url), root.current, !Task.isCancelled,
              verified.identifier == id, verified.team == team,
              verified.version == reviewedVersion, verified.build == reviewedBuild else { return nil }
        return .init(url: root.url, identifier: id, team: team, generation: UUID(), scope: approvedScope)
    }

    /// Resume only an exact persisted opt-in whose current generation is
    /// independently checked by the registry owner. A new process receives
    /// a new ephemeral capture generation, never a restored capture receipt.
    enum ResumeOutcome: Sendable {
        case approved(Approval), notApproved, unavailable, reviewRequired
    }

    static func resume(_ entry: UpdateMonitorEnrollment.Entry, stillApproved: () -> Bool,
                       verify: (URL) -> Verification = verifyOffline) -> Approval? {
        guard case .approved(let approval)=resumeOutcome(entry,stillApproved:stillApproved,verify:verify)
        else { return nil }
        return approval
    }

    static func resumeOutcome(_ entry: UpdateMonitorEnrollment.Entry, stillApproved: () -> Bool,
                              verify: (URL) -> Verification = verifyOffline) -> ResumeOutcome {
        guard stillApproved(), !Task.isCancelled else { return .notApproved }
        guard LaunchdDeclaration.validPath(entry.path,absolute:true),
              let root=Root.open(URL(fileURLWithPath:entry.path,isDirectory:true))
        else { return .unavailable }
        defer { close(root.fd) }
        guard root.url.path==entry.path else { return .reviewRequired }
        let result=verify(root.url)
        guard stillApproved(), !Task.isCancelled else { return .notApproved }
        guard root.current else { return .unavailable }
        switch result {
        case .unavailable: return .unavailable
        case .invalid: return .reviewRequired
        case .valid(let verified):
            let date=Date()
            guard let subject=BundleDownloadProvenance.Subject.installed(root.url,report:root.url,
                      analysis:root.url,downloaded:false,inspectionDate:date),
                  let scope=UpdateMonitorEvidence.Scope.installed(subject:subject,
                      declaredID:verified.identifier,signature:verified.summary(at:date)),
                  scope==entry.scope else { return .reviewRequired }
            return .approved(.init(url:root.url,identifier:verified.identifier,team:verified.team,
                        generation:UUID(),scope:scope))
        }
    }

    /// One completed, ephemeral capture bound to the exact approval generation.
    /// A later re-enrollment at the same path cannot resurrect an old attempt.
    struct CapturedAttempt: Equatable, Sendable {
        fileprivate let generation: UUID
        let scope: UpdateMonitorEvidence.Scope
        let attemptedAt: Date
        let outcome: Outcome

        func matches(_ approval: Approval) -> Bool {
            generation == approval.generation && scope == approval.scope
        }
    }

    static func captureAttempt(_ approval: Approval?, stillApproved: () -> Bool,
                               verify: (URL) -> Verification = verifyOffline) async -> CapturedAttempt? {
        guard let approval, stillApproved(), !Task.isCancelled else { return nil }
        let outcome = await capture(approval, stillApproved: stillApproved, verify: verify)
        guard outcome != .notApproved, stillApproved(), !Task.isCancelled else { return nil }
        return .init(generation: approval.generation, scope: approval.scope,
                     attemptedAt: Date(), outcome: outcome)
    }

    /// Fresh scoped capture, with exact root held throughout. No old cached
    /// scan is accepted. A changed signing identity is not a new baseline.
    static func capture(_ approval: Approval?, stillApproved: () -> Bool,
                        verify: (URL) -> Verification = verifyOffline) async -> Outcome {
        guard let approval, stillApproved(), !Task.isCancelled else { return .notApproved }
        guard let root = Root.open(approval.url) else { return .unavailable }
        defer { close(root.fd) }
        let first = verify(root.url)
        guard root.current else { return .changed }
        guard stillApproved(), !Task.isCancelled else { return .notApproved }
        let signed: SignedVersion
        switch first {
        case .valid(let value): signed = value
        case .invalid: return .invalidSignature
        case .unavailable: return .unavailable
        }
        guard signed.identifier == approval.identifier, signed.team == approval.team else {
            return .signingIdentityChanged
        }
        do {
            let report = try AnatomyEngine().inspect(at: root.url)
            guard root.current else { return .changed }
            guard stillApproved(), !Task.isCancelled else { return .notApproved }
            guard report.metadata?.identifier == signed.identifier,
                  report.metadata?.version == signed.version, report.metadata?.build == signed.build
            else { return .changed }
            let signature = signed.summary(at: Date())
            // The ordinary analyzer can check nested signatures and trust;
            // this capture never enters those online-capable paths.
            var analyzer = BundleAnalyzer()
            analyzer.signingBudget = 0
            let bundle = await analyzer.analyze(report: report, signature: signature)
            let privacy = try PrivacyInspector(permissions: DownloadedPrivacyPermissionProvider(),
                options: .init(readsCapabilities: false)).inspect(at: root.url, signature: signature)
            guard root.current else { return .changed }
            guard stillApproved(), !Task.isCancelled else { return .notApproved }
            let nested=UpdateMonitorNestedCode.scan(report:report,bundle:bundle,stillApproved:stillApproved)
            guard root.current else{return .changed}
            guard stillApproved(),!Task.isCancelled else{return .notApproved}
            let last = verify(root.url)
            guard root.current else { return .changed }
            guard stillApproved(), !Task.isCancelled else { return .notApproved }
            switch last {
            case .invalid: return .invalidSignature
            case .unavailable: return .unavailable
            case .valid(let current):
                guard current.identifier == approval.identifier, current.team == approval.team else {
                    return .signingIdentityChanged
                }
                guard current == signed else { return .changed }
            }
            guard let subject = BundleDownloadProvenance.Subject.installed(root.url, report: report.root.url,
                      analysis: bundle.url, downloaded: false, inspectionDate: report.inspectedAt),
                  case .accepted(let evidence) = UpdateMonitorEvidence.project(approvedScope: approval.scope,
                     subject: subject, report: report, bundle: bundle, privacy: privacy, signature: signature, rootCodeFingerprint: signed.fingerprint, rootCapabilities: signed.rootCapabilities,nestedCode:nested)
            else { return .unavailable }
            return .accepted(evidence)
        } catch is CancellationError {
            return .notApproved
        } catch {
            return root.current ? .unavailable : .changed
        }
    }

    /// Offline code/resource validation for all executable architectures.
    /// No Gatekeeper, notoriety, notarization, revocation or trust claim.
    static func verifyOffline(_ url: URL) -> Verification {
        guard !Task.isCancelled else { return .unavailable }
        var code: SecStaticCode?
        let creation = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard creation == errSecSuccess, let code else { return classify(creation) }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode |
                               SecCSFlags.noNetworkAccess.rawValue)
        let result = SecStaticCodeCheckValidity(code, flags, nil)
        guard !Task.isCancelled else { return .unavailable }
        guard result == errSecSuccess else { return classify(result) }
        var dictionary: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dictionary) == errSecSuccess,
              let info = dictionary as? [String: Any],
              let rawFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value,
              let identifier = info[kSecCodeInfoIdentifier as String] as? String,
              let sealed = info[kSecCodeInfoPList as String] as? [String: Any],
              sealed["CFBundleIdentifier"] as? String == identifier else { return .unavailable }
        guard rawFlags & SecCodeSignatureFlags.adhoc.rawValue == 0 else { return .invalid }
        guard let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
              let unique = info[kSecCodeInfoUnique as String] as? Data, (1...64).contains(unique.count),
              let hashes = info[kSecCodeInfoCdHashes as String] as? [Data],
              (1...16).contains(hashes.count), hashes.allSatisfy({ (1...64).contains($0.count) })
        else { return .unavailable }
        func string(_ key: String) -> String? { sealed[key] as? String }
        return .valid(.init(identifier: identifier, team: team, version: string("CFBundleShortVersionString"),
                           build: string("CFBundleVersion"), codeDirectory: unique, codeHashes: hashes,
                           rootCapabilities: rootCapabilityKeys(info[kSecCodeInfoEntitlementsDict as String])))
    }

    /// Catalogued signed capabilities for the root architecture selected by
    /// Security.framework. Never store entitlement values, exception targets,
    /// unknown entitlement keys, or treat a missing dictionary as empty.
    static func rootCapabilityKeys(_ raw: Any?) -> UpdateMonitorEvidence.Section<UpdateMonitorEvidence.PrivacyFact> {
        guard let raw else { return .unavailable }
        guard let dictionary = raw as? [String: Any], dictionary.count <= 256 else { return .partial }
        var rows = Set<UpdateMonitorEvidence.PrivacyFact>()
        for definition in PrivacyCatalog.capabilities {
            guard let value = dictionary[definition.key] else { continue }
            let active: Bool
            if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                active = number.boolValue
            } else if definition.key.hasPrefix("com.apple.security.temporary-exception."),
                      let values = value as? [String], values.count <= 128,
                      values.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 4096 }) {
                active = !values.isEmpty
            } else {
                // Unexpected value type cannot establish a complete comparison.
                return .partial
            }
            if active {
                rows.insert(.init(component: ".", category: definition.category.rawValue, key: definition.key))
            }
        }
        return .complete(rows)
    }

    private static func classify(_ status: OSStatus) -> Verification {
        switch status {
        case errSecCSUnsigned, errSecCSSignatureFailed, errSecCSResourcesNotSealed, errSecCSResourcesNotFound,
             errSecCSResourcesInvalid, errSecCSBadResource, errSecCSResourceRulesInvalid,
             errSecCSInfoPlistFailed, errSecCSResourceDirectoryFailed, errSecCSUnsignedNestedCode:
            return .invalid
        default: return .unavailable
        }
    }
}
