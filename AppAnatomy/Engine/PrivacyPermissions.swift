import Foundation

/// Answers "has the person using this Mac allowed it?" — or says, honestly, that it cannot.
///
/// The provider is a protocol for two reasons. The first is testing: the four layers have to
/// behave correctly for Granted, Denied, Not Determined, Unknown and Unavailable, and only an
/// injectable source can exercise all five. The second is that the answer is a platform question,
/// and if macOS ever offers a supported way to read another application's privacy decisions, one
/// type changes and nothing else does.
protocol PrivacyPermissionProviding: Sendable {
    func permission(for category: PrivacyCategory, bundleIdentifier: String?, now: Date) -> PrivacyPermission
}

/// What macOS will actually tell one application about another's privacy decisions: nothing.
///
/// This was checked rather than assumed. The system frameworks expose the *current process's*
/// status and nothing else — `AVCaptureDevice.authorizationStatus`, `CGPreflightScreenCaptureAccess`,
/// `AXIsProcessTrusted` and the rest all answer for the caller. `tccutil` resets decisions and
/// cannot read them. That leaves the TCC databases, and reading them directly is unsupported:
/// the schema is private and changes between releases, the user-level file needs Full Disk
/// Access, and the system-level one is protected beyond that. An inspector that went around the
/// privacy system to report on the privacy system would be the wrong tool no matter how good the
/// output looked.
///
/// So this provider returns Unavailable, with the reason attached, for every category. It is the
/// true answer, and a true Unknown beats a plausible invention — which is the whole argument of
/// this feature.
struct SystemPrivacyPermissionProvider: PrivacyPermissionProviding {
    func permission(for category: PrivacyCategory, bundleIdentifier: String?, now: Date) -> PrivacyPermission {
        PrivacyPermission(
            category: category,
            state: .unavailable,
            source: .unavailable,
            checkedAt: now,
            evidence: [PrivacyEvidence(
                kind: .permission, source: .unavailable, location: nil, key: nil, value: nil,
                detail: """
                    macOS records \(category.rawValue.lowercased()) decisions in the Transparency, \
                    Consent and Control system, which has no public API for reading another \
                    application's state. App Anatomy does not read the TCC databases directly: \
                    that is unsupported, and inspecting the privacy system by circumventing it \
                    would not be inspection.
                    """)])
    }
}

/// Answers "has it actually been seen doing this?".
protocol PrivacyActivityProviding: Sendable {
    func activity(for category: PrivacyCategory, bundleIdentifier: String?) -> PrivacyActivity
}

/// The static inspector's answer: nobody is watching.
///
/// Not Monitored is carefully not Not Observed. Not Observed would imply something looked and saw
/// nothing, which is a claim; Not Monitored says no one looked, which is a fact. The distinction
/// matters because "no activity observed" is the single easiest privacy statement to misread as
/// "this app never uses your camera", and it never means that.
struct UnmonitoredPrivacyActivityProvider: PrivacyActivityProviding {
    func activity(for category: PrivacyCategory, bundleIdentifier: String?) -> PrivacyActivity {
        PrivacyActivity(category: category, state: .notMonitored, source: .unavailable,
                        component: nil, observedAt: nil)
    }
}

/// Answers "what capabilities does this code carry?".
///
/// Injectable for the same two reasons as the other two providers. A test cannot mint a signed
/// bundle, and the capability layer is exactly the part that has to behave correctly when an
/// entitlement is present, absent, or set to false — so the entitlements have to be something a
/// test can hand over.
protocol PrivacyCapabilitySource: Sendable {
    func entitlements(at url: URL) -> [Entitlement]
}

/// Reads them out of the code signature, without verifying it.
struct SignatureCapabilitySource: PrivacyCapabilitySource {
    func entitlements(at url: URL) -> [Entitlement] { SecurityInspector.entitlements(at: url) }
}


/// Downloaded items never consult provider state for an installed app with
/// the same identifier, even if a future platform exposes that capability.
struct DownloadedPrivacyPermissionProvider: PrivacyPermissionProviding {
    func permission(for category: PrivacyCategory, bundleIdentifier: String?, now: Date) -> PrivacyPermission {
        PrivacyPermission(category: category, state: .unavailable, source: .unavailable,
            checkedAt: now, evidence: [.init(kind: .permission, source: .unavailable, location: nil,
                key: nil, value: nil, detail: "Not available for a downloaded app. No installed-app permission was consulted.")])
    }
}
