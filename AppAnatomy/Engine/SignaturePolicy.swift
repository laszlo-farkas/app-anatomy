import Foundation

/// The checks a build pipeline wants to make about a signature, written down once.
///
/// This is the part of the feature that has to be blunt. An inspector reports and lets a person
/// judge; a pipeline needs a yes or a no, because it is going to either ship the build or stop.
/// So a policy states its expectations up front and the result says which of them were met.
///
/// Two rules keep it honest even so. A check nobody set is not a check that passed — it is
/// absent from the result entirely. And a fact that could not be established fails a check that
/// required it rather than being waved through, because "we could not tell" is not "yes" when
/// somebody is about to ship on the strength of it.
struct SignaturePolicy: Sendable, Equatable, Codable {
    var expectedTeamIdentifier: String?
    var expectedBundleIdentifier: String?
    var expectedSigningIdentifier: String?
    var requiresValidSignature = false
    var requiresHardenedRuntime = false
    var requiresSandbox = false
    var requiresNotarization = false
    var requiresSecureTimestamp = false
    var requiresValidNestedCode = false
    var requiresSameTeamNestedCode = false
    var requiredEntitlements: [String] = []
    var forbiddenEntitlements: [String] = []

    var isEmpty: Bool { self == SignaturePolicy() }

    struct Check: Sendable, Equatable, Codable, Identifiable {
        let name: String
        let passed: Bool
        let expected: String
        let actual: String
        var id: String { name }
    }

    struct Result: Sendable, Equatable, Codable {
        let subject: String
        let checks: [Check]
        let evaluatedAt: Date

        var passed: Bool { checks.allSatisfy(\.passed) }
        var failures: [Check] { checks.filter { !$0.passed } }

        var summary: String {
            checks.isEmpty
                ? "No policy was given, so nothing was required of this signature."
                : (passed ? "\(checks.count) of \(checks.count) checks passed."
                          : "\(failures.count) of \(checks.count) checks failed.")
        }
    }

    func evaluate(_ anatomy: CodeSignatureAnatomy, now: Date = Date()) -> Result {
        var checks: [Check] = []

        func check(_ name: String, expected: String, actual: String?, passed: Bool) {
            checks.append(Check(name: name, passed: passed, expected: expected, actual: actual ?? "none"))
        }

        if let team = expectedTeamIdentifier {
            check("Team identifier", expected: team, actual: anatomy.teamIdentifier,
                  passed: anatomy.teamIdentifier == team)
        }
        if let identifier = expectedBundleIdentifier {
            check("Bundle identifier", expected: identifier, actual: anatomy.bundleIdentifier,
                  passed: anatomy.bundleIdentifier == identifier)
        }
        if let identifier = expectedSigningIdentifier {
            check("Signing identifier", expected: identifier, actual: anatomy.signingIdentifier,
                  passed: anatomy.signingIdentifier == identifier)
        }
        if requiresValidSignature {
            check("Signature verifies", expected: SignatureStatus.valid.rawValue,
                  actual: anatomy.statusLabel, passed: anatomy.status == .valid)
        }
        if requiresHardenedRuntime {
            check("Hardened Runtime", expected: "Enabled", actual: anatomy.hardenedRuntime.rawValue,
                  passed: anatomy.hardenedRuntime == .yes)
        }
        if requiresSandbox {
            check("App Sandbox", expected: "Enabled", actual: anatomy.sandbox.rawValue,
                  passed: anatomy.sandbox == .yes)
        }
        if requiresNotarization {
            check("Notarization", expected: CodeSignature.Distribution.notarized.rawValue,
                  actual: anatomy.distribution.rawValue, passed: anatomy.distribution == .notarized)
        }
        if requiresSecureTimestamp {
            check("Secure timestamp", expected: "Present",
                  actual: anatomy.secureTimestamp == nil ? "Missing" : "Present",
                  passed: anatomy.secureTimestamp != nil)
        }
        if requiresValidNestedCode {
            // Nothing checked is not the same as everything passing, and this is the one place
            // where saying so matters most: a pipeline would otherwise ship on an empty list.
            let checked = !anatomy.nestedCode.isEmpty
            check("Nested code verifies", expected: "All components verify",
                  actual: checked ? "\(anatomy.validNestedCount) of \(anatomy.nestedCode.count) verify"
                                  : "Nested code was not checked",
                  passed: checked && anatomy.invalidNestedCount == 0
                      && anatomy.nestedCode.allSatisfy { $0.status?.verified == true })
        }
        if requiresSameTeamNestedCode {
            let strangers = anatomy.nestedCode.filter { $0.relationship == .differentTeam }
            check("Nested code signed by the same team", expected: "No third-party signed components",
                  actual: strangers.isEmpty ? "None"
                        : strangers.map { "\($0.path) (\($0.teamIdentifier ?? "no team"))" }.joined(separator: ", "),
                  passed: strangers.isEmpty)
        }
        let present = Set(anatomy.entitlements.map(\.key))
        for key in requiredEntitlements {
            check("Entitlement present: \(key)", expected: "present",
                  actual: present.contains(key) ? "present" : "absent", passed: present.contains(key))
        }
        for key in forbiddenEntitlements {
            check("Entitlement absent: \(key)", expected: "absent",
                  actual: present.contains(key) ? "present" : "absent", passed: !present.contains(key))
        }
        return Result(subject: anatomy.name, checks: checks, evaluatedAt: now)
    }
}
