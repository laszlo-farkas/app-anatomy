import Foundation
import Security

/// What a background component's own signature says about which application it belongs to.
///
/// This is the join between the Code Signature Inspector and Uninstall Anatomy, and it closes
/// a real gap. A helper tool, an XPC service or an updater sitting outside the bundle is
/// otherwise attributed by its *name*: `com.vendor.app.helper` reads like it belongs, and a
/// helper the vendor named something else does not read like anything at all. The signature
/// answers the same question with a fact instead of a resemblance — the signing identifier
/// names the component, and the Team ID names who built it.
///
/// The weights are deliberately not equal, because the two facts are not equally strong.
///
/// - A signing identifier equal to the application's own identifier, or to one of the
///   components the bundle ships, is **decisive**: nobody else can sign code under it.
/// - A Team ID match is **strong**, never decisive, and never enough to create a finding on
///   its own. A team is a *vendor*, not an application: Google's updater carries Chrome's team
///   identifier and belongs to every Google application on the Mac. Treating that as proof of
///   ownership is exactly how an uninstaller deletes something another app still needs.
/// - A different Team ID is recorded as a **caveat** rather than as a refutation. Vendors
///   change teams, and a component can legitimately be signed by whoever wrote it.
enum SigningOwnership {
    /// The identity a file's signature claims, read without verifying it.
    ///
    /// Verification is deliberately not done here: this runs over every background component a
    /// scan turns up, and hashing each one would cost seconds for an answer about *ownership*
    /// that the identity alone gives. What the signature claims is enough to attribute a file;
    /// whether it still verifies is the Code Signature Inspector's question, one click away.
    struct Identity: Sendable, Equatable {
        let signingIdentifier: String?
        let teamIdentifier: String?
        let presence: CodeSignature.Presence
    }

    static func identity(at url: URL) -> Identity? {
        var code: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(url.standardizedFileURL as CFURL, [], &code)
        guard created == errSecSuccess, let code else {
            return created == errSecCSUnsigned
                ? Identity(signingIdentifier: nil, teamIdentifier: nil, presence: .unsigned) : nil
        }
        var dictionary: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dictionary) == errSecSuccess,
              let info = dictionary as? [String: Any] else { return nil }
        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value
        let presence: CodeSignature.Presence = identifier == nil ? .unsigned
            : (flags.map { $0 & SecCodeSignatureFlags.adhoc.rawValue != 0 } == true ? .adHoc : .signed)
        return Identity(signingIdentifier: identifier,
                        teamIdentifier: info[kSecCodeInfoTeamIdentifier as String] as? String,
                        presence: presence)
    }

    /// What the signature of one file adds to the case for it belonging to this application.
    ///
    /// Returns nothing at all for a file with no signature to read, rather than a caveat about
    /// it: plenty of legitimate helper data is not code, and complaining that a preferences
    /// file is unsigned would be noise. `unsignedIsNotable` is set only where the file is code
    /// that was expected to carry an identity.
    static func evidence(at url: URL, request: ApplicationIdentity,
                         unsignedIsNotable: Bool = false) -> [Evidence] {
        guard let identity = identity(at: url) else { return [] }
        return evidence(for: identity, request: request, unsignedIsNotable: unsignedIsNotable)
    }

    /// The same reasoning against an identity already read, so every branch can be tested
    /// without a certificate this Mac has no way to issue.
    static func evidence(for identity: Identity, request: ApplicationIdentity,
                         unsignedIsNotable: Bool = false) -> [Evidence] {
        var evidence: [Evidence] = []

        if let signed = identity.signingIdentifier, !signed.isEmpty {
            if let bundleIdentifier = request.bundleIdentifier, !bundleIdentifier.isEmpty {
                if signed == bundleIdentifier {
                    evidence.append(.init(kind: .signingIdentifier,
                                          description: "Its code signature identifies it as \(signed), this application itself.",
                                          weight: .decisive, origin: .signature))
                } else if signed.hasPrefix(bundleIdentifier + ".") {
                    evidence.append(.init(kind: .signingIdentifier,
                                          description: "It is signed as \(signed), inside this application's identifier namespace. A signed identifier is the code's own claim, not a filename.",
                                          weight: .strong, origin: .signature))
                }
            }
            if let component = request.components.first(where: { $0.identifier == signed }) {
                evidence.append(.init(kind: .componentIdentifier,
                                      description: "It is signed as \(signed), the \(component.kind.rawValue) this application ships.",
                                      weight: .decisive, origin: .signature))
            }
        }

        if let team = identity.teamIdentifier, !team.isEmpty {
            if let ours = request.teamIdentifier, !ours.isEmpty {
                if team == ours {
                    evidence.append(.init(kind: .teamIdentifierMatch,
                                          description: "Signed by development team \(team), the team that signed this application. A team is a vendor rather than one app, so this shows who built it, not that this app alone owns it.",
                                          weight: .strong, origin: .signature))
                } else {
                    evidence.append(.init(kind: .signedByAnotherTeam,
                                          description: "Signed by development team \(team), not \(ours), which signed this application. That is ordinary for a third-party component and worth knowing before removing it.",
                                          weight: .strong, origin: .signature, polarity: .contradicts))
                }
            } else {
                evidence.append(.init(kind: .teamIdentifierMatch,
                                      description: "Signed by development team \(team). This application's own team could not be established, so the two cannot be compared.",
                                      weight: .moderate, origin: .signature))
            }
        }

        switch identity.presence {
        case .adHoc where unsignedIsNotable:
            evidence.append(.init(kind: .signedByAnotherTeam,
                                  description: "Sealed ad hoc, with no signing identity, so its signature names no owner to compare.",
                                  weight: .weak, origin: .signature, polarity: .context))
        case .unsigned where unsignedIsNotable:
            evidence.append(.init(kind: .signedByAnotherTeam,
                                  description: "Carries no code signature, so nothing in the file itself names who it belongs to.",
                                  weight: .weak, origin: .signature, polarity: .context))
        default:
            break
        }
        return evidence
    }

    /// Whether a signature alone establishes that a file is this application's own.
    ///
    /// Used where a finding has to be *created* from the signature rather than strengthened by
    /// it. Only a signed identifier qualifies, never a Team ID, for the reason above.
    static func establishesOwnership(_ evidence: [Evidence]) -> Bool {
        evidence.contains { $0.weight == .decisive && $0.origin == .signature }
    }
}
