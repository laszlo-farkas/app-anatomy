import Foundation

extension PrivacyCategory {
    /// The name a script types. Lower case and hyphenated, so `--forbid-privacy-declaration
    /// local-network` reads the way a person would write it.
    var commandLineName: String {
        rawValue.lowercased().replacingOccurrences(of: " ", with: "-")
    }

    init?(commandLineName: String) {
        let wanted = commandLineName.lowercased()
        guard let match = PrivacyCategory.allCases.first(where: { $0.commandLineName == wanted }) else {
            return nil
        }
        self = match
    }
}

/// The privacy expectations a build pipeline wants to state, written down once.
///
/// The same bargain as the signature policy. An inspector reports and lets a person judge; a
/// pipeline needs a yes or a no because it is about to ship or stop. So a policy states its
/// expectations up front and the result says which were met.
///
/// And the same two rules keep it honest. A check nobody set is absent from the result rather
/// than passing. And a check can only be written against something this inspector can actually
/// establish — declarations and manifests — never against permissions or runtime behaviour,
/// which no amount of static reading can answer. A `--require-permission-granted` flag would be
/// easy to add, easy to sell, and would fail every build for a reason that is not true.
struct PrivacyPolicy: Sendable, Equatable, Codable {
    /// Areas the application must declare.
    var requiredCategories: [PrivacyCategory] = []
    /// Areas the application must not declare.
    var forbiddenCategories: [PrivacyCategory] = []
    /// The main application must ship a PrivacyInfo.xcprivacy.
    var requiresPrivacyManifest = false
    /// No manifest anywhere in the bundle may declare tracking.
    var forbidsDeclaredTracking = false

    var isEmpty: Bool { self == PrivacyPolicy() }

    func evaluate(_ inspection: PrivacyInspection, now: Date = Date()) -> SignaturePolicy.Result {
        var checks: [SignaturePolicy.Check] = []

        func check(_ name: String, expected: String, actual: String, passed: Bool) {
            checks.append(SignaturePolicy.Check(name: name, passed: passed, expected: expected, actual: actual))
        }

        for category in requiredCategories {
            let summary = inspection.category(category)
            let declarations = summary?.declarations ?? []
            check("Privacy declaration present: \(category.rawValue)",
                  expected: "declared",
                  actual: declarations.isEmpty ? "not declared" : declarations.map(\.key).joined(separator: ", "),
                  passed: !declarations.isEmpty)
        }
        for category in forbiddenCategories {
            let declarations = inspection.category(category)?.declarations ?? []
            // Naming the component matters here: a pipeline that fails on a camera declaration
            // needs to know whether it came from the app or from an SDK somebody added.
            let found = declarations.map {
                $0.component == "." ? $0.key : "\($0.key) in \($0.component)"
            }
            check("Privacy declaration absent: \(category.rawValue)",
                  expected: "not declared",
                  actual: found.isEmpty ? "not declared" : found.joined(separator: ", "),
                  passed: found.isEmpty)
        }
        if requiresPrivacyManifest {
            let main = inspection.manifests.first(where: \.isMainApplication)
            check("Privacy manifest present", expected: "PrivacyInfo.xcprivacy in the application",
                  actual: main.map(\.path) ?? "not found", passed: main != nil)
        }
        if forbidsDeclaredTracking {
            let declaredBy = inspection.aggregate.trackingDeclaredBy
            check("Tracking not declared", expected: "no component declares tracking",
                  actual: declaredBy.isEmpty ? "no component declares tracking"
                                             : "declared by \(declaredBy.joined(separator: ", "))",
                  passed: declaredBy.isEmpty)
        }
        return SignaturePolicy.Result(subject: inspection.name, checks: checks, evaluatedAt: now)
    }
}
