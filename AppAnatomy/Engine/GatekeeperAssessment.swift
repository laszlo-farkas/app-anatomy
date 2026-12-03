import Foundation

/// What Gatekeeper would say about this code, asked as its own question.
///
/// A valid signature is not a Gatekeeper verdict. Gatekeeper weighs policy the signature knows
/// nothing about — quarantine, notarization tickets, the rules an administrator set — so it is
/// asked separately or not answered at all.
///
/// **Why a command-line tool is used here, when nothing else in this feature does.** The
/// assessment API (`SecAssessment`) is not in the public SDK; there is no header to compile
/// against. The choices were to declare private symbols by hand, which would break silently on
/// a system update, or to use `spctl` in an adapter of its own. This is that adapter, and it is
/// the only place in the inspector that runs a tool.
///
/// **What is read is the exit status, never the text.** `spctl` prints a localized sentence
/// whose wording is not API; a check written as `output.contains("accepted")` is a check that is
/// wrong in the first language nobody tested. The exit status is a stable, structured signal:
/// 0 for accepted, 3 for rejected, anything else for a question that could not be asked.
struct GatekeeperAssessment: Sendable, Equatable, Codable {
    enum Verdict: String, Sendable, Codable {
        case accepted = "Accepted"
        case rejected = "Rejected"
        case unavailable = "Unavailable"
        case notChecked = "Not Checked"

        var explanation: String {
            switch self {
            case .accepted: "Gatekeeper would allow this code to run as it stands."
            case .rejected: "Gatekeeper would not allow this code to run without the user overriding it. Locally built and ad hoc signed software is ordinarily rejected, which is not a finding against it."
            case .unavailable: "The assessment could not be completed, so nothing is claimed either way."
            case .notChecked: "Not asked. Gatekeeper assessment runs only when requested."
            }
        }

        var symbol: String {
            switch self {
            case .accepted: "checkmark.shield"
            case .rejected: "xmark.shield"
            case .unavailable, .notChecked: "questionmark.circle"
            }
        }
    }

    let verdict: Verdict
    /// The policy the assessment was made under, in Gatekeeper's own vocabulary.
    let operation: String
    let exitStatus: Int32?
    let assessedAt: Date

    static let notChecked = GatekeeperAssessment(verdict: .notChecked, operation: "execute",
                                                 exitStatus: nil, assessedAt: .distantPast)

    /// Runs one assessment. Never automatic: the interface asks for it explicitly.
    ///
    /// - Parameter timeout: a ceiling, because a first assessment can consult Apple's
    ///   notarization service and a machine with no route to it should not hang the section.
    static func assess(at url: URL, operation: String = "execute",
                       timeout: TimeInterval = 20) -> GatekeeperAssessment {
        let tool = URL(fileURLWithPath: "/usr/sbin/spctl")
        guard FileManager.default.isExecutableFile(atPath: tool.path) else {
            return GatekeeperAssessment(verdict: .unavailable, operation: operation,
                                        exitStatus: nil, assessedAt: Date())
        }
        let process = Process()
        process.executableURL = tool
        process.arguments = ["--assess", "--type", operation, url.standardizedFileURL.path]
        // The output is discarded deliberately. Only the exit status is a contract.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            return GatekeeperAssessment(verdict: .unavailable, operation: operation,
                                        exitStatus: nil, assessedAt: Date())
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard !process.isRunning else {
            process.terminate()
            return GatekeeperAssessment(verdict: .unavailable, operation: operation,
                                        exitStatus: nil, assessedAt: Date())
        }
        let status = process.terminationStatus
        let verdict: Verdict = switch status {
        case 0: .accepted
        case 3: .rejected
        default: .unavailable
        }
        return GatekeeperAssessment(verdict: verdict, operation: operation,
                                    exitStatus: status, assessedAt: Date())
    }
}
