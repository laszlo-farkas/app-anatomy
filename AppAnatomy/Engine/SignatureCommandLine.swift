import Foundation

/// The command line as a value, so the tool's contract can be tested without running it.
///
/// Argument parsing is where a tool quietly goes wrong: a flag that silently takes the next flag
/// as its value, a `verify` with no expectations that passes anything, an exit status that says
/// success when a check failed. None of that is visible from reading the code, and all of it is
/// visible from a test — but only if the parsing is separable from the process that does the
/// printing and the exiting. So it lives here, beside the engine, and `CLI/` is left with the
/// input and output.
///
/// It covers all three of the tool's subjects. `--privacy` asks the same two commands about what
/// an application declares about private data rather than about who signed it, `--entitlements`
/// asks what its signature entitles it and everything it ships to do, and a `verify` can carry
/// expectations of any of the three — a pipeline usually wants more than one in a single run.
enum SignatureCommandLine {
    enum Format: String, Sendable, Equatable {
        case text, json, markdown
        /// Graphviz, for the anatomy graph. Meaningless for the other subjects, which have no
        /// graph to draw, and reported as such rather than silently ignored.
        case dot
    }

    /// What is being asked about. Five questions, one tool: `what is sealed here`, `what does
    /// this say it may reach`, `what is this entitled to do`, `what is this made of`, and
    /// `how do all of those fit together`.
    enum Subject: String, Sendable, Equatable {
        case signature, privacy, entitlements, bundle, anatomy
    }

    enum Command: Sendable, Equatable {
        case inspect(path: String, subject: Subject, format: Format, includeNested: Bool,
                     gatekeeper: Bool, onlineTrust: Bool, hash: Bool = false)
        /// Watches an application's sockets for a while and reports what was observed. The one
        /// command that takes time on purpose: a runtime observation cannot be made instantly,
        /// and a tool that pretended otherwise would report an empty session as a quiet app.
        case network(path: String, seconds: Double, interval: Double, format: Format,
                     resolveHostnames: Bool)
        /// Reads the filesystem objects an application's processes hold open, once.
        ///
        /// Unlike `network` this takes no duration: an open-file reading is a snapshot of state
        /// rather than a capture of events, and watching for ten seconds would produce ten
        /// snapshots without turning them into a history. What a script gets is what was open
        /// when each process was asked.
        case files(path: String, format: Format)
        case verify(path: String, policy: SignaturePolicy, privacy: PrivacyPolicy,
                    entitlements: EntitlementPolicy, format: Format)
        case help
        case version
    }

    enum ParseError: LocalizedError, Equatable {
        case noCommand
        case unknownCommand(String)
        case missingPath(String)
        case missingValue(String)
        case unknownOption(String)
        case emptyPolicy
        case unknownCategory(String)

        var errorDescription: String? {
            switch self {
            case .noCommand: "No command given. Try: appanatomy help"
            case .unknownCommand(let name): "Unknown command “\(name)”. Try: appanatomy help"
            case .missingPath(let command): "\(command) needs a path to an application or binary."
            case .missingValue(let flag): "\(flag) needs a value."
            case .unknownOption(let flag): "Unknown option “\(flag)”."
            case .emptyPolicy: "verify with no expectations would pass anything. Give it at least one, such as --valid."
            case .unknownCategory(let name):
                "Unknown privacy category “\(name)”. One of: "
                    + PrivacyCategory.allCases.map(\.commandLineName).joined(separator: ", ")
            }
        }
    }

    /// What the process returns. These are the contract, so they are named rather than typed in.
    enum Status {
        /// What was asked for held.
        static let ok: Int32 = 0
        /// The input could not be read, or the arguments made no sense.
        static let badInput: Int32 = 1
        /// A policy check failed.
        static let policyFailed: Int32 = 2
    }

    static func parse(_ arguments: [String]) throws -> Command {
        guard let command = arguments.first else { throw ParseError.noCommand }
        let rest = Array(arguments.dropFirst())
        switch command {
        case "inspect": return try inspect(rest)
        case "network": return try network(rest)
        case "files": return try files(rest)
        case "verify": return try verify(rest)
        case "help", "--help", "-h": return .help
        case "version", "--version": return .version
        default: throw ParseError.unknownCommand(command)
        }
    }

    private static func inspect(_ arguments: [String]) throws -> Command {
        var format = Format.text
        var subject = Subject.signature
        var includeNested = true
        var gatekeeper = false
        var onlineTrust = false
        var hash = false
        var paths: [String] = []
        var index = arguments.startIndex

        while index < arguments.endIndex {
            let argument = arguments[index]
            index += 1
            switch argument {
            case "--json": format = .json
            case "--markdown": format = .markdown
            case "--dot": format = .dot
            // The default subject, named explicitly the way the product brief writes it.
            case "--signature": subject = .signature
            case "--privacy": subject = .privacy
            case "--entitlements": subject = .entitlements
            case "--bundle": subject = .bundle
            case "--anatomy", "--relationships": subject = .anatomy
            case "--hash": hash = true
            case "--no-nested": includeNested = false
            case "--gatekeeper": gatekeeper = true
            case "--online-trust": onlineTrust = true
            case let flag where flag.hasPrefix("-"): throw ParseError.unknownOption(flag)
            default: paths.append(argument)
            }
        }
        guard let path = paths.first else { throw ParseError.missingPath("inspect") }
        return .inspect(path: path, subject: subject, format: format, includeNested: includeNested,
                        gatekeeper: gatekeeper, onlineTrust: onlineTrust, hash: hash)
    }

    private static func files(_ arguments: [String]) throws -> Command {
        var format = Format.text
        var paths: [String] = []
        for argument in arguments {
            switch argument {
            case "--json": format = .json
            case "--markdown": format = .markdown
            case "--dot": format = .dot
            case let flag where flag.hasPrefix("-"): throw ParseError.unknownOption(flag)
            default: paths.append(argument)
            }
        }
        guard let path = paths.first else { throw ParseError.missingPath("files") }
        return .files(path: path, format: format)
    }

    private static func network(_ arguments: [String]) throws -> Command {
        var seconds = 10.0
        var interval = 1.0
        var format = Format.text
        var resolveHostnames = false
        var paths: [String] = []
        var index = arguments.startIndex

        func value(_ flag: String) throws -> String {
            guard index < arguments.endIndex, !arguments[index].hasPrefix("--") else {
                throw ParseError.missingValue(flag)
            }
            defer { index += 1 }
            return arguments[index]
        }

        while index < arguments.endIndex {
            let argument = arguments[index]
            index += 1
            switch argument {
            case "--json": format = .json
            case "--markdown": format = .markdown
            case "--dot": format = .dot
            case "--seconds": seconds = Double(try value("--seconds")) ?? seconds
            case "--interval": interval = Double(try value("--interval")) ?? interval
            case "--resolve-hostnames": resolveHostnames = true
            case let flag where flag.hasPrefix("-"): throw ParseError.unknownOption(flag)
            default: paths.append(argument)
            }
        }
        guard let path = paths.first else { throw ParseError.missingPath("network") }
        // A watch of no length observes nothing, and a sample every millisecond is a load
        // rather than a measurement. Both are clamped rather than refused.
        return .network(path: path, seconds: max(0.5, seconds), interval: max(0.25, interval),
                        format: format, resolveHostnames: resolveHostnames)
    }

    private static func verify(_ arguments: [String]) throws -> Command {
        var policy = SignaturePolicy()
        var privacy = PrivacyPolicy()
        var entitlements = EntitlementPolicy()
        var format = Format.text
        var paths: [String] = []
        var index = arguments.startIndex

        /// A flag's value is the next argument, and never another flag: `--team --valid` is a
        /// mistake worth reporting rather than a team called "--valid".
        func value(_ flag: String) throws -> String {
            guard index < arguments.endIndex, !arguments[index].hasPrefix("--") else {
                throw ParseError.missingValue(flag)
            }
            defer { index += 1 }
            return arguments[index]
        }

        while index < arguments.endIndex {
            let argument = arguments[index]
            index += 1
            switch argument {
            case "--team": policy.expectedTeamIdentifier = try value("--team")
            case "--bundle-id": policy.expectedBundleIdentifier = try value("--bundle-id")
            case "--signing-id": policy.expectedSigningIdentifier = try value("--signing-id")
            case "--valid": policy.requiresValidSignature = true
            case "--hardened-runtime": policy.requiresHardenedRuntime = true
            case "--sandbox": policy.requiresSandbox = true
            case "--notarized": policy.requiresNotarization = true
            case "--timestamp": policy.requiresSecureTimestamp = true
            case "--nested-valid": policy.requiresValidNestedCode = true
            case "--nested-same-team": policy.requiresSameTeamNestedCode = true
            case "--require-entitlement": policy.requiredEntitlements.append(try value("--require-entitlement"))
            case "--forbid-entitlement": policy.forbiddenEntitlements.append(try value("--forbid-entitlement"))
            case "--require-privacy-declaration":
                privacy.requiredCategories.append(try category("--require-privacy-declaration"))
            case "--forbid-privacy-declaration":
                privacy.forbiddenCategories.append(try category("--forbid-privacy-declaration"))
            case "--require-privacy-manifest": privacy.requiresPrivacyManifest = true
            case "--fail-if-tracking-declared": privacy.forbidsDeclaredTracking = true
            // The entitlement expectations read every signed component rather than the outer
            // signature alone, which is the only way they mean anything: an application can be
            // sandboxed while the service it ships is not.
            case "--require-entitlement-everywhere":
                entitlements.requiredEntitlements.append(try value("--require-entitlement-everywhere"))
            case "--forbid-entitlement-anywhere":
                entitlements.forbiddenEntitlements.append(try value("--forbid-entitlement-anywhere"))
            case "--all-sandboxed": entitlements.requiresSandboxEverywhere = true
            case "--no-network-server": entitlements.forbidsNetworkServer = true
            case "--library-validation": entitlements.forbidsDisabledLibraryValidation = true
            case "--no-debug-entitlement": entitlements.forbidsDebugEntitlement = true
            case "--no-temporary-exceptions": entitlements.forbidsTemporaryExceptions = true
            case "--json": format = .json
            case let flag where flag.hasPrefix("-"): throw ParseError.unknownOption(flag)
            default: paths.append(argument)
            }
        }
        guard let path = paths.first else { throw ParseError.missingPath("verify") }
        guard !policy.isEmpty || !privacy.isEmpty || !entitlements.isEmpty else { throw ParseError.emptyPolicy }
        return .verify(path: path, policy: policy, privacy: privacy,
                       entitlements: entitlements, format: format)

        func category(_ flag: String) throws -> PrivacyCategory {
            let name = try value(flag)
            guard let category = PrivacyCategory(commandLineName: name) else {
                throw ParseError.unknownCategory(name)
            }
            return category
        }
    }

    /// Whether nested code has to be read at all, which is the slow half of the analysis.
    static func needsNestedCode(_ command: Command) -> Bool {
        switch command {
        case let .inspect(_, subject, _, includeNested, _, _, _): subject == .signature && includeNested
        case let .verify(_, policy, _, _, _): policy.requiresValidNestedCode || policy.requiresSameTeamNestedCode
        case .network, .files, .help, .version: false
        }
    }

    /// Whether the signature has to be read at all. A privacy-only verify still needs it for the
    /// capability layer; a privacy inspection reads entitlements itself, per component.
    static func needsSignature(_ command: Command) -> Bool {
        switch command {
        case let .inspect(_, subject, _, _, _, _, _): subject == .signature
        case let .verify(_, policy, _, _, _): !policy.isEmpty
        case .network, .files, .help, .version: false
        }
    }

    static func needsPrivacy(_ command: Command) -> Bool {
        switch command {
        case let .inspect(_, subject, _, _, _, _, _): subject == .privacy
        case let .verify(_, _, privacy, _, _): !privacy.isEmpty
        case .network, .files, .help, .version: false
        }
    }

    /// Whether the entitlements of every component have to be read.
    static func needsEntitlements(_ command: Command) -> Bool {
        switch command {
        case let .inspect(_, subject, _, _, _, _, _): subject == .entitlements
        case let .verify(_, _, _, entitlements, _): !entitlements.isEmpty
        case .network, .files, .help, .version: false
        }
    }

    static let version = "0.4"

    static let usage = """
        appanatomy \(version) — signature and privacy inspection for scripts and pipelines

        USAGE
          appanatomy inspect <path> [--signature | --privacy | --entitlements |
                                     --bundle | --anatomy]
                                    [--json | --markdown | --dot] [--no-nested]
                                    [--gatekeeper] [--online-trust]
          appanatomy network <path> [--seconds N] [--interval N] [--json | --markdown]
                                    [--resolve-hostnames]
          appanatomy files   <path> [--json | --markdown]
          appanatomy verify  <path> [expectations…] [--json]

        INSPECT
          Prints what the signature says, what the app declares about private data, what
          its signature entitles it and everything it ships to do, or what the bundle is
          made of, or how every one of those fits together. Text by default,
          --json for a stable schema (appanatomy.code-signature/1, appanatomy.privacy/1,
          appanatomy.entitlements/1, appanatomy.bundle/1 or appanatomy.anatomy/2), --markdown
          for a report a person will read.
          --signature      who sealed this code, and whether the seal is intact (default)
          --privacy        what it declares it may reach, and what that does not prove
          --entitlements   what it is entitled to do, per signed component
          --bundle         what the bundle is made of: components, roles and relationships
          --anatomy        the whole application as one graph: what it is made of, what
                           links to what, who signed it, what they share, and the evidence
                           behind every connection. --relationships means the same thing
          --dot            with --anatomy, Graphviz DOT instead of text
          --hash           with --bundle, a SHA-256 for every component. Reads every byte,
                           so it is opt-in: use it to check a build is reproducible
          --no-nested      skip verifying embedded frameworks, helpers and services
          --gatekeeper     also ask what Gatekeeper would say (runs spctl)
          --online-trust   also check certificate revocation (the only network access)

        NETWORK
          Watches the sockets of the application's running processes for a while and reports
          what was observed: hosts, connections, the process holding each one, and the
          component that process is running. Sampled rather than captured, so a connection
          that opens and closes between two samples is never seen. No payload is read.
          It reports what was observed while watching, which is never a statement that an
          application does not use the network.
          --seconds N          how long to watch. Default 10
          --interval N         seconds between samples. Default 1
          --resolve-hostnames  ask the system resolver for a name per address. Off by
                               default, because a reverse lookup sends the observed
                               addresses to a name server, and the answer is a likely name
          --json               the network session as a document (appanatomy.network/1)
          --markdown           the same session as a report a person will read

        FILES
          Reads the filesystem objects the application's running processes hold open, once,
          and reports them grouped by where they are: the person's own files, application
          support, caches, containers, the bundle itself, temporary space, system resources.
          A location is where a file is, never whose it is — an application holding somebody's
          document open has opened it, which is not a claim on it. An access mode is how a
          descriptor was opened, never evidence that anything was read or written through it.
          Processes are read one after another, so this is what each held open when it was
          asked, not the state of the machine at one instant, and not a history of what the
          application has ever touched. A process this user may not read is reported as
          refused rather than as a process with nothing open.
          --json               the reading as a document (appanatomy.open-files/1)
          --markdown           the same reading as a report a person will read

        VERIFY
          Checks the application against expectations and exits 2 if any of them fail.
          At least one expectation is required: a verify with none would pass anything.
          Signature and privacy expectations can be given in the same run.
          --team <ID>                     signed by this development team
          --bundle-id <ID>                this bundle identifier
          --signing-id <ID>               this code signing identifier
          --valid                         the signature verifies
          --hardened-runtime              CS_RUNTIME is set
          --sandbox                       the app sandbox entitlement is set
          --notarized                     a notarization ticket was accepted
          --timestamp                     a secure timestamp is present
          --nested-valid                  every embedded component verifies
          --nested-same-team              no embedded component is signed by another team
          --require-entitlement <KEY>     this entitlement is present (repeatable)
          --forbid-entitlement <KEY>      this entitlement is absent (repeatable)
          --require-privacy-declaration <AREA>
                                          this privacy area is declared (repeatable)
          --forbid-privacy-declaration <AREA>
                                          this privacy area is not declared (repeatable)
          --require-privacy-manifest      the app ships a PrivacyInfo.xcprivacy
          --fail-if-tracking-declared     no component declares tracking

          These read every signed component, not the outer signature alone:
          --require-entitlement-everywhere <KEY>
                                          every component carries it (repeatable)
          --forbid-entitlement-anywhere <KEY>
                                          no component carries it (repeatable)
          --all-sandboxed                 every component is sandboxed, or inherits one
          --no-network-server             no component listens for incoming connections
          --library-validation            no component waives library validation
          --no-debug-entitlement          no component carries get-task-allow
          --no-temporary-exceptions       no component carries a temporary sandbox exception

        PRIVACY AREAS
          \(PrivacyCategory.allCases.map(\.commandLineName).joined(separator: ", "))

        EXIT STATUS
          0  what was asked for held
          1  the input could not be read, or the arguments made no sense
          2  a policy check failed

        A signature shows who sealed the code and that the seal is intact. Privacy
        output is what an app declares and what it is able to reach — never what it
        was permitted to do, and never what it did. An entitlement is a capability a
        signature carries: it is not a permission somebody granted, and not a record
        of anything the code has done.
        Neither is evidence that a program is safe, and this tool never says so.
        """
}
