import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The tool's contract: what the arguments mean, and what the process returns.
///
/// A command-line tool is only as trustworthy as its exit status, and an exit status is exactly
/// the kind of thing that is right until somebody adds a flag. These tests exist so that a
/// pipeline built on `appanatomy verify` keeps meaning what it meant.
final class SignatureCommandLineTests: XCTestCase {

    private func parse(_ arguments: String...) throws -> SignatureCommandLine.Command {
        try SignatureCommandLine.parse(arguments)
    }

    // MARK: - Commands

    func testInspectDefaultsToTextWithNestedCodeIncluded() throws {
        guard case let .inspect(path, subject, format, includeNested, gatekeeper, onlineTrust, hash) =
                try parse("inspect", "/Applications/Notes.app") else { return XCTFail("Not an inspect") }
        XCTAssertEqual(path, "/Applications/Notes.app")
        XCTAssertEqual(subject, .signature, "The signature is what inspect answers unless asked otherwise")
        XCTAssertEqual(format, .text)
        XCTAssertTrue(includeNested)
        // The two that reach outside this Mac are off unless asked for, and that is the point.
        XCTAssertFalse(gatekeeper)
        XCTAssertFalse(onlineTrust)
        // So is the one that reads every byte of the bundle.
        XCTAssertFalse(hash)
    }

    func testNetworkWatchesForTenSecondsUnlessToldOtherwiseAndResolvesNothingByDefault() throws {
        guard case let .network(path, seconds, interval, format, resolveHostnames) =
                try parse("network", "/Applications/Notes.app") else { return XCTFail("Not a network watch") }
        XCTAssertEqual(path, "/Applications/Notes.app")
        XCTAssertEqual(seconds, 10)
        XCTAssertEqual(interval, 1)
        XCTAssertEqual(format, .text)
        // The one thing in this command that reaches off this Mac stays off until asked for.
        XCTAssertFalse(resolveHostnames)
    }

    func testNetworkReadsItsFlagsAndClampsAWatchThatWouldObserveNothing() throws {
        guard case let .network(_, seconds, interval, format, resolveHostnames) =
                try parse("network", "App.app", "--seconds", "0", "--interval", "0",
                          "--json", "--resolve-hostnames") else { return XCTFail("Not a network watch") }
        XCTAssertEqual(seconds, 0.5, "A watch of no length would report an empty session as a quiet app.")
        XCTAssertEqual(interval, 0.25, "A sample every millisecond is a load, not a measurement.")
        XCTAssertEqual(format, .json)
        XCTAssertTrue(resolveHostnames)
    }

    func testNetworkNeedsAPathAndRefusesAnUnknownFlag() {
        XCTAssertThrowsError(try parse("network")) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .missingPath("network"))
        }
        XCTAssertThrowsError(try parse("network", "App.app", "--capture-payload")) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .unknownOption("--capture-payload"))
        }
        XCTAssertThrowsError(try parse("network", "App.app", "--seconds", "--json")) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .missingValue("--seconds"),
                           "A flag's value is never the next flag.")
        }
    }

    func testNetworkReadsNoSignatureOrPrivacyWork() throws {
        let command = try parse("network", "App.app")
        XCTAssertFalse(SignatureCommandLine.needsSignature(command))
        XCTAssertFalse(SignatureCommandLine.needsNestedCode(command))
        XCTAssertFalse(SignatureCommandLine.needsPrivacy(command))
        XCTAssertFalse(SignatureCommandLine.needsEntitlements(command))
    }

    func testInspectFlagsAreReadAndTheSignatureFlagIsAccepted() throws {
        guard case let .inspect(_, subject, format, includeNested, gatekeeper, onlineTrust, hash) =
                try parse("inspect", "App.app", "--signature", "--json", "--no-nested",
                          "--gatekeeper", "--online-trust") else { return XCTFail("Not an inspect") }
        XCTAssertEqual(subject, .signature)
        XCTAssertEqual(format, .json)
        XCTAssertFalse(includeNested)
        XCTAssertTrue(gatekeeper)
        XCTAssertTrue(onlineTrust)
    }

    func testVerifyCollectsEveryExpectationIncludingRepeatedEntitlements() throws {
        guard case let .verify(path, policy, _, _, format) = try parse(
            "verify", "App.app", "--team", "ABCDE12345", "--bundle-id", "com.example.app",
            "--signing-id", "com.example.signed", "--valid", "--hardened-runtime", "--sandbox",
            "--notarized", "--timestamp", "--nested-valid", "--nested-same-team",
            "--require-entitlement", "com.apple.security.app-sandbox",
            "--require-entitlement", "com.apple.security.network.client",
            "--forbid-entitlement", "com.apple.security.cs.debugger", "--json")
        else { return XCTFail("Not a verify") }
        XCTAssertEqual(path, "App.app")
        XCTAssertEqual(format, .json)
        XCTAssertEqual(policy.expectedTeamIdentifier, "ABCDE12345")
        XCTAssertEqual(policy.expectedBundleIdentifier, "com.example.app")
        XCTAssertEqual(policy.expectedSigningIdentifier, "com.example.signed")
        XCTAssertTrue(policy.requiresValidSignature)
        XCTAssertTrue(policy.requiresHardenedRuntime)
        XCTAssertTrue(policy.requiresSandbox)
        XCTAssertTrue(policy.requiresNotarization)
        XCTAssertTrue(policy.requiresSecureTimestamp)
        XCTAssertTrue(policy.requiresValidNestedCode)
        XCTAssertTrue(policy.requiresSameTeamNestedCode)
        XCTAssertEqual(policy.requiredEntitlements,
                       ["com.apple.security.app-sandbox", "com.apple.security.network.client"])
        XCTAssertEqual(policy.forbiddenEntitlements, ["com.apple.security.cs.debugger"])
    }

    func testHelpAndVersion() throws {
        XCTAssertEqual(try parse("help"), .help)
        XCTAssertEqual(try parse("--help"), .help)
        XCTAssertEqual(try parse("-h"), .help)
        XCTAssertEqual(try parse("version"), .version)
        XCTAssertEqual(try parse("--version"), .version)
        XCTAssertTrue(SignatureCommandLine.usage.contains("EXIT STATUS"))
        XCTAssertTrue(SignatureCommandLine.usage.contains("evidence that a program is safe"))
        XCTAssertTrue(SignatureCommandLine.usage.contains("--privacy"))
    }

    // MARK: - Refusals

    /// The one that matters most: a verify with nothing to check would pass anything.
    func testVerifyWithNoExpectationsIsRefused() {
        XCTAssertThrowsError(try parse("verify", "App.app")) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .emptyPolicy)
        }
    }

    /// A flag must not swallow the next flag as its value.
    func testAFlagExpectingAValueWillNotTakeAnotherFlag() {
        XCTAssertThrowsError(try parse("verify", "App.app", "--team", "--valid")) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .missingValue("--team"))
        }
        XCTAssertThrowsError(try parse("verify", "App.app", "--bundle-id")) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .missingValue("--bundle-id"))
        }
    }

    func testBadInputIsNamedRatherThanIgnored() {
        XCTAssertThrowsError(try SignatureCommandLine.parse([])) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .noCommand)
        }
        XCTAssertThrowsError(try parse("assess", "App.app")) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .unknownCommand("assess"))
        }
        XCTAssertThrowsError(try parse("inspect")) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .missingPath("inspect"))
        }
        XCTAssertThrowsError(try parse("verify", "--valid")) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .missingPath("verify"))
        }
        // An unknown option is a mistake, not something to skip past silently.
        XCTAssertThrowsError(try parse("inspect", "App.app", "--deep")) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .unknownOption("--deep"))
        }
        for error in [SignatureCommandLine.ParseError.noCommand, .unknownCommand("x"),
                      .missingPath("verify"), .missingValue("--team"), .unknownOption("--x"), .emptyPolicy,
                      .unknownCategory("webcam")] {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    // MARK: - The slow half is only paid for when something asks

    func testNestedCodeIsReadOnlyWhenItIsNeeded() throws {
        XCTAssertTrue(SignatureCommandLine.needsNestedCode(try parse("inspect", "App.app")))
        XCTAssertFalse(SignatureCommandLine.needsNestedCode(try parse("inspect", "App.app", "--no-nested")))
        XCTAssertFalse(SignatureCommandLine.needsNestedCode(try parse("verify", "App.app", "--valid")))
        XCTAssertTrue(SignatureCommandLine.needsNestedCode(try parse("verify", "App.app", "--nested-valid")))
        XCTAssertTrue(SignatureCommandLine.needsNestedCode(try parse("verify", "App.app", "--nested-same-team")))
        XCTAssertFalse(SignatureCommandLine.needsNestedCode(.help))
    }

    // MARK: - Exit statuses

    func testExitStatusesAreTheDocumentedOnes() {
        XCTAssertEqual(SignatureCommandLine.Status.ok, 0)
        XCTAssertEqual(SignatureCommandLine.Status.badInput, 1)
        XCTAssertEqual(SignatureCommandLine.Status.policyFailed, 2)
        for status in [SignatureCommandLine.Status.ok, SignatureCommandLine.Status.badInput,
                       SignatureCommandLine.Status.policyFailed] {
            XCTAssertTrue(SignatureCommandLine.usage.contains("\n  \(status)  "),
                          "Exit status \(status) must be documented in the usage text")
        }
    }

    // MARK: files

    func testFilesTakesAPathAndDefaultsToText() throws {
        guard case let .files(path, format) = try SignatureCommandLine.parse(["files", "/Applications/Fixture.app"])
        else { return XCTFail("Expected a files command.") }
        XCTAssertEqual(path, "/Applications/Fixture.app")
        XCTAssertEqual(format, .text, "Text by default, like every other subcommand.")
    }

    func testFilesAcceptsTheSameFormatFlagsAsTheRest() throws {
        guard case let .files(_, json) = try SignatureCommandLine.parse(["files", "/a", "--json"])
        else { return XCTFail("Expected a files command.") }
        XCTAssertEqual(json, .json)
        guard case let .files(_, markdown) = try SignatureCommandLine.parse(["files", "/a", "--markdown"])
        else { return XCTFail("Expected a files command.") }
        XCTAssertEqual(markdown, .markdown)
    }

    func testFilesWithoutAPathIsRejected() {
        XCTAssertThrowsError(try SignatureCommandLine.parse(["files"])) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .missingPath("files"))
        }
    }

    func testFilesRejectsAnUnknownOptionRatherThanTreatingItAsAPath() {
        XCTAssertThrowsError(try SignatureCommandLine.parse(["files", "/a", "--seconds"])) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .unknownOption("--seconds"))
        }
    }

    /// A reading is not a policy check, so it never reports a policy failure.
    func testFilesNeedsNoPolicySubject() {
        let command = SignatureCommandLine.Command.files(path: "/a", format: .json)
        XCTAssertFalse(SignatureCommandLine.needsSignature(command))
        XCTAssertFalse(SignatureCommandLine.needsPrivacy(command))
        XCTAssertFalse(SignatureCommandLine.needsEntitlements(command))
    }

    func testTheUsageTextDocumentsTheFilesCommand() {
        XCTAssertTrue(SignatureCommandLine.usage.contains("appanatomy files"))
        XCTAssertTrue(SignatureCommandLine.usage.contains("appanatomy.open-files/1"))
        XCTAssertTrue(SignatureCommandLine.usage.contains("never whose it is"),
                      "The one thing somebody reading --help must not misunderstand.")
    }
}
