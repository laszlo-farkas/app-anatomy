import Foundation

/// A statement about a binary, with the fact it rests on attached to it.
///
/// The tone is deliberately flat. This is not a malware scanner and must not read like one:
/// an Intel-only binary, an unusual runtime search path and an executable stack are all worth
/// knowing about, and none of them means anything is wrong. Every observation names the
/// evidence, so a reader can disagree with the conclusion and still have the fact.
struct MachOObservation: Sendable, Equatable, Identifiable, Codable {
    enum Tone: String, Sendable, Codable {
        /// Something the binary does that is worth confirming out loud.
        case confirmed = "Confirmed"
        /// A fact with no judgement attached.
        case information = "Information"
        /// Worth a reader's attention. Never a verdict, never an alarm.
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

enum MachOObservations {
    /// What the binary and its signature say about how it is protected.
    static func security(_ slice: MachOBinary.Slice, signature: CodeSignature?) -> [MachOObservation] {
        var result: [MachOObservation] = []
        let isExecutable = slice.header.fileType.constant == "MH_EXECUTE"

        if let signature {
            switch signature.presence {
            case .signed:
                result.append(.init(tone: .confirmed, title: "Code signed",
                                    evidence: signature.teamID.map { "Team ID \($0)" } ?? "A signing identity is present."))
            case .adHoc:
                result.append(.init(tone: .information, title: "Ad-hoc signed",
                                    evidence: "Signed without an identity, which no team can be held to."))
            case .unsigned:
                result.append(.init(tone: .notable, title: "Not signed",
                                    evidence: "No signature was found for this file."))
            case .unknown:
                result.append(.init(tone: .information, title: "Signature could not be read",
                                    evidence: signature.issue ?? "The system returned no signing information."))
            }
            if signature.validation == .passed {
                result.append(.init(tone: .confirmed, title: "Signature validates",
                                    evidence: "Static validation across all architectures passed."))
            } else if signature.validation == .failed {
                result.append(.init(tone: .notable, title: "Signature does not validate",
                                    evidence: signature.issue ?? "Static validation failed."))
            }
            switch signature.hardenedRuntime {
            case .yes: result.append(.init(tone: .confirmed, title: "Hardened Runtime",
                                           evidence: "The runtime flag is set in the signature."))
            case .no: result.append(.init(tone: .notable, title: "No Hardened Runtime",
                                          evidence: "The signature does not set the runtime flag."))
            case .unknown: break
            }
        } else if slice.security.hasCodeSignature {
            result.append(.init(tone: .information, title: "Signature present in the binary",
                                evidence: "LC_CODE_SIGNATURE is present; the signature itself was not checked here."))
        } else {
            result.append(.init(tone: .notable, title: "No signature in the binary",
                                evidence: "The file carries no LC_CODE_SIGNATURE load command."))
        }

        if slice.security.isPositionIndependent {
            result.append(.init(tone: .confirmed, title: "Position independent",
                                evidence: "MH_PIE is set, so the image loads at a randomised address."))
        } else if isExecutable {
            result.append(.init(tone: .notable, title: "Not position independent",
                                evidence: "MH_PIE is not set, so this executable loads at a fixed address."))
        }
        if slice.security.allowsStackExecution {
            result.append(.init(tone: .notable, title: "Executable stack",
                                evidence: "MH_ALLOW_STACK_EXECUTION is set."))
        }
        if slice.security.isAppExtensionSafe {
            result.append(.init(tone: .information, title: "App extension safe",
                                evidence: "MH_APP_EXTENSION_SAFE is set."))
        }
        if slice.security.encryption == .yes {
            result.append(.init(tone: .information, title: "Encrypted region declared",
                                evidence: "An encryption command declares a region with a non-zero identifier."))
        }
        let external = slice.runtimeSearchPaths.filter { !$0.path.hasPrefix("@") }
        if !external.isEmpty {
            result.append(.init(tone: .information,
                                title: "\(external.count) absolute runtime search path\(external.count == 1 ? "" : "s")",
                                evidence: external.map(\.path).joined(separator: ", ")))
        }
        return result
    }

    /// Facts a curious reader would want pointed out, in plain language and without alarm.
    static func interesting(_ binary: MachOBinary, slice: MachOBinary.Slice) -> [MachOObservation] {
        var result: [MachOObservation] = []
        switch binary.support {
        case .intel:
            result.append(.init(tone: .notable, title: "Intel-only binary",
                                evidence: "Runs through Rosetta 2 on Apple Silicon Macs."))
        case .appleSilicon where binary.slices.count == 1:
            result.append(.init(tone: .information, title: "Apple Silicon only",
                                evidence: "No Intel slice is present, so Intel Macs cannot run it."))
        case .universal:
            result.append(.init(tone: .information, title: "Universal binary",
                                evidence: "Ships \(binary.architectures.joined(separator: " and ")) slices."))
        default: break
        }
        if slice.security.allowsStackExecution {
            result.append(.init(tone: .notable, title: "Contains an executable stack",
                                evidence: "MH_ALLOW_STACK_EXECUTION is set in the header."))
        }
        // /usr/lib/swift is where the system keeps the Swift runtime; every Swift binary names
        // it, and calling that unusual would bury the paths that genuinely are.
        let conventional = ["/usr/lib/swift", "/System/Library/Frameworks", "/System/Library/PrivateFrameworks"]
        let unusual = slice.runtimeSearchPaths.filter { path in
            guard !conventional.contains(where: { path.path.hasPrefix($0) }) else { return false }
            return !path.path.hasPrefix("@") || path.expanded == nil || !path.exists
        }
        if !unusual.isEmpty {
            result.append(.init(tone: .notable, title: "Unusual runtime search path",
                                evidence: unusual.map { $0.exists ? $0.path : "\($0.path) — leads nowhere on this Mac" }
                                    .joined(separator: ", ")))
        }
        let external = slice.dependencies.filter { $0.classification == .external }
        if !external.isEmpty {
            result.append(.init(tone: .notable,
                                title: "References \(external.count) librar\(external.count == 1 ? "y" : "ies") outside the bundle",
                                evidence: external.map(\.installName).prefix(4).joined(separator: ", ")))
        }
        let unresolved = slice.dependencies.filter { $0.classification == .unresolved }
        if !unresolved.isEmpty {
            result.append(.init(tone: .notable,
                                title: "\(unresolved.count) dependenc\(unresolved.count == 1 ? "y" : "ies") could not be located",
                                evidence: unresolved.map(\.installName).prefix(4).joined(separator: ", ")))
        }
        let priv = slice.dependencies.filter { $0.classification == .privateFramework }
        if !priv.isEmpty {
            result.append(.init(tone: .information,
                                title: "Uses \(priv.count) Apple private framework\(priv.count == 1 ? "" : "s")",
                                evidence: priv.map(\.name).prefix(4).joined(separator: ", ")))
        }
        let weak = slice.dependencies.filter { $0.isWeak }
        if !weak.isEmpty {
            result.append(.init(tone: .information,
                                title: "\(weak.count) weakly linked librar\(weak.count == 1 ? "y" : "ies")",
                                evidence: "Weak links may be absent at runtime without the binary failing to load."))
        }
        if !slice.runtime.swiftMetadata.isEmpty {
            let metadata = slice.runtime.swiftMetadata
            result.append(.init(tone: .information, title: "Swift metadata present",
                                evidence: "\(metadata.types) type records, \(metadata.protocolConformances) protocol conformances."))
        }
        if !slice.runtime.objectiveCMetadata.isEmpty {
            let metadata = slice.runtime.objectiveCMetadata
            result.append(.init(tone: .information, title: "Objective-C metadata present",
                                evidence: "\(metadata.classes) classes, \(metadata.categories) categories, \(metadata.protocols) protocols."))
        }
        if let biggest = slice.largestSections(limit: 1).first, biggest.size > slice.size / 3 {
            result.append(.init(tone: .information, title: "One section dominates the binary",
                                evidence: "\(biggest.segment),\(biggest.name) is \(FileSize.string(Int64(biggest.size))) of \(FileSize.string(Int64(slice.size)))."))
        }
        return result
    }
}
