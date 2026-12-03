import Foundation
import CoreFoundation

/// A declaration in a signature is distinct from proof of validity or effective access.
enum EvidenceState: String, Sendable, Codable { case yes = "Yes", no = "No", unknown = "Unknown" }

indirect enum PlistValue: Sendable, Equatable, Codable {
    case string(String), boolean(Bool), number(String), data(Data), date(Date)
    case array([PlistValue]), dictionary([String: PlistValue])
    /// A value of a type this build does not model, kept with the name of the type it was.
    ///
    /// Dropping it would be worse. An entitlement whose value arrives as something unexpected
    /// is still an entitlement the code carries, and a reader who is told "unknown value, was a
    /// CFURL" knows more than one who is told nothing because the key silently vanished.
    case unknown(String)

    init?(_ value: Any) {
        switch value {
        case let number as NSNumber:
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .boolean(number.boolValue) : .number(number.stringValue)
        case let string as String: self = .string(string)
        case let data as Data: self = .data(data)
        case let date as Date: self = .date(date)
        case let array as [Any]: self = .array(array.map(PlistValue.parse))
        case let dictionary as [String: Any]: self = .dictionary(dictionary.mapValues(PlistValue.parse))
        default: return nil
        }
    }

    /// The same read, without the option of failing.
    ///
    /// Used where losing the key would be a lie about what is there: the value becomes
    /// `.unknown` with the type that arrived, and the caller reports it as unreadable rather
    /// than as absent.
    static func parse(_ value: Any) -> PlistValue {
        PlistValue(value) ?? .unknown(String(describing: type(of: value)))
    }

    /// What kind of value this is, in the vocabulary a property list uses.
    var typeName: String {
        switch self {
        case .string: "String"
        case .boolean: "Boolean"
        case .number: "Number"
        case .data: "Data"
        case .date: "Date"
        case .array: "Array"
        case .dictionary: "Dictionary"
        case .unknown(let type): "Unknown (\(type))"
        }
    }

    // MARK: Coding

    /// Encoded as a type and a value rather than as a bare literal.
    ///
    /// A property list value is a sum type and JSON is not, so `true`, `"true"` and an array of
    /// one string would all arrive looking alike. Something in a pipeline reads these keys, and
    /// an entitlement whose type changed between two builds is exactly the kind of difference a
    /// pipeline exists to catch.
    private enum CodingKeys: String, CodingKey { case type, value }

    private enum Kind: String, Codable {
        case string, boolean, number, data, date, array, dictionary, unknown
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .string: self = .string(try container.decode(String.self, forKey: .value))
        case .boolean: self = .boolean(try container.decode(Bool.self, forKey: .value))
        case .number: self = .number(try container.decode(String.self, forKey: .value))
        case .data: self = .data(try container.decode(Data.self, forKey: .value))
        case .date: self = .date(try container.decode(Date.self, forKey: .value))
        case .array: self = .array(try container.decode([PlistValue].self, forKey: .value))
        case .dictionary: self = .dictionary(try container.decode([String: PlistValue].self, forKey: .value))
        case .unknown: self = .unknown(try container.decode(String.self, forKey: .value))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .string(let value):
            try container.encode(Kind.string, forKey: .type); try container.encode(value, forKey: .value)
        case .boolean(let value):
            try container.encode(Kind.boolean, forKey: .type); try container.encode(value, forKey: .value)
        case .number(let value):
            try container.encode(Kind.number, forKey: .type); try container.encode(value, forKey: .value)
        case .data(let value):
            try container.encode(Kind.data, forKey: .type); try container.encode(value, forKey: .value)
        case .date(let value):
            try container.encode(Kind.date, forKey: .type); try container.encode(value, forKey: .value)
        case .array(let values):
            try container.encode(Kind.array, forKey: .type); try container.encode(values, forKey: .value)
        case .dictionary(let values):
            try container.encode(Kind.dictionary, forKey: .type); try container.encode(values, forKey: .value)
        case .unknown(let type):
            try container.encode(Kind.unknown, forKey: .type); try container.encode(type, forKey: .value)
        }
    }

    var display: String {
        switch self {
        case .string(let value), .number(let value): value
        case .boolean(let value): value ? "Yes" : "No"
        case .data(let value): value.base64EncodedString()
        case .date(let value): value.formatted()
        case .array(let values): values.map(\.display).joined(separator: ", ")
        case .dictionary(let values): values.keys.sorted().map { "\($0): \(values[$0]!.display)" }.joined(separator: "\n")
        case .unknown(let type): "Unknown value (\(type))"
        }
    }
}

struct Entitlement: Identifiable, Sendable, Equatable {
    let key: String
    let value: PlistValue
    var id: String { key }
    var category: String {
        if key.contains("network") { return "Network" }
        if key.contains("files.") { return "Files" }
        if key.contains("device.") { return "Hardware" }
        if key.contains("automation") || key.contains("apple-events") { return "Automation" }
        if key.contains("application-groups") || key.contains("keychain") { return "Shared Data" }
        return "Application"
    }
    var title: String {
        switch key {
        case "com.apple.security.app-sandbox": "App Sandbox"
        case "com.apple.security.network.client": "Outgoing Connections"
        case "com.apple.security.network.server": "Incoming Connections"
        case "com.apple.security.device.camera": "Camera"
        case "com.apple.security.device.audio-input": "Microphone"
        case "com.apple.security.files.user-selected.read-only": "User-selected Files · Read Only"
        case "com.apple.security.files.user-selected.read-write": "User-selected Files · Read / Write"
        case "com.apple.security.files.downloads.read-write": "Downloads · Read / Write"
        case "com.apple.security.automation.apple-events": "Apple Events"
        case "com.apple.security.get-task-allow": "Debugger Attachment"
        default: key
        }
    }
}

struct CodeSignature: Sendable {
    enum Presence: String, Sendable { case signed = "Signed", adHoc = "Ad Hoc", unsigned = "Unsigned", unknown = "Unknown" }

    /// How the code was distributed, as far as the signature itself can show.
    ///
    /// This is evaluated with the system's own requirement language rather than inferred
    /// from certificate names. Apple's own operating-system code is not notarized and is
    /// reported as such instead of as a failure, and App Store code is reviewed rather
    /// than notarized. `unknown` means the question could not be answered, never "no".
    enum Distribution: String, Sendable {
        case notarized = "Notarized"
        case appStore = "Mac App Store"
        case appleSystem = "Apple System Software"
        case notNotarized = "Not Notarized"
        case unknown = "Unknown"

        /// Whether a notarization ticket was actually found. Apple system and App Store
        /// code legitimately has none, so those are not a plain "No".
        var evidence: EvidenceState {
            switch self {
            case .notarized: .yes
            case .notNotarized: .no
            case .appStore, .appleSystem, .unknown: .unknown
            }
        }

        var explanation: String {
            switch self {
            case .notarized: "A notarization ticket was accepted for this code."
            case .appStore: "Distributed through the Mac App Store, which reviews rather than notarizes."
            case .appleSystem: "Apple operating-system code, signed by Apple and not notarized."
            case .notNotarized: "No notarization ticket was accepted for this code."
            case .unknown: "Notarization could not be determined."
            }
        }
    }
    enum Validation: String, Sendable { case passed = "Passed", failed = "Check Failed", notChecked = "Not Checked" }
    let presence: Presence
    let validation: Validation
    let identifier: String?
    let teamID: String?
    let certificates: [String]
    let hardenedRuntime: EvidenceState
    let sandbox: EvidenceState
    let entitlements: [Entitlement]
    let rawEntitlements: String?
    let distribution: Distribution
    let issue: String?
    let inspectedAt: Date
    var notarization: EvidenceState { distribution.evidence }

    static func booleanEvidence(_ value: PlistValue?) -> EvidenceState {
        guard case .boolean(let enabled) = value else { return .unknown }
        return enabled ? .yes : .no
    }
}
