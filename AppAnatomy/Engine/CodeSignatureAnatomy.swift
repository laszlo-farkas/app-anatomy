import Foundation

/// One signature taken apart: who signed it, with what, under which requirements, and whether
/// any of it still verifies.
///
/// The order of the model is the order of the argument — signature data, identity, trust,
/// requirements, entitlements, verification — because every claim further down rests on
/// something further up, and a reader who disagrees with a conclusion should be able to walk
/// back to the byte or the certificate field it came from. Nothing here is a verdict about the
/// program: a signature proves who sealed the code and that the seal is intact, and proves
/// nothing at all about what the code does.

// MARK: - Evidence

/// The fact behind one statement, and where it was read.
///
/// Deliberately not free text. Every security claim this feature makes is paired with one of
/// these, so "Hardened Runtime: Enabled" is never on screen without "CS_RUNTIME is set in the
/// code directory" beside it.
struct SignatureEvidence: Sendable, Equatable, Identifiable, Codable {
    enum Source: String, Sendable, Codable {
        case codeDirectory = "Code Directory"
        case certificate = "Signing Certificate"
        case entitlements = "Entitlements"
        case requirement = "Requirement Language"
        case verification = "Verification"
        case bundle = "Bundle"
        case signature = "Signature"
    }

    let source: Source
    let subject: String
    let detail: String
    var id: String { "\(source.rawValue)\u{1}\(subject)\u{1}\(detail)" }
}

/// A statement about a signature with the reason attached, and without alarm.
///
/// Library validation being off, a framework signed by somebody else, a missing stapled ticket:
/// all worth pointing out, none of them a finding against the application. An observation is
/// not a vulnerability, and the wording here has to keep being able to say so.
struct SignatureObservation: Sendable, Equatable, Identifiable, Codable {
    enum Tone: String, Sendable, Codable {
        /// A property worth confirming out loud.
        case confirmed = "Confirmed"
        /// A fact with no judgement attached.
        case information = "Information"
        /// Worth a reader's attention. Never a verdict.
        case notable = "Worth knowing"
    }

    let tone: Tone
    let title: String
    let evidence: String
    var id: String { "\(tone.rawValue)\u{1}\(title)\u{1}\(evidence)" }

    var symbol: String {
        switch tone {
        case .confirmed: "checkmark.circle"
        case .information: "info.circle"
        case .notable: "eye.circle"
        }
    }
}

// MARK: - Status

/// What could be established about the signature, kept apart from what could not.
///
/// `unknown` and `unableToVerify` are not `invalid`. An unreadable file, a format the system
/// declines to check and a signature that fails cryptographic verification are three different
/// answers, and collapsing them into one would make the honest cases read like findings.
/// What the code-signing state of a component was determined to be.
///
/// Four words, and every one of them is a result: the signature was examined and this is what it
/// turned out to be. What used to sit here as well — *unable to verify*, *access restricted*,
/// *unsupported*, *unknown* — are not signature states at all. They say the question could not be
/// answered, which is `Absence`'s job, and mixing them in made a failed verification and a failed
/// *attempt* at verification the same shape of thing.
///
///     INVALID != UNABLE TO VERIFY
///     UNSIGNED != UNKNOWN
enum SignatureStatus: String, Sendable, Codable, CaseIterable {
    case valid = "Valid"
    case invalid = "Invalid"
    case unsigned = "Unsigned"
    case adHoc = "Ad Hoc"

    var explanation: String {
        switch self {
        case .valid: "The signature verifies and the sealed contents match it."
        case .invalid: "Verification ran and did not pass."
        case .unsigned: "No signature is present. That is not the same as a broken one."
        case .adHoc: "Sealed without a signing identity: the contents are protected, but no developer is named."
        }
    }

    var symbol: String {
        switch self {
        case .valid: "checkmark.seal"
        case .invalid: "xmark.seal"
        case .unsigned: "seal.slash"
        case .adHoc: "seal"
        }
    }

    /// Whether the signature was actually checked and passed. Used for counting, never for a
    /// pass/fail badge on its own.
    var verified: Bool { self == .valid || self == .adHoc }
}

/// What kind of signature this is, decided by the requirement language rather than by reading
/// a certificate's common name.
///
/// A common name is a string a certificate carries; a leaf marker is what the system itself
/// tests when it decides how code was distributed. Two apps can print the same name and be
/// signed for entirely different channels.
enum SignatureType: String, Sendable, Codable {
    case appleSystem = "Apple System Signature"
    case developerID = "Developer ID Application"
    case developerIDInstaller = "Developer ID Installer"
    case macAppStore = "Mac App Store"
    case macAppDistribution = "Mac App Distribution"
    case macInstallerDistribution = "Mac Installer Distribution"
    case appleDevelopment = "Apple Development"
    case appleDistribution = "Apple Distribution"
    case adHoc = "Ad Hoc"
    case unknownCertificate = "Unknown Certificate"
    case unsigned = "Unsigned"
    case unknown = "Unknown"

    var meaning: String {
        switch self {
        case .appleSystem: "Signed by Apple as part of the operating system."
        case .developerID: "Signed for distribution outside the Mac App Store."
        case .developerIDInstaller: "An installer package signed for distribution outside the Mac App Store."
        case .macAppStore: "Signed by the Mac App Store for delivery to this Mac."
        case .macAppDistribution: "Signed for submission to the Mac App Store."
        case .macInstallerDistribution: "An installer signed for submission to the Mac App Store."
        case .appleDevelopment: "Signed with a development identity, for use during development."
        case .appleDistribution: "Signed with a distribution identity."
        case .adHoc: "Sealed without a certificate, so no developer identity is attached."
        case .unknownCertificate: "Signed with a certificate that matches none of the known Apple distribution markers."
        case .unsigned: "No signature is present."
        case .unknown: "The kind of signature could not be established."
        }
    }
}

// MARK: - Identity

/// Who the signature names.
struct SignerIdentity: Sendable, Equatable, Codable {
    enum Classification: String, Sendable, Codable {
        case apple = "Apple"
        case identifiedDeveloper = "Identified Developer"
        case adHoc = "Ad Hoc"
        case none = "None"
        case unknown = "Unknown"
    }

    let commonName: String?
    let organization: String?
    let organizationalUnit: String?
    let teamIdentifier: String?
    let classification: Classification

    var displayName: String { commonName ?? organization ?? "No signing identity" }
}

/// One certificate in the chain, with the fields a person would check by hand.
struct SigningCertificate: Sendable, Equatable, Identifiable, Codable {
    /// A certificate that has run out is not, on its own, a broken signature: a secure
    /// timestamp records that signing happened while it was still valid.
    enum State: String, Sendable, Codable {
        case valid = "Valid"
        case expired = "Expired"
        case notYetValid = "Not Yet Valid"
        case unknown = "Unknown"
    }

    let commonName: String
    let subject: String?
    let issuer: String?
    let organization: String?
    let organizationalUnit: String?
    let serialNumber: String?
    let fingerprintSHA256: String
    let validFrom: Date?
    let validUntil: Date?
    let publicKeyAlgorithm: String?
    let keySizeBits: Int?
    let signatureAlgorithm: String?
    let state: State

    var id: String { fingerprintSHA256 }

    static func state(from: Date?, until: Date?, now: Date) -> State {
        guard let from, let until else { return .unknown }
        if now < from { return .notYetValid }
        return now > until ? .expired : .valid
    }
}

/// What the CMS envelope around the signature carries, without an ASN.1 dump.
struct CMSSummary: Sendable, Equatable, Codable {
    let byteCount: Int
    let certificateCount: Int
    let digestAlgorithms: [String]
    let signingTime: Date?
    let secureTimestamp: Date?
}

// MARK: - Code directory

/// The sealed description of the code itself: what was hashed, in what size pieces, and how
/// many of them.
///
/// A binary may carry more than one, differing only in hash algorithm, so that older systems
/// can read a signature newer ones prefer to read another way. The primary one is the hash the
/// system chose for this Mac.
struct SignatureCodeDirectory: Sendable, Equatable, Identifiable, Codable {
    let version: UInt32
    let rawFlags: UInt32
    let hashType: String
    let pageSize: Int
    let codeSlots: Int
    let specialSlots: Int
    let cdHash: String
    let identifier: String?
    let teamIdentifier: String?
    let isPrimary: Bool

    var id: String { cdHash }
    var versionText: String { String(format: "0x%x", version) }
    /// The page size is stored as a power of two; zero means the whole file is one page.
    var pageSizeText: String { pageSize == 0 ? "Whole file" : "\(pageSize) bytes" }
}

/// One bit of the signing flags word, with the name a developer would search for.
struct SigningFlag: Sendable, Equatable, Identifiable, Codable {
    let constant: String
    let title: String
    let meaning: String
    var id: String { constant }

    /// The flags the code directory carries, in the order they appear in the word.
    ///
    /// Only bits the system defines are named. An unrecognised bit is reported as itself
    /// rather than guessed at, because a flag invented after this was written is a fact about
    /// the file and not an error in it.
    static func decode(_ raw: UInt32) -> [SigningFlag] {
        let known: [(UInt32, String, String, String)] = [
            (0x0001, "CS_HOST", "Host", "May host other code as a guest."),
            (0x0002, "CS_ADHOC", "Ad Hoc", "Sealed without a signing identity."),
            (0x0004, "CS_FORCED_LV", "Forced Library Validation", "Library validation is applied whatever the entitlements say."),
            (0x0008, "CS_INSTALLER_POLICY", "Installer Policy", "Signed under the installer policy."),
            (0x0100, "CS_HARD", "Hard", "Prefers to be denied a resource rather than be invalidated by it."),
            (0x0200, "CS_KILL", "Kill", "Asks to be terminated if it is ever invalidated while running."),
            (0x0400, "CS_CHECK_EXPIRATION", "Check Expiration", "Certificate expiry is enforced at launch."),
            (0x0800, "CS_RESTRICT", "Restrict", "Restricts what dyld may load into the process."),
            (0x1000, "CS_ENFORCEMENT", "Enforcement", "Code signing is enforced for this code."),
            (0x2000, "CS_REQUIRE_LV", "Library Validation", "Only libraries from the same team, or from Apple, may be loaded."),
            (0x10000, "CS_RUNTIME", "Runtime", "The hardened runtime policies are applied to the process."),
            (0x20000, "CS_LINKER_SIGNED", "Linker Signed", "The signature was generated by the linker rather than by a developer.")
        ]
        var result = known.filter { raw & $0.0 != 0 }
            .map { SigningFlag(constant: $0.1, title: $0.2, meaning: $0.3) }
        let named = known.reduce(UInt32(0)) { $0 | $1.0 }
        let rest = raw & ~named
        if rest != 0 {
            result.append(SigningFlag(constant: String(format: "0x%x", rest), title: "Unnamed flags",
                                      meaning: "Bits this inspector has no name for. Reported as read."))
        }
        return result
    }
}

// MARK: - Requirements

/// A requirement the code either states about itself or is measured against.
struct CodeRequirement: Sendable, Equatable, Identifiable, Codable {
    enum Kind: String, Sendable, Codable {
        case designated = "Designated Requirement"
        case implicitDesignated = "Implicit Designated Requirement"
        case library = "Library Requirement"
        case host = "Host Requirement"
        case guest = "Guest Requirement"
        case client = "Client Requirement"
    }

    /// One readable line of what the requirement demands, next to the text it came from.
    struct Clause: Sendable, Equatable, Identifiable, Codable {
        let title: String
        let detail: String
        var id: String { "\(title)\u{1}\(detail)" }
    }

    let kind: Kind
    let rawValue: String
    let clauses: [Clause]
    var id: String { kind.rawValue }

    /// Turns requirement source into sentences, without pretending to be a full parser.
    ///
    /// The requirement language is a real expression grammar. This reads the shape code signing
    /// actually produces — a conjunction, sometimes with one parenthesised choice of certificate
    /// chains in it — and phrases that. A term it has no sentence for is kept verbatim rather
    /// than dropped, so the readable view is never quietly less true than the raw one, and a
    /// choice is reported as a choice rather than flattened into a list of demands the code does
    /// not all have to meet.
    static func explain(_ source: String) -> [Clause] {
        let text = stripped(withoutComments(source))
        guard !text.isEmpty else { return [] }
        let alternatives = split(text, on: "or")
        if alternatives.count > 1 {
            return [Clause(title: "Any one of", detail: alternatives.map(describe).joined(separator: "  —or—  "))]
        }
        return split(text, on: "and").compactMap(clause)
    }

    /// One alternative of a choice, as a single sentence.
    private static func describe(_ expression: String) -> String {
        let parts = split(stripped(expression), on: "and").compactMap(clause)
        return parts.map(\.detail).joined(separator: ", and ")
    }

    /// One term of a conjunction. A parenthesised term is a choice and is said to be one.
    private static func clause(_ term: String) -> Clause? {
        let clause = term.trimmingCharacters(in: .whitespaces)
        guard !clause.isEmpty else { return nil }
        if clause.hasPrefix("(") {
            let alternatives = split(stripped(clause), on: "or")
            guard alternatives.count > 1 else { return explain(stripped(clause)).first }
            return Clause(title: "Any one of", detail: alternatives.map(describe).joined(separator: "  —or—  "))
        }
        if clause.hasPrefix("identifier ") {
            return Clause(title: "Identifier", detail: "Must be signed as \(unquoted(clause.dropFirst("identifier ".count)))")
        }
        if clause == "anchor apple" {
            return Clause(title: "Anchor", detail: "Must chain to Apple's own root, which only Apple's own code does")
        }
        if clause == "anchor apple generic" {
            return Clause(title: "Anchor", detail: "Must chain to an Apple-issued certificate")
        }
        if clause.hasPrefix("anchor ") {
            return Clause(title: "Anchor", detail: clause)
        }
        if clause.contains("subject.OU"), let value = quotedValue(clause) {
            return Clause(title: "Team", detail: "Must belong to team \(value)")
        }
        if clause.contains("subject.CN"), let value = quotedValue(clause) {
            return Clause(title: "Signer", detail: "Must be signed by \(value)")
        }
        if clause.contains("subject.O"), let value = quotedValue(clause) {
            return Clause(title: "Organization", detail: "Must be signed by \(value)")
        }
        if let range = clause.range(of: "field."), clause.contains("certificate") {
            let oid = clause[range.upperBound...].prefix { $0 != "]" }
            let position = clause.contains("leaf[") ? "signing certificate" : "certificate chain"
            return Clause(title: "Certificate Marker", detail: "The \(position) must carry \(marker(String(oid)))")
        }
        if clause.hasPrefix("cdhash ") {
            return Clause(title: "Code Directory Hash", detail: "Must hash to \(clause.dropFirst("cdhash ".count))")
        }
        if clause.hasPrefix("!") {
            return Clause(title: "Must Not", detail: String(clause.dropFirst()))
        }
        return Clause(title: "Also", detail: clause)
    }

    /// Requirement source round-tripped by the system carries `/* exists */` annotations, which
    /// are comments about the expression rather than part of it.
    private static func withoutComments(_ text: String) -> String {
        var result = ""
        var rest = Substring(text)
        while let start = rest.range(of: "/*") {
            result += rest[..<start.lowerBound]
            guard let end = rest.range(of: "*/", range: start.upperBound..<rest.endIndex) else { return result }
            rest = rest[end.upperBound...]
        }
        return result + rest
    }

    /// Splits on a keyword only where it is a whole word outside quotes, brackets and parentheses.
    private static func split(_ text: String, on keyword: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quoted = false
        var depth = 0
        for word in text.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            if word == keyword, !quoted, depth == 0, !current.isEmpty {
                parts.append(current)
                current = ""
                continue
            }
            current += current.isEmpty ? word : " " + word
            for character in word {
                if character == "\"" { quoted.toggle(); continue }
                guard !quoted else { continue }
                if character == "[" || character == "(" { depth += 1 }
                if character == "]" || character == ")" { depth -= 1 }
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    /// Removes one matched pair of enclosing parentheses, and only a matched pair.
    private static func stripped(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasPrefix("("), result.hasSuffix(")") {
            var depth = 0
            var encloses = true
            for (offset, character) in result.enumerated() {
                if character == "(" { depth += 1 }
                if character == ")" {
                    depth -= 1
                    if depth == 0, offset < result.count - 1 { encloses = false; break }
                }
            }
            guard encloses else { break }
            result = String(result.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return result
    }

    /// The Apple certificate markers a reader is likely to meet, named rather than left as digits.
    static func marker(_ oid: String) -> String {
        switch oid {
        case "1.2.840.113635.100.6.1.13": "the Developer ID Application marker (\(oid))"
        case "1.2.840.113635.100.6.1.14": "the Developer ID Installer marker (\(oid))"
        case "1.2.840.113635.100.6.1.9": "the Mac App Store marker (\(oid))"
        case "1.2.840.113635.100.6.1.7": "the Mac App Distribution marker (\(oid))"
        case "1.2.840.113635.100.6.1.8": "the Mac Installer Distribution marker (\(oid))"
        case "1.2.840.113635.100.6.1.12": "the Apple Development marker (\(oid))"
        case "1.2.840.113635.100.6.1.2": "the Apple Development marker (\(oid))"
        case "1.2.840.113635.100.6.1.4": "the Apple Distribution marker (\(oid))"
        case "1.2.840.113635.100.6.2.6": "the Developer ID intermediate marker (\(oid))"
        default: "the marker \(oid)"
        }
    }

    private static func unquoted(_ text: some StringProtocol) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
    }

    /// The value a comparison tests against, whether or not the source quoted it.
    private static func quotedValue(_ clause: String) -> String? {
        if let start = clause.firstIndex(of: "\""), let end = clause.lastIndex(of: "\""), start < end {
            return String(clause[clause.index(after: start)..<end])
        }
        guard let equals = clause.firstIndex(of: "=") else { return nil }
        let value = clause[clause.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }
}

// MARK: - Sealed resources

/// Whether the files around the executable still match what was signed.
///
/// A bundle's signature covers its resources through a sealed manifest. When that fails the
/// system names the files it disagrees about, and those names are the most useful thing this
/// whole feature can hand a developer.
struct ResourceSeal: Sendable, Equatable, Codable {
    enum State: String, Sendable, Codable {
        case valid = "Valid"
        case invalid = "Invalid"
        case notSealed = "Not Sealed"
        case notApplicable = "Not Applicable"
        case unknown = "Unknown"
    }

    let state: State
    let modified: [String]
    let added: [String]
    let missing: [String]
    let detail: String?

    var changedPaths: [String] { modified + added + missing }
    static let unchecked = ResourceSeal(state: .unknown, modified: [], added: [], missing: [], detail: nil)
}

// MARK: - Nested code

/// How an embedded component's signature relates to the application that ships it.
///
/// A different team is not a fault. Sparkle, Electron and every vendored framework signed by
/// its own author land here, and calling that suspicious would make the label useless for the
/// case where it matters.
enum SignatureRelationship: String, Sendable, Codable {
    case sameTeam = "Same Team"
    case appleSigned = "Signed by Apple"
    case differentTeam = "Third Party"
    case adHoc = "Ad Hoc"
    case unsigned = "Unsigned"
    case unknown = "Unknown"

    var explanation: String {
        switch self {
        case .sameTeam: "Signed by the same team as the application."
        case .appleSigned: "Signed by Apple."
        case .differentTeam: "Signed by a different team. Third-party components are ordinarily signed by their own author."
        case .adHoc: "Sealed without an identity, so no team can be compared."
        case .unsigned: "Carries no signature, so there is nothing to compare."
        case .unknown: "The relationship could not be established."
        }
    }
}

/// One signed thing inside the bundle, and what became of checking it.
struct NestedCodeSignature: Sendable, Equatable, Identifiable, Codable {
    enum ComponentType: String, Sendable, Codable {
        case mainExecutable = "Main Executable"
        case framework = "Framework"
        case helperApplication = "Helper App"
        case xpcService = "XPC Service"
        case appExtension = "App Extension"
        case plugin = "Plug-in"
        case loginItem = "Login Item"
        case library = "Library"
        case tool = "Command Line Tool"
        case other = "Nested Code"

        var symbol: String {
            switch self {
            case .mainExecutable: "terminal"
            case .framework: "shippingbox"
            case .helperApplication, .loginItem: "app.badge"
            case .xpcService: "arrow.left.arrow.right.square"
            case .appExtension, .plugin: "puzzlepiece.extension"
            case .library: "books.vertical"
            case .tool: "wrench.and.screwdriver"
            case .other: "doc"
            }
        }
    }

    let path: String
    let url: URL
    let componentType: ComponentType
    /// What could be determined about this component's code-signing state.
    let signature: Determination<SignatureStatus>
    let signatureType: SignatureType
    let teamIdentifier: String?
    let signerName: String?
    let identifier: String?
    let relationship: SignatureRelationship
    let issue: String?

    var id: String { path }

    var status: SignatureStatus? { signature.value }
    var statusLabel: String { signature.value?.rawValue ?? signature.absence?.label ?? "Unknown" }
    var statusSymbol: String {
        signature.value?.symbol ?? signature.absence?.reason.symbol ?? "questionmark.circle"
    }
}

// MARK: - Verification

/// The separate checks that were run, kept separate.
///
/// One overall word hides which part failed, and which part was never asked. A signature can
/// verify cryptographically while a resource has been edited; the reverse cannot happen; and
/// online trust is a different question from either.
struct SignatureVerification: Sendable, Equatable, Codable {
    enum Outcome: String, Sendable, Codable {
        case passed = "Passed"
        case failed = "Failed"
        case notChecked = "Not Checked"
        case unavailable = "Unavailable"

        var symbol: String {
            switch self {
            case .passed: "checkmark.circle"
            case .failed: "xmark.circle"
            case .notChecked, .unavailable: "minus.circle"
            }
        }
    }

    let cryptographicIntegrity: Outcome
    let resourceIntegrity: Outcome
    let nestedCode: Outcome
    let designatedRequirement: Outcome
    let certificateChain: Outcome
    let onlineTrust: Outcome
    /// The state the whole signature was determined to be in, or `nil` where none was.
    let overall: SignatureStatus?

    /// Named checks in the order they are argued, for a view that should not know their order.
    var checks: [(name: String, outcome: Outcome, explanation: String)] {
        [("Cryptographic signature", cryptographicIntegrity, "The sealed code matches the signature over it."),
         ("Sealed resources", resourceIntegrity, "The files the manifest covers match what was signed."),
         ("Nested code", nestedCode, "Frameworks, helpers and services inside the bundle verify too."),
         ("Designated requirement", designatedRequirement, "The code satisfies the requirement it names for itself."),
         ("Certificate chain", certificateChain, "The chain was accepted locally, offline."),
         ("Online trust", onlineTrust, "Revocation and Apple's own trust services were not consulted.")]
    }
}

/// One line of the trust summary. Affirmative, absent or unknown — never a score.
struct TrustStatement: Sendable, Equatable, Identifiable, Codable {
    let state: EvidenceState
    let text: String
    var id: String { text }

    var symbol: String {
        switch state {
        case .yes: "checkmark"
        case .no: "minus"
        case .unknown: "questionmark"
        }
    }
}

// MARK: - The whole thing

/// Everything one signature could be made to say, with the evidence for each part.
struct CodeSignatureAnatomy: Sendable, Equatable {
    let url: URL
    let name: String
    /// What could be determined about this application's code-signing state.
    ///
    /// A determination, because "the signature is invalid" and "the signature could not be
    /// examined" are different answers, and one of them is not an answer at all. The security
    /// pane acts on the first, and must never be shown it for the second.
    let signature: Determination<SignatureStatus>
    let signatureType: SignatureType
    let signingIdentifier: String?
    let bundleIdentifier: String?
    /// The version the sealed Info.plist declares, which is what makes two reports comparable.
    let bundleVersion: String?
    let teamIdentifier: String?
    let signer: SignerIdentity?
    let certificates: [SigningCertificate]
    let secureTimestamp: Date?
    let signingTime: Date?
    let cms: CMSSummary?
    let codeDirectories: [SignatureCodeDirectory]
    /// Which slice the code directories above describe, where the file holds more than one.
    let codeDirectoryArchitecture: String?
    let cdHash: String?
    let rawFlags: UInt32?
    let flags: [SigningFlag]
    let hardenedRuntime: EvidenceState
    let libraryValidation: LibraryValidation
    let sandbox: EvidenceState
    let runtimeExceptions: [RuntimeException]
    let entitlements: [Entitlement]
    let rawEntitlements: String?
    let designatedRequirement: CodeRequirement?
    let requirements: [CodeRequirement]
    let resourceSeal: ResourceSeal
    let nestedCode: [NestedCodeSignature]
    let nestedCodeIssue: String?
    /// Components that bear no executable, and were therefore never asked whether they are
    /// signed. Named rather than dropped, and never counted as unsigned.
    var nonCodeComponents: [String] = []
    let distribution: CodeSignature.Distribution
    let stapledTicket: EvidenceState
    /// Asked separately and only on request; `notChecked` until somebody asks.
    let gatekeeper: GatekeeperAssessment
    /// The only question that needs the network, and the only one never asked automatically.
    let onlineTrust: OnlineTrustCheck
    let verification: SignatureVerification
    let evidence: [SignatureEvidence]
    let observations: [SignatureObservation]
    let issue: String?
    let inspectedAt: Date

    /// Whether library validation is on, and what turned it off if it is not.
    ///
    /// Two different mechanisms decide this — a signing flag and an entitlement that waives it
    /// — and a reader needs to know which one applied.
    enum LibraryValidation: String, Sendable, Codable {
        case enabled = "Enabled"
        case disabledByEntitlement = "Disabled by entitlement"
        case notEnabled = "Not enabled"
        case unknown = "Unknown"

        var explanation: String {
            switch self {
            case .enabled: "Only libraries signed by the same team, or by Apple, may be loaded."
            case .disabledByEntitlement: "The signature carries the entitlement that waives library validation, so libraries from other signers may be loaded."
            case .notEnabled: "The signature does not require library validation."
            case .unknown: "Library validation could not be established."
            }
        }
    }

    /// A hardened-runtime restriction the signature asks to have relaxed.
    struct RuntimeException: Sendable, Equatable, Identifiable, Codable {
        let title: String
        let key: String
        let state: EvidenceState
        let meaning: String
        var id: String { key }

        /// The exceptions worth naming, whether or not the code asks for them.
        ///
        /// Absent ones are shown too, because "not requested" is an answer a reader came for
        /// and an empty list would read as "not checked".
        static func read(_ entitlements: [String: PlistValue]) -> [RuntimeException] {
            let known: [(String, String, String)] = [
                ("com.apple.security.cs.allow-jit", "Allow JIT",
                 "May map memory that is both writable and executable through the JIT interface."),
                ("com.apple.security.cs.allow-unsigned-executable-memory", "Unsigned Executable Memory",
                 "May create executable memory that no signature covers."),
                ("com.apple.security.cs.disable-library-validation", "Disable Library Validation",
                 "May load libraries signed by other teams."),
                ("com.apple.security.cs.allow-dyld-environment-variables", "Allow dyld Environment Variables",
                 "The loader honours DYLD_* variables in this process."),
                ("com.apple.security.cs.disable-executable-page-protection", "Disable Executable Page Protection",
                 "Executable pages may be written to."),
                ("com.apple.security.cs.debugger", "Debugger",
                 "May attach to and inspect other processes as a debugger."),
                ("com.apple.security.get-task-allow", "Debugger Attachment",
                 "Other processes may attach to this one. Ordinary in development builds.")
            ]
            return known.map { key, title, meaning in
                // A key that is not there was not asked for. That is an answer — "Not
                // requested" — rather than something the inspector failed to find out.
                let state: EvidenceState = entitlements[key] == nil
                    ? .no : CodeSignature.booleanEvidence(entitlements[key])
                return RuntimeException(title: title, key: key, state: state, meaning: meaning)
            }
        }

        var isRequested: Bool { state == .yes }
    }

    // MARK: Derived

    var certificateChain: [SigningCertificate] { certificates }
    var primaryCodeDirectory: SignatureCodeDirectory? {
        codeDirectories.first { $0.isPrimary } ?? codeDirectories.first
    }
    /// The state itself, where one was determined. `nil` means the question has no answer, and
    /// a comparison against it is therefore false — which is what every existing call site that
    /// asks `== .valid` already wanted.
    var status: SignatureStatus? { signature.value }

    /// One phrase for the answer, whichever kind it is.
    var statusLabel: String { signature.value?.rawValue ?? signature.absence?.label ?? "Unknown" }

    var statusSymbol: String {
        signature.value?.symbol ?? signature.absence?.reason.symbol ?? "questionmark.circle"
    }

    var statusExplanation: String {
        signature.value?.explanation ?? signature.absence?.explanation ?? ""
    }

    var validNestedCount: Int { nestedCode.count { $0.status?.verified == true } }

    /// Components whose signature state could not be determined. Counted apart from the valid
    /// and invalid ones, because "could not be examined" belongs in neither.
    var undeterminedNestedCount: Int { nestedCode.count { $0.signature.absence != nil } }
    var invalidNestedCount: Int { nestedCode.count { $0.status == .invalid } }
    /// Whether the signing identifier and the bundle identifier are the same string.
    /// Not a fault when they differ; a fact worth pointing out.
    var identifiersDiffer: Bool {
        guard let signingIdentifier, let bundleIdentifier else { return false }
        return signingIdentifier != bundleIdentifier
    }

    /// The short answer, in the language of §43: statements, never a score.
    var trustSummary: [TrustStatement] {
        var result: [TrustStatement] = []
        switch status {
        case .valid: result.append(.init(state: .yes, text: "Signature verifies"))
        case .adHoc: result.append(.init(state: .unknown, text: "Sealed ad hoc, with no identity to verify"))
        case .invalid: result.append(.init(state: .no, text: "Signature does not verify"))
        case .unsigned: result.append(.init(state: .no, text: "No signature is present"))
        default: result.append(.init(state: .unknown, text: "Signature could not be verified"))
        }
        switch signatureType {
        case .developerID, .developerIDInstaller:
            result.append(.init(state: .yes, text: "Apple-issued Developer ID certificate"))
        case .appleSystem:
            result.append(.init(state: .yes, text: "Signed by Apple"))
        case .macAppStore, .macAppDistribution, .macInstallerDistribution:
            result.append(.init(state: .yes, text: "Signed for the Mac App Store"))
        case .appleDevelopment, .appleDistribution:
            result.append(.init(state: .yes, text: "Signed with an Apple \(signatureType.rawValue) identity"))
        case .adHoc, .unsigned:
            break
        case .unknownCertificate, .unknown:
            result.append(.init(state: .unknown, text: "Certificate matches no known Apple distribution marker"))
        }
        result.append(.init(state: secureTimestamp == nil ? .no : .yes,
                            text: secureTimestamp == nil ? "No secure timestamp" : "Secure timestamp present"))
        if hardenedRuntime != .unknown {
            result.append(.init(state: hardenedRuntime,
                                text: hardenedRuntime == .yes ? "Hardened Runtime enabled" : "Hardened Runtime not enabled"))
        }
        if sandbox != .unknown {
            result.append(.init(state: sandbox, text: sandbox == .yes ? "App Sandbox enabled" : "Not sandboxed"))
        }
        result.append(.init(state: distribution.evidence, text: distribution.rawValue))
        if resourceSeal.state != .notApplicable {
            result.append(.init(state: resourceSeal.state == .valid ? .yes : (resourceSeal.state == .invalid ? .no : .unknown),
                                text: "Sealed resources \(resourceSeal.state.rawValue.lowercased())"))
        }
        if !nestedCode.isEmpty {
            let bad = invalidNestedCount
            result.append(.init(state: bad == 0 ? .yes : .no,
                                text: bad == 0 ? "All \(nestedCode.count) nested components verify"
                                               : "\(bad) of \(nestedCode.count) nested components do not verify"))
        }
        return result
    }
}
