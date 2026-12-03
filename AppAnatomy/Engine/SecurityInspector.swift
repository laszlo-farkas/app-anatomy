import Foundation
import Security

struct SecurityInspector: Sendable {
    func inspect(at url: URL) throws -> CodeSignature {
        try Task.checkCancellation()
        var code: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard createStatus == errSecSuccess, let code else { return unavailable(createStatus) }
        var dictionary: CFDictionary?
        let infoStatus = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dictionary)
        guard infoStatus == errSecSuccess, let info = dictionary as? [String: Any] else {
            return unavailable(infoStatus)
        }
        try Task.checkCancellation()
        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value
        let presence: CodeSignature.Presence = identifier == nil ? .unsigned :
            (flags.map { $0 & SecCodeSignatureFlags.adhoc.rawValue != 0 } == true ? .adHoc : .signed)
        // The system API is synchronous and cannot be interrupted mid-call. Results are discarded on cancellation.
        let validationStatus = presence == .unsigned ? errSecCSUnsigned : SecStaticCodeCheckValidity(
            code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil)
        try Task.checkCancellation()
        let rawDictionary = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        let values = rawDictionary?.mapValues(PlistValue.parse)
        let hasUnparsedEntitlements = rawDictionary == nil && info[kSecCodeInfoEntitlements as String] != nil
        var sandbox: EvidenceState = .unknown
        if presence != .unsigned, !hasUnparsedEntitlements {
            sandbox = values?["com.apple.security.app-sandbox"].map { CodeSignature.booleanEvidence($0) } ?? .no
        }
        let raw = rawDictionary.flatMap {
            try? PropertyListSerialization.data(fromPropertyList: $0, format: .xml, options: 0)
        }.flatMap { String(data: $0, encoding: .utf8) }
        let distribution = presence == .unsigned ? CodeSignature.Distribution.unknown : Self.distribution(of: code)
        try Task.checkCancellation()
        return CodeSignature(
            presence: presence, validation: presence == .unsigned ? .notChecked : (validationStatus == errSecSuccess ? .passed : .failed),
            identifier: identifier, teamID: info[kSecCodeInfoTeamIdentifier as String] as? String,
            certificates: (info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []).map {
                SecCertificateCopySubjectSummary($0) as String? ?? "Unnamed Certificate"
            },
            hardenedRuntime: presence == .unsigned ? .unknown : flags.map { $0 & SecCodeSignatureFlags.runtime.rawValue != 0 ? .yes : .no } ?? .unknown,
            sandbox: sandbox,
            entitlements: (values ?? [:]).keys.sorted().map { Entitlement(key: $0, value: values![$0]!) },
            rawEntitlements: raw,
            distribution: distribution,
            issue: validationStatus == errSecSuccess || presence == .unsigned ?
                (hasUnparsedEntitlements ? "Entitlements are present in an unsupported format." : nil) : Self.message(validationStatus),
            inspectedAt: Date()
        )
    }

    private func unavailable(_ status: OSStatus) -> CodeSignature {
        CodeSignature(presence: status == errSecCSUnsigned ? .unsigned : .unknown, validation: .notChecked,
                      identifier: nil, teamID: nil, certificates: [], hardenedRuntime: .unknown, sandbox: .unknown,
                      entitlements: [], rawEntitlements: nil, distribution: .unknown,
                      issue: Self.message(status), inspectedAt: Date())
    }

    /// Both the distribution question and the error wording are shared with the deep
    /// analyzer, so the summary and the Code Signature section can never disagree about them.
    private static func distribution(of code: SecStaticCode) -> CodeSignature.Distribution {
        CodeSignatureAnalyzer.distribution(of: code)
    }

    private static func message(_ status: OSStatus) -> String { CodeSignatureAnalyzer.message(status) }

    /// The entitlements a piece of code carries, and nothing else.
    ///
    /// Separate from `inspect` because it answers a different question at a different price.
    /// Verification hashes every sealed file, which is right when the question is "does this
    /// signature hold" and wrong when it is "what capabilities does this framework declare" —
    /// asked once per embedded component, that check would turn a privacy scan into a minute of
    /// hashing. Nothing here claims the signature is valid; an unverified entitlement is a
    /// declaration, which is exactly how the privacy inspector reports it.
    static func entitlements(at url: URL) -> [Entitlement] {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return [] }
        var dictionary: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dictionary) == errSecSuccess,
              let info = dictionary as? [String: Any],
              let raw = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] else { return [] }
        let values = raw.mapValues(PlistValue.parse)
        return values.keys.sorted().map { Entitlement(key: $0, value: values[$0]!) }
    }
}
