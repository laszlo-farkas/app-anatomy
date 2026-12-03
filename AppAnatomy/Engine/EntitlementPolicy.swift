import Foundation

/// The checks a build pipeline wants to make about what a build is entitled to do.
///
/// The inspector reports and lets a person judge. A pipeline needs a yes or a no, because it is
/// about to either ship the build or stop, and "the helper quietly gained the incoming-connection
/// entitlement in this release" is exactly the sort of thing nobody notices by reading a report.
///
/// What makes these checks worth having is that they cover *every signed component*, not just
/// the application's outer signature. An application can be sandboxed while the XPC service it
/// ships is not; a policy that only looked at the main bundle would pass that build and mean
/// nothing. When a check fails, the result names the component, because "somewhere in this app"
/// is not actionable.
///
/// Two rules keep it honest. A check nobody set is absent from the result rather than counted as
/// passed. And a component whose entitlements could not be read fails a check that required
/// something of it rather than being waved through — "we could not tell" is not "yes" when
/// somebody is about to ship on the strength of it.
struct EntitlementPolicy: Sendable, Equatable, Codable {
    /// Keys every component that carries entitlements must have.
    var requiredEntitlements: [String] = []
    /// Keys no component may carry.
    var forbiddenEntitlements: [String] = []
    /// Every signed component sets the App Sandbox entitlement, or inherits a sandbox.
    var requiresSandboxEverywhere = false
    /// No component listens for incoming connections.
    var forbidsNetworkServer = false
    /// No component waives library validation.
    var forbidsDisabledLibraryValidation = false
    /// No component allows a debugger to attach to it.
    var forbidsDebugEntitlement = false
    /// No component carries a temporary sandbox exception.
    var forbidsTemporaryExceptions = false

    var isEmpty: Bool { self == EntitlementPolicy() }

    func evaluate(_ inspection: EntitlementsInspection, now: Date = Date()) -> SignaturePolicy.Result {
        var checks: [SignaturePolicy.Check] = []

        func check(_ name: String, expected: String, actual: String, passed: Bool) {
            checks.append(SignaturePolicy.Check(name: name, passed: passed, expected: expected, actual: actual))
        }

        /// The components a policy applies to.
        ///
        /// Code that carries no entitlements at all is still checked for a forbidden key — it
        /// trivially passes — but is not required to carry a sandbox it was never given one for:
        /// a shipped `.dylib` has no signature of its own to sandbox. Components whose
        /// entitlements could not be read are kept, and fail anything required of them.
        let components = inspection.components

        for key in requiredEntitlements {
            let missing = components.filter { component in
                component.carriesNoSignature ? false : !component.state(of: key).isRequested
            }
            check("Entitlement present everywhere: \(key)",
                  expected: "present in every signed component",
                  actual: missing.isEmpty ? "present"
                      : "missing from \(missing.map(\.path).joined(separator: ", "))",
                  passed: missing.isEmpty)
        }

        for key in forbiddenEntitlements {
            let carriers = components.filter { $0.state(of: key).isRequested }
            let unreadable = components.filter(\.couldNotBeRead)
            check("Entitlement absent everywhere: \(key)",
                  expected: "absent from every component",
                  actual: carriers.isEmpty
                      ? (unreadable.isEmpty ? "absent"
                         : "absent where readable; \(unreadable.count) component\(unreadable.count == 1 ? "" : "s") could not be read")
                      : "carried by \(carriers.map(\.path).joined(separator: ", "))",
                  passed: carriers.isEmpty && unreadable.isEmpty)
        }

        if requiresSandboxEverywhere {
            // An XPC service that inherits its parent's sandbox is sandboxed. Counting it as a
            // failure would push developers to add an entitlement that would be wrong.
            let unsandboxed = components.filter { component in
                // Only things that run as a process of their own can be sandboxed. A framework,
                // a library or a plug-in runs inside whatever sandbox its host has, and flagging
                // every shipped framework would make this check useless noise. Unsigned code has
                // no entitlements to carry either; whether it should be signed at all is a
                // question for the signature policy.
                guard !component.carriesNoSignature, component.kind.isProcess else { return false }
                return !component.state(of: EntitlementCatalog.sandboxKey).isRequested
                    && !component.state(of: EntitlementCatalog.inheritKey).isRequested
            }
            check("App Sandbox in every component", expected: "sandboxed or inheriting a sandbox",
                  actual: unsandboxed.isEmpty ? "every component is sandboxed"
                      : "not sandboxed: \(unsandboxed.map(\.path).joined(separator: ", "))",
                  passed: unsandboxed.isEmpty)
        }

        if forbidsNetworkServer {
            let carriers = components.filter { $0.state(of: EntitlementCatalog.networkServerKey).isRequested }
            check("No incoming connections", expected: "no component listens for incoming connections",
                  actual: carriers.isEmpty ? "none carry \(EntitlementCatalog.networkServerKey)"
                      : "carried by \(carriers.map(\.path).joined(separator: ", "))",
                  passed: carriers.isEmpty)
        }

        if forbidsDisabledLibraryValidation {
            let carriers = components.filter { $0.state(of: EntitlementCatalog.libraryValidationKey).isRequested }
            check("Library validation not disabled", expected: "no component waives library validation",
                  actual: carriers.isEmpty ? "none carry \(EntitlementCatalog.libraryValidationKey)"
                      : "waived by \(carriers.map(\.path).joined(separator: ", "))",
                  passed: carriers.isEmpty)
        }

        if forbidsDebugEntitlement {
            let carriers = components.filter(\.allowsDebuggerAttachment)
            check("No debug entitlement", expected: "no component allows debugger attachment",
                  actual: carriers.isEmpty ? "none carry get-task-allow"
                      : "carried by \(carriers.map(\.path).joined(separator: ", "))",
                  passed: carriers.isEmpty)
        }

        if forbidsTemporaryExceptions {
            let exceptions = inspection.temporaryExceptions
            check("No temporary sandbox exceptions", expected: "none",
                  actual: exceptions.isEmpty ? "none"
                      : exceptions.map { "\($0.component): \($0.key)" }.joined(separator: ", "),
                  passed: exceptions.isEmpty)
        }

        return SignaturePolicy.Result(subject: inspection.name, checks: checks, evaluatedAt: now)
    }
}
