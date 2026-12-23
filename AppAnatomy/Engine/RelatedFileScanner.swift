import Darwin
import Foundation

/// Finds files that may belong to an application, and explains every match.
///
/// The scan is read-only and bounded: it reads the top level of well-known library
/// locations rather than walking the whole filesystem. Nothing here removes anything, and a
/// name resemblance alone never produces better than `possible` confidence. Each match carries
/// the evidence it was made from, and the confidence is derived from that evidence rather
/// than asserted beside it.
struct RelatedFileScanner: Sendable {
    /// The identity a scan is run against. Named `Request` where it is used as an argument.
    typealias Request = ApplicationIdentity

    /// Directory sizes are summed under a node cap so one huge cache cannot stall a scan.
    var maximumSizeNodes = 20_000

    /// How many unmatched top-level directories are opened to look one level deeper.
    var maximumNestedDirectories = 400

    /// How many code signatures the scan will read to settle ownership.
    ///
    /// Reading one is cheap — the identity, never a verification — but the ceiling keeps a
    /// pathological library from turning a scan into hundreds of Security calls. Signatures
    /// are only read for background components, where the answer changes the finding.
    var maximumSignatureReads = 80

    struct Location: Sendable {
        let url: URL
        let category: RelatedFile.Category
        var parsesLaunchdJobs = false
        /// Vendors commonly nest their data one level down, as in `Application Support/Acme/App`.
        var searchesNested = false
    }

    /// Recognises a folder as holding a copy of one of the application's own binaries.
    ///
    /// Name matching cannot see that `Application Support/Google/GoogleUpdater` is Chrome's: the
    /// folder carries neither the application's identifier nor a resemblance to its name. What
    /// connects them is that the binaries inside it are the same builds Chrome ships, which is a
    /// fact about the files. Where that is true the folder becomes a finding it would otherwise
    /// never have been.
    ///
    /// Only folders already near the application — inside a folder named for it or its vendor,
    /// or named after one of its own tokens — are examined, because reading every folder in
    /// Application Support and Caches means walking a third of a million files and several
    /// seconds, and would have the inspector opening other applications' private data.
    var recognisesCopies: MachOBuildIndex?

    /// The searched locations. Injectable so the matching rules can be tested in isolation.
    var locations: [Location] = RelatedFileScanner.standardLocations

    /// The searched locations, in the order they are walked.
    ///
    /// Where each folder *is* comes from `StandardLocation`, which is the one table that knows.
    /// What each folder *means* stays here: that `LaunchAgents` holds launch jobs worth parsing,
    /// that `Application Support` is worth searching one level down, and which `RelatedFile`
    /// category a finding there belongs to are all judgements about uninstalling an application,
    /// and the file inspector reading the same table reaches entirely different ones. Sharing
    /// the paths is not sharing the meaning.
    static var standardLocations: [Location] {
        func at(_ kind: StandardLocation.Kind, _ domain: StandardLocation.Domain,
                _ category: RelatedFile.Category, launchd: Bool = false,
                nested: Bool = false) -> Location? {
            guard let url = StandardLocation.url(kind, in: domain) else { return nil }
            return Location(url: url, category: category, parsesLaunchdJobs: launchd,
                            searchesNested: nested)
        }
        func user(_ kind: StandardLocation.Kind, _ category: RelatedFile.Category,
                  launchd: Bool = false, nested: Bool = false) -> Location? {
            at(kind, .user, category, launchd: launchd, nested: nested)
        }
        func system(_ kind: StandardLocation.Kind, _ category: RelatedFile.Category,
                    launchd: Bool = false, nested: Bool = false) -> Location? {
            at(kind, .local, category, launchd: launchd, nested: nested)
        }
        return [
            user(.applicationSupport, .applicationSupport, nested: true),
            user(.caches, .caches, nested: true),
            user(.preferences, .preferences),
            user(.preferencesByHost, .preferences),
            user(.containers, .containers),
            user(.groupContainers, .groupContainers),
            user(.logs, .logs, nested: true),
            user(.savedApplicationState, .savedState),
            user(.httpStorage, .httpStorage),
            user(.webKitStorage, .httpStorage),
            // `~/Library/Cookies` is deliberately absent. No process can read it, not even
            // one holding Full Disk Access, and it is empty on current systems: cookies live
            // in HTTPStorages above, which is readable. Scanning it produced a permission
            // notice asking the reader to grant something that would not have helped.
            user(.launchAgents, .launchAgent, launchd: true),
            system(.applicationSupport, .applicationSupport, nested: true),
            system(.caches, .caches, nested: true),
            system(.preferences, .preferences),
            system(.logs, .logs, nested: true),
            system(.privilegedHelperTools, .privilegedHelper),
            system(.launchAgents, .launchAgent, launchd: true),
            system(.launchDaemons, .launchDaemon, launchd: true),
        ].compactMap { $0 }
    }

    func scan(_ request: Request) throws -> RelatedFileReport {
        var files: [RelatedFile] = []
        var signatureBudget = maximumSignatureReads
        /// Path to position in `files`, so a path found twice gains evidence instead of a
        /// duplicate row: a privileged helper is both named for a component identifier and
        /// run by a launch daemon, and both facts are worth showing.
        var index: [String: Int] = [:]
        var issues: [String] = []
        var denied: [URL] = []

        /// A background component is asked what its own signature says about who owns it.
        ///
        /// This is where the Code Signature Inspector pays for itself outside its own pane: a
        /// helper attributed by name alone becomes a helper attributed by the identifier it was
        /// signed under, and one signed by another team says so before anybody moves it.
        func signatureEvidence(_ url: URL, category: RelatedFile.Category) -> [Evidence] {
            // A launchd job is a property list rather than code. What it *runs* is code, and
            // that is reached through the helper reference below, so no budget is spent here.
            guard category.isBackgroundComponent, category != .launchAgent, category != .launchDaemon,
                  signatureBudget > 0 else { return [] }
            signatureBudget -= 1
            return SigningOwnership.evidence(at: url, request: request, unsignedIsNotable: true)
        }

        func record(_ url: URL, category: RelatedFile.Category, evidence: [Evidence],
                    component: String? = nil, declaration: LaunchdDeclaration? = nil) {
            guard !evidence.isEmpty else { return }
            let path = url.standardizedFileURL.path
            if let existing = index[path] {
                for piece in evidence where !files[existing].evidence.contains(piece) {
                    files[existing].evidence.append(piece)
                }
                files[existing].componentIdentifier = files[existing].componentIdentifier ?? component
                files[existing].launchDeclaration = files[existing].launchDeclaration ?? declaration
                return
            }
            index[path] = files.count
            files.append(file(at: url, category: category, evidence: evidence,
                              component: component, owner: request.bundleIdentifier))
            files[files.count - 1].launchDeclaration = declaration
        }

        for location in locations {
            try Task.checkCancellation()
            let contents: [URL]
            do {
                contents = try FileManager.default.contentsOfDirectory(
                    at: location.url,
                    includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey]
                )
            } catch CocoaError.fileReadNoSuchFile {
                continue
            } catch {
                if Self.isPermissionDenial(error) { denied.append(location.url) }
                else { issues.append("\(location.url.path): \(error.localizedDescription)") }
                continue
            }

            var nestedBudget = maximumNestedDirectories
            for url in contents {
                try Task.checkCancellation()
                let name = url.lastPathComponent
                guard !name.hasPrefix(".") else { continue }
                let job = location.parsesLaunchdJobs ? LaunchdDeclaration.readPlist(at: url) : nil
                let declaration = job.flatMap(LaunchdDeclaration.init)
                var evidence = declaration == nil ? [] : job.map { launchdEvidence(in: $0, request: request) } ?? []
                if location.parsesLaunchdJobs {
                    // A valid but unrelated job cannot be attributed from its filename.
                    // An unreadable candidate is a weak resemblance only.
                    if declaration == nil {
                        guard name.hasSuffix(".plist"), !identityEvidence(for: name, request: request).isEmpty,
                              Self.isOrdinaryProgram(url.path) else { continue }
                        evidence = [.init(kind: .nameResemblance,
                            description: "The filename resembles this application, but the launchd declaration could not be read.",
                            weight: .weak, origin: .fileName)]
                        issues.append("A matching launchd declaration could not be read safely.")
                    } else if evidence.isEmpty { continue }
                } else if evidence.isEmpty { evidence = identityEvidence(for: name, request: request) }
                if !evidence.isEmpty {
                    if !location.parsesLaunchdJobs {
                        evidence += containedReferenceEvidence(at: url, request: request, established: evidence)
                    }
                    evidence += signatureEvidence(url, category: location.category)
                    record(url, category: location.category,
                           evidence: complete(evidence, at: location, request: request),
                           component: declaration?.label ?? component(for: name, request: request),
                           declaration: declaration)
                    // A job is judged by what it runs, so what it runs is part of the finding:
                    // the daemon plist can be deleted and still leave the helper installed.
                    if let job, declaration != nil, evidence.contains(where: { $0.isAffirmative && $0.origin == .propertyList }) {
                        for helper in helperReferences(in: job, request: request) {
                            record(helper.url, category: helper.category,
                                   evidence: helper.evidence + signatureEvidence(helper.url, category: helper.category),
                                   component: helper.component)
                        }
                    }
                    continue
                }
                // A component no name could match may still be signed as one of the app's own.
                // Only a signed *identifier* creates a finding here — never a Team ID, which
                // names the vendor and would sweep in every other app the vendor ships.
                if location.category.isBackgroundComponent, job == nil, signatureBudget > 0 {
                    let signed = signatureEvidence(url, category: location.category)
                    if SigningOwnership.establishesOwnership(signed) {
                        record(url, category: location.category,
                               evidence: complete(signed, at: location, request: request),
                               component: component(for: name, request: request))
                        continue
                    }
                }
                // A folder no name could match may still hold a copy of the application's own
                // binaries. Only folders carrying one of its tokens are opened, which is what
                // keeps this from becoming a walk of every application's private data.
                // A vendor folder is not itself the finding: its children are examined below,
                // which is the granularity that matters — "Google" holds every Google
                // application's data, and only the copy inside it belongs to this one.
                if let recogniser = recognisesCopies, !isOwnVendorFolder(name, request),
                   carriesVendorToken(name, request), let match = recogniser.match(at: url) {
                    var evidence: [Evidence] = [.init(
                        kind: .sameBuild, description: UninstallEvidenceKind.copyDescription(match),
                        weight: .strong, origin: .binaryAnalysis)]
                    evidence += containedReferenceEvidence(at: url, request: request, established: evidence)
                    record(url, category: location.category,
                           evidence: complete(evidence, at: location, request: request))
                    continue
                }
                // An unmatched vendor folder may still hold the app's own directory, but only
                // one carrying this app's own name is opened. A bundle identifier is reverse
                // DNS, so the vendor is almost always in it: "Google" for com.google.Chrome,
                // "Microsoft" for com.microsoft.edgemac. Opening every folder instead would
                // have the inspector reading other applications' private data — and reporting
                // its inability to do so as though the result were missing something.
                guard location.searchesNested, nestedBudget > 0,
                      isOwnVendorFolder(name, request), !isPrivateAppleStore(name),
                      (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
                nestedBudget -= 1
                let children: [URL]
                do {
                    children = try FileManager.default.contentsOfDirectory(
                        at: url, includingPropertiesForKeys: [.isDirectoryKey])
                } catch {
                    if Self.isPermissionDenial(error) { denied.append(url) }
                    continue
                }
                for child in children {
                    try Task.checkCancellation()
                    let childName = child.lastPathComponent
                    guard !childName.hasPrefix(".") else { continue }
                    var evidence = identityEvidence(for: childName, request: request)
                    if evidence.isEmpty, let recogniser = recognisesCopies,
                       let match = recogniser.match(at: child) {
                        evidence = [.init(kind: .sameBuild, description: UninstallEvidenceKind.copyDescription(match),
                                          weight: .strong, origin: .binaryAnalysis)]
                    }
                    guard !evidence.isEmpty else { continue }
                    evidence.append(.init(kind: .vendorFolder,
                                          description: "Found inside “\(name)”, a folder named for this application or its vendor.",
                                          weight: .moderate, origin: .location))
                    evidence += containedReferenceEvidence(at: child, request: request, established: evidence)
                    record(child, category: location.category,
                           evidence: complete(evidence, at: location, request: request),
                           component: component(for: childName, request: request))
                }
            }
        }

        return RelatedFileReport(files: files.sorted(by: Self.ordered), issues: issues,
                                 scannedAt: Date(), deniedLocations: denied)
    }

    // MARK: Evidence

    /// Adds the evidence that describes a match rather than establishing it: where the file
    /// sits, and — when nothing decisive was found — what is missing from the case.
    private func complete(_ evidence: [Evidence], at location: Location, request: Request) -> [Evidence] {
        var completed = evidence
        completed.append(.init(kind: .location,
                               description: "Located in \(Self.displayPath(location.url)), where macOS keeps \(location.category.rawValue.lowercased()).",
                               weight: .moderate, origin: .location))
        if let identifier = request.bundleIdentifier, !identifier.isEmpty,
           !completed.contains(where: { $0.weight == .decisive }) {
            // Two different gaps, and saying which one it is matters: a name in the app's
            // namespace is not the same claim as a name that merely reads like the app.
            let isNamespaced = completed.contains {
                $0.kind == UninstallEvidenceKind.bundleIdentifierNamespace
                    || $0.kind == UninstallEvidenceKind.launchdLabel
            }
            completed.append(.init(
                kind: .noBundleIdentifierMatch,
                description: isNamespaced
                    ? "This is not \(identifier) itself, so it is attributed to the app through its namespace. A component of the same vendor could own it instead."
                    : "Nothing here carries the bundle identifier \(identifier), so ownership is inferred from the name rather than established.",
                weight: .moderate, origin: .fileName, polarity: .context))
        }
        return completed
    }

    /// Confidence comes from the strongest rule that applies; every rule that applies is
    /// recorded, so the reasoning can be read rather than trusted.
    private func identityEvidence(for name: String, request: Request) -> [Evidence] {
        let stem = Self.dataExtensions.contains((name as NSString).pathExtension)
            ? (name as NSString).deletingPathExtension
            : name
        var evidence: [Evidence] = []

        if let identifier = request.bundleIdentifier, !identifier.isEmpty {
            if name == identifier || stem == identifier {
                evidence.append(.init(kind: .bundleIdentifier,
                                      description: "Named for the bundle identifier \(identifier).",
                                      weight: .decisive, origin: .fileName))
            } else if stem.hasPrefix(identifier + ".") {
                let suffix = String(stem.dropFirst(identifier.count + 1))
                // A per-host preference file is the identifier plus a hardware UUID.
                if UUID(uuidString: suffix) != nil {
                    evidence.append(.init(kind: .perHostPreferences,
                                          description: "Per-host preferences for \(identifier).",
                                          weight: .decisive, origin: .fileName))
                } else {
                    evidence.append(.init(kind: .bundleIdentifierNamespace,
                                          description: "Inside the \(identifier) bundle-identifier namespace.",
                                          weight: .strong, origin: .fileName))
                }
            } else if name.contains(identifier) {
                evidence.append(.init(kind: .bundleIdentifierNamespace,
                                      description: "The name contains the bundle identifier \(identifier).",
                                      weight: .strong, origin: .fileName))
            }
        }

        if request.applicationGroups.contains(name) || request.applicationGroups.contains(stem) {
            evidence.append(.init(kind: .applicationGroup,
                                  description: "Declared as an application group in this app's signature.",
                                  weight: .decisive, origin: .signature))
        }

        // An identifier the app ships is its own declaration, not a guess about a namespace.
        if let component = request.components.first(where: {
            $0.identifier == name || $0.identifier == stem || stem.hasPrefix($0.identifier + ".")
        }) {
            evidence.append(.init(kind: .componentIdentifier,
                                  description: "Named for \(component.identifier), \(Self.article(component.kind.rawValue)) this application ships.",
                                  weight: .decisive, origin: .bundleContents))
        }

        if let matched = request.names.first(where: { $0.compare(stem, options: .caseInsensitive) == .orderedSame }) {
            evidence.append(.init(kind: .applicationName,
                                  description: "Named exactly for the application “\(matched)”.",
                                  weight: .strong, origin: .fileName))
        } else if let matched = request.names.first(where: { $0.count >= 4 && stem.count > $0.count
            // Anchored at the start, so "Code Cache" resembles Code but "claude-code" does not.
            && stem.prefix($0.count).compare($0, options: .caseInsensitive) == .orderedSame }) {
            evidence.append(.init(kind: .nameResemblance,
                                  description: "The name begins with “\(matched)”. A shared name is not proof of ownership.",
                                  weight: .moderate, origin: .fileName))
        }

        // The last identifier component alone, such as "Bar" for com.example.Bar.
        if evidence.isEmpty, let tail = request.bundleIdentifier?.split(separator: ".").last.map(String.init),
           tail.count >= 4, stem.compare(tail, options: .caseInsensitive) == .orderedSame {
            evidence.append(.init(kind: .identifierTail,
                                  description: "Matches the last part of the bundle identifier only.",
                                  weight: .moderate, origin: .fileName))
        }

        return evidence
    }

    /// The component identifier a path is filed under, when the name is one the app ships.
    private func component(for name: String, request: Request) -> String? {
        let stem = (name as NSString).deletingPathExtension
        if let component = request.components.first(where: { $0.identifier == name || $0.identifier == stem }) {
            return component.identifier
        }
        if request.applicationGroups.contains(name) || request.applicationGroups.contains(stem) { return stem }
        return nil
    }

    /// Whether a folder matched by name alone holds something named for the application.
    ///
    /// Only the names of its immediate children are read — never their contents — which is
    /// enough to tell `Application Support/Acme` holding `com.acme.app.db` from a folder
    /// that merely reads like the app. Skipped once something decisive is already known,
    /// and never for a sandbox store, which is not opened at all.
    private func containedReferenceEvidence(at url: URL, request: Request, established: [Evidence]) -> [Evidence] {
        guard let identifier = request.bundleIdentifier, !identifier.isEmpty,
              !established.contains(where: { $0.weight == .decisive }),
              (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
              let children = try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
              let referring = children.first(where: { $0.lastPathComponent.contains(identifier) })
        else { return [] }
        return [.init(kind: .containedReference,
                      description: "Contains “\(referring.lastPathComponent)”, which is named for \(identifier).",
                      weight: .strong, origin: .directoryContents)]
    }

    /// A launchd job is judged by what it actually runs, not by its filename.
    private func launchdEvidence(in job: [String: Any], request: Request) -> [Evidence] {
        var evidence: [Evidence] = []
        let bundlePath = request.bundleURL.standardizedFileURL.resolvingSymlinksInPath().path
        if let program = Self.programs(in: job).first(where: { $0.hasPrefix(bundlePath + "/") && Self.isOrdinaryProgram($0) && MachODependencyResolver.contained(URL(fileURLWithPath: $0), in: request.bundleURL) }) {
            evidence.append(.init(kind: .launchdRunsApplication,
                                  description: "Declares \((program as NSString).lastPathComponent) inside this application bundle as its executable; job ownership and runtime are not established.",
                                  weight: .strong, origin: .propertyList))
        }

        if let label = job["Label"] as? String {
            if let identifier = request.bundleIdentifier, !identifier.isEmpty {
                if label == identifier {
                    evidence.append(.init(kind: .bundleIdentifier,
                                          description: "Its launchd label is the app's bundle identifier.",
                                          weight: .decisive, origin: .propertyList))
                } else if label.hasPrefix(identifier + ".") {
                    evidence.append(.init(kind: .launchdLabel,
                                          description: "Its launchd label \(label) is in the app's namespace.",
                                          weight: .strong, origin: .propertyList))
                }
            }
            if request.components.contains(where: { $0.identifier == label }) {
                evidence.append(.init(kind: .componentIdentifier,
                                      description: "Its launchd label \(label) is a component this application ships.",
                                      weight: .decisive, origin: .bundleContents))
            }
        }

        // A string in argv, environment, MachServices or an arbitrary
        // plist key is not a client authorization requirement. Inspect only
        // the specifically named declarations, and describe mentions rather
        // than proving who can actually connect or that a team is required.
        let clients = (job["SMAuthorizedClients"] as? [String] ?? []).prefix(32)
            .filter { $0.utf8.count <= 4096 }
        if let identifier = request.bundleIdentifier, !identifier.isEmpty,
           !evidence.contains(where: { $0.weight == .decisive }),
           Self.mentionsRequirement(clients, prefix: #"\bidentifier\s+"#, value: identifier) {
            evidence.append(.init(kind: .bundleIdentifier,
                                  description: "SMAuthorizedClients mentions this application's signing identifier; the requirement is not evaluated.",
                                  weight: .moderate, origin: .propertyList))
        }
        if let team = request.teamIdentifier, !team.isEmpty, !evidence.isEmpty,
           Self.mentionsRequirement(clients, prefix: #"\bcertificate\s+leaf\s*\[subject\.OU\]\s*=\s*"#, value: team) {
            evidence.append(.init(kind: .teamIdentifierMatch,
                                  description: "SMAuthorizedClients mentions this application's signing team; the requirement is not evaluated.",
                                  weight: .moderate, origin: .propertyList))
        }
        return evidence
    }

    /// The executables a matched launchd job runs from outside the bundle.
    ///
    /// This is the component that survives dragging the app to the Trash: the plist can be
    /// removed and the helper stays installed, or the reverse. The declaration
    /// establishes a reference, not ownership of the referenced file.
    private func helperReferences(in job: [String: Any], request: Request)
        -> [(url: URL, category: RelatedFile.Category, evidence: [Evidence], component: String?)] {
        let bundlePath = request.bundleURL.standardizedFileURL.resolvingSymlinksInPath().path
        let label = job["Label"] as? String
        // The job's attribution does not transfer ownership to the binary:
        // an arbitrary third-party executable may be named by a plist.
        // Independent signature or exact identifier evidence is evaluated separately.
        let weight: EvidenceStrength = .moderate
        var referenced: [(URL, RelatedFile.Category, [Evidence], String?)] = []
        for program in Self.programs(in: job) {
            guard !program.hasPrefix(bundlePath + "/"), program != bundlePath,
                  program.hasPrefix("/"), !Self.isSystemExecutable(program),
                  Self.isOrdinaryProgram(program) else { continue }
            let url = URL(fileURLWithPath: program)
            let named = label.map { "the launchd job \($0)" } ?? "a launchd job"
            let piece = Evidence(kind: .launchdReference,
                                 description: "Declared as the executable of \(named), associated with this application; ownership and runtime are not established by this declaration.",
                                 weight: weight, origin: .propertyList)
            referenced.append((url, Self.componentCategory(for: url, label: label), [piece], label))
        }
        return referenced
    }

    private static func isOrdinaryProgram(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// Where a referenced executable belongs in the summary.
    ///
    /// The updater label is applied only to something already established as the app's own,
    /// and only from the name it was installed under — it refines a finding, it never makes one.
    private static func componentCategory(for url: URL, label: String?) -> RelatedFile.Category {
        if url.path.hasPrefix("/Library/PrivilegedHelperTools/") { return .privilegedHelper }
        let text = (url.lastPathComponent + " " + (label ?? "")).lowercased()
        if ["update", "sparkle", "autoupdate"].contains(where: text.contains) { return .updater }
        return .helperTool
    }

    /// Executables that belong to macOS itself; a job running one says nothing about an app.
    private static func isSystemExecutable(_ path: String) -> Bool {
        ["/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/", "/usr/libexec/", "/System/"]
            .contains { path.hasPrefix($0) }
    }

    // MARK: Reading

    private static func programs(in job: [String: Any]) -> [String] {
        // Program overrides argv[0]; later arguments are never executables.
        // BundleProgram is relative and cannot be resolved from an installed
        // standalone plist without independently knowing its owning bundle.
        LaunchdDeclaration(job)?.absoluteProgram.map { [$0] } ?? []
    }

    /// Bounded textual reference only, never a successful requirement
    /// check. Exact token boundaries prevent prefix/suffix lookalikes.
    private static func mentionsRequirement(_ clients: [String], prefix: String, value: String) -> Bool {
        guard value.utf8.count <= 512,
              value.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || ".-_".unicodeScalars.contains($0) })
        else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: value)
        let pattern = prefix + "(?:\"" + escaped + "\"|" + escaped + #")(?![A-Za-z0-9._-])"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return false }
        return clients.contains { text in
            expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }

    private func file(at url: URL, category: RelatedFile.Category, evidence: [Evidence],
                      component: String?, owner: String?) -> RelatedFile {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey])
        let isDirectory = values?.isDirectory == true
        // Sizing means walking, and walking a sandbox container asks the system for access to
        // whatever private data it holds. The size is not worth that.
        let measurable = isDirectory && !category.holdsPrivateData
        return RelatedFile(
            id: url.standardizedFileURL.path,
            url: url,
            name: url.lastPathComponent,
            category: category,
            evidence: evidence,
            isDirectory: isDirectory,
            bytes: measurable ? size(of: url) : (isDirectory ? nil : values?.fileSize.map(Int64.init)),
            modificationDate: values?.contentModificationDate,
            ownerBundleIdentifier: owner,
            componentIdentifier: component
        )
    }

    /// Logical bytes under a node cap. Returns `nil` rather than a number known to be short.
    private func size(of url: URL) -> Int64? {
        // A protected or truncated walk yields an unknown size rather than a number
        // that is silently too small; "Zero KB" would read as a fact.
        nonisolated(unsafe) var readable = true
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles], errorHandler: { _, _ in readable = false; return true }
        ) else { return nil }
        var total: Int64 = 0
        var remaining = maximumSizeNodes
        for case let child as URL in enumerator {
            guard remaining > 0 else { return nil }
            remaining -= 1
            guard let values = try? child.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]) else {
                readable = false
                continue
            }
            guard values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return readable ? total : nil
    }

    /// Suffixes that are genuinely file extensions on this kind of data.
    ///
    /// A bundle identifier ends in a name component, not an extension: stripping the tail of
    /// `com.example.App.Widget` would misreport it as the app's own identifier.
    private static let dataExtensions: Set<String> = [
        "plist", "savedState", "binarycookies", "sfl", "sfl2", "sfl3", "lockfile", "log",
    ]

    /// Whether a folder's own name belongs to this application's identity.
    ///
    /// Data filed under a vendor name unrelated to the app is not found, and the Uninstall
    /// view says so. That is a better trade than opening every folder on the disk.
    /// Whether a folder's name contains one of the application's own tokens.
    ///
    /// Looser than `isOwnVendorFolder`, which wants the whole name: `GoogleUpdater` carries
    /// "Google" without being it. Used only to decide what is worth opening, never as evidence.
    private func carriesVendorToken(_ name: String, _ request: Request) -> Bool {
        var tokens = request.names
        if let identifier = request.bundleIdentifier {
            tokens += identifier.split(separator: ".").map(String.init)
                // "apple" is excluded deliberately: macOS itself writes `com.apple.*` folders
                // throughout Application Support and Caches, so treating it as a vendor token
                // would have an Apple application opening several hundred unrelated folders.
                .filter { !["com", "org", "net", "io", "co", "app", "www", "apple"].contains($0.lowercased()) }
        }
        return tokens.contains { $0.count >= 4 && name.localizedCaseInsensitiveContains($0) }
    }

    private func isOwnVendorFolder(_ name: String, _ request: Request) -> Bool {
        var tokens = request.names
        if let identifier = request.bundleIdentifier {
            // These identify no vendor and would match folders by accident.
            tokens += identifier.split(separator: ".").map(String.init)
                .filter { !["com", "org", "net", "io", "co", "app", "www"].contains($0.lowercased()) }
        }
        return tokens.contains { $0.count >= 3 && $0.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    /// Whether the system refused for want of permission, rather than the path being absent
    /// or malformed. Only the former is something the reader can act on.
    private static func isPermissionDenial(_ error: Error) -> Bool {
        if let cocoa = error as? CocoaError {
            if cocoa.code == .fileReadNoPermission { return true }
            if let underlying = cocoa.underlyingErrors.first { return isPermissionDenial(underlying) }
        }
        let posix = error as NSError
        return posix.domain == NSPOSIXErrorDomain
            && (posix.code == Int(EPERM) || posix.code == Int(EACCES))
    }

    /// Apple's own private stores, which never hold another application's leftovers.
    ///
    /// Every other folder is opened, so data filed under any vendor name is still found.
    /// These are skipped because reaching into contacts, call history, browsing history or
    /// HomeKit to look for a third-party app's files would be both fruitless and a real
    /// intrusion, and the system records each attempt against whoever made it.
    static let privateAppleStores: Set<String> = [
        "addressbook", "callhistorydb", "callhistorytransactions", "clouddocs",
        "com.apple.tcc", "differentialprivacy", "facetime", "fileprovider",
        "knowledge", "com.apple.sharedfilelist", "com.apple.homekit", "com.apple.homed",
        "homekit", "familycircle", "familycircled", "com.apple.safari.safebrowsing",
        "cloudkit", "com.apple.containermanagerd", "com.apple.ap.adprivacyd",
        "suggestions", "personalization portrait", "biome", "assistant",
    ]

    private func isPrivateAppleStore(_ name: String) -> Bool {
        Self.privateAppleStores.contains(name.lowercased())
    }

    /// The skipped stores grouped for display, so the claim can be checked rather than
    /// taken on trust.
    static let privateAppleStoreSummary: [(kind: String, folders: [String])] = [
        ("Contacts", ["AddressBook"]),
        ("Call history", ["CallHistoryDB", "CallHistoryTransactions"]),
        ("Browsing history", ["com.apple.Safari.SafeBrowsing"]),
        ("Home and family", ["com.apple.HomeKit", "com.apple.homed", "FamilyCircle", "familycircled"]),
        ("FaceTime", ["FaceTime"]),
        ("Learned behaviour", ["Knowledge", "Biome", "Suggestions", "Personalization Portrait", "Assistant"]),
        ("iCloud and privacy services", ["CloudDocs", "CloudKit", "FileProvider",
                                         "DifferentialPrivacy", "com.apple.ap.adprivacyd"]),
        ("System bookkeeping", ["com.apple.TCC", "com.apple.sharedfilelist",
                                "com.apple.containermanagerd"]),
    ]

    /// A path as a reader recognises it, with their home folder written as `~`.
    static func displayPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private static func article(_ noun: String) -> String {
        "aeiouAEIOU".contains(noun.first ?? "x") ? "an \(noun)" : "a \(noun)"
    }

    private static func ordered(_ lhs: RelatedFile, _ rhs: RelatedFile) -> Bool {
        if lhs.confidence != rhs.confidence { return lhs.confidence < rhs.confidence }
        if lhs.category != rhs.category { return lhs.category.rawValue < rhs.category.rawValue }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
}
