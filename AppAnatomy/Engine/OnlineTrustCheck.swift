import Foundation
import Security

/// The one question this inspector cannot answer offline, asked only when somebody asks for it.
///
/// Everything else App Anatomy reports is read from the disk in front of it. Whether a signing
/// certificate has since been revoked is not on the disk: it is a fact held by the authority
/// that issued the certificate, and finding it out means talking to them. So this check is
/// never automatic, is never part of an ordinary inspection, and says plainly that it is the
/// only part of the application that uses the network.
///
/// The result distinguishes three things a simpler check would blur. Whether the chain was
/// accepted; whether revocation was *actually* checked, which the system reports separately and
/// which is false when a responder could not be reached; and whether it came back revoked.
/// An unreachable responder yields `Unknown`, never `Valid` — a positive answer nobody gave is
/// not a positive answer.
struct OnlineTrustCheck: Sendable, Equatable, Codable {
    enum Verdict: String, Sendable, Codable {
        case valid = "Valid"
        case revoked = "Revoked"
        case rejected = "Not Accepted"
        case unknown = "Unknown"
        case unableToCheck = "Unable to Check"
        case notChecked = "Not Checked"

        var explanation: String {
            switch self {
            case .valid: "The chain was accepted and revocation was confirmed with the issuing authority."
            case .revoked: "The issuing authority reports this certificate as revoked."
            case .rejected: "The chain was not accepted for this policy."
            case .unknown: "The chain was accepted, but no authority confirmed the certificate is still good. Offline, that is the honest answer rather than Valid."
            case .unableToCheck: "The check could not be run."
            case .notChecked: "Not asked. Revocation is the only thing this inspector uses the network for, so it is never checked on its own."
            }
        }

        var symbol: String {
            switch self {
            case .valid: "checkmark.seal"
            case .revoked: "xmark.seal"
            case .rejected: "exclamationmark.triangle"
            case .unknown, .unableToCheck, .notChecked: "questionmark.circle"
            }
        }
    }

    let verdict: Verdict
    /// Whether an authority actually answered, as distinct from the chain being accepted.
    let revocationChecked: Bool
    let networkAllowed: Bool
    let detail: String?
    let checkedAt: Date

    static let notChecked = OnlineTrustCheck(verdict: .notChecked, revocationChecked: false,
                                             networkAllowed: false, detail: nil, checkedAt: .distantPast)

    /// Evaluates the certificate chain of the code at `url` against a revocation policy.
    ///
    /// The chain is re-read from the file rather than carried in the model, so the check is
    /// stateless and cannot be run against a stale copy of a signature.
    static func evaluate(at url: URL, allowNetwork: Bool = true, now: Date = Date()) -> OnlineTrustCheck {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url.standardizedFileURL as CFURL, [], &code) == errSecSuccess,
              let code else {
            return unable("The code signature could not be read.", allowNetwork: allowNetwork, now: now)
        }
        var dictionary: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dictionary) == errSecSuccess,
              let info = dictionary as? [String: Any],
              let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
              !certificates.isEmpty else {
            return unable("This code carries no certificate chain, so there is nothing to check.",
                          allowNetwork: allowNetwork, now: now)
        }
        return evaluate(certificates: certificates, allowNetwork: allowNetwork, now: now)
    }

    static func evaluate(certificates: [SecCertificate], allowNetwork: Bool, now: Date = Date()) -> OnlineTrustCheck {
        // Requiring a positive response is what makes silence distinguishable from a pass:
        // without it, an unreachable responder is quietly treated as success.
        guard let revocation = SecPolicyCreateRevocation(kSecRevocationUseAnyAvailableMethod
                                                         | kSecRevocationRequirePositiveResponse) else {
            return unable("The revocation policy could not be created.", allowNetwork: allowNetwork, now: now)
        }
        var trust: SecTrust?
        let policies = [SecPolicyCreateBasicX509(), revocation] as CFArray
        guard SecTrustCreateWithCertificates(certificates as CFArray, policies, &trust) == errSecSuccess,
              let trust else {
            return unable("The certificate chain could not be evaluated.", allowNetwork: allowNetwork, now: now)
        }
        SecTrustSetNetworkFetchAllowed(trust, allowNetwork)
        var error: CFError?
        let accepted = SecTrustEvaluateWithError(trust, &error)
        let result = SecTrustCopyResult(trust) as? [String: Any] ?? [:]
        let checked = (result["TrustRevocationChecked"] as? NSNumber)?.boolValue ?? false
        let message = error.flatMap { CFErrorCopyDescription($0) as String? }

        let verdict: Verdict
        if accepted {
            verdict = checked ? .valid : .unknown
        } else if let error, isRevocation(error) {
            verdict = .revoked
        } else if !checked, !allowNetwork {
            verdict = .unknown
        } else {
            verdict = .rejected
        }
        return OnlineTrustCheck(verdict: verdict, revocationChecked: checked, networkAllowed: allowNetwork,
                                detail: message, checkedAt: now)
    }

    /// Whether a failure was specifically a revocation, rather than any other trust problem.
    private static func isRevocation(_ error: CFError) -> Bool {
        let code = CFErrorGetCode(error)
        // errSecCertificateRevoked, and the trust-result reason the same failure carries.
        if code == -67820 { return true }
        let description = (CFErrorCopyDescription(error) as String?) ?? ""
        // Matching text is a last resort and only ever *adds* a revoked verdict on top of a
        // failure that already happened; nothing is reported as good on the strength of it.
        return description.contains("Revocation") || description.contains("revoked")
    }

    private static func unable(_ detail: String, allowNetwork: Bool, now: Date) -> OnlineTrustCheck {
        OnlineTrustCheck(verdict: .unableToCheck, revocationChecked: false,
                         networkAllowed: allowNetwork, detail: detail, checkedAt: now)
    }
}
