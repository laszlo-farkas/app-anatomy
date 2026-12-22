import Foundation

/// Runs the inspectors and assembles one application model out of what they find.
///
/// Two ways in. `assemble` takes results somebody else already has — which is what the app
/// does, because every pane has already paid for its own inspection and paying again would be
/// both slow and a different answer. `inspect` runs the whole set itself, which is what the
/// command-line tool and the tests need.
///
/// Neither of them stops at the first failure. An application whose signature cannot be read
/// still has a bundle structure, a dependency graph and a set of declarations, and a reader who
/// came for those should get them. Each stage records how it went, and the graph says which
/// parts of the answer are missing rather than quietly being short.
struct ApplicationAnatomyEngine: Sendable {
    /// What the inspectors produced. Everything is optional: the assembly is incremental by
    /// design, and a stage that has not run yet and a stage that failed are different states
    /// the graph reports differently.
    struct Inputs: Sendable {
        var bundle: BundleAnatomy?
        var bundleFailure: String?
        var machO: MachOBundleAnalysis?
        var machOFailure: String?
        var signature: CodeSignatureAnatomy?
        var signatureFailure: String?
        var entitlements: EntitlementsInspection?
        var entitlementsFailure: String?
        var privacy: PrivacyInspection?
        var privacyFailure: String?
        var uninstall: UninstallReport?
        var uninstallFailure: String?
        var processes: ProcessSnapshot?
        var network: NetworkSnapshot?
        /// Names for the observed addresses, where a session has resolved any. Kept apart from
        /// the snapshot because a name is a later, weaker fact than the socket it describes.
        var hostnames: [String: HostnameResolution] = [:]
        var openFiles: OpenFileSnapshot?
        /// What each process has mapped. Optional like the rest: a caller that has not read it
        /// contributes no mapping relationships, which is different from contributing none.
        var memoryMappings: MemoryMappingSnapshot?

        init() {}
    }

    var url: URL

    init(url: URL) { self.url = url }

    // MARK: Assembly

    /// Builds the graph from results already in hand.
    ///
    /// Order matters, and not for correctness. The bundle inspection runs first because it
    /// establishes the root and the richest description of every component; everything after it
    /// resolves onto entities that already have names, paths and identifiers, so a stub the
    /// Mach-O analyzer emits for a framework lands on the framework rather than creating a
    /// second one that later has to be reconciled.
    func assemble(_ inputs: Inputs, downloadedRoot: URL? = nil, originalMetadata: Bool = false) -> ApplicationAnatomy {
        var builder = ApplicationAnatomyBuilder(application: identity(from: inputs))

        if let bundle = inputs.bundle {
            var facts = BundleAnatomyContributor(bundle, inspectionRoot: downloadedRoot).facts()
            if downloadedRoot != nil && !originalMetadata {
                facts.state = .partial
                facts.issues.append("File bytes and structure are inspected; original executable modes, resource forks and extended attributes are not yet restored.")
            }
            builder.add(facts)
        } else if let failure = inputs.bundleFailure {
            builder.add(.failed(.bundle, failure))
        } else {
            builder.expect(.bundle)
        }

        if let machO = inputs.machO {
            builder.add(MachOAnatomyContributor(machO, applicationPath: url.canonicalPath).facts())
        } else if let failure = inputs.machOFailure {
            builder.add(.failed(.machO, failure))
        } else {
            builder.expect(.machO)
        }

        if let signature = inputs.signature {
            builder.refine(signingIdentity: signature.signer?.displayName,
                           teamIdentifier: signature.teamIdentifier,
                           bundleIdentifier: signature.bundleIdentifier,
                           version: signature.bundleVersion)
            var facts = CodeSignatureAnatomyContributor(signature, applicationPath: url.canonicalPath).facts()
            if downloadedRoot != nil {
                if facts.state == .complete { facts.state = .partial }
                if !originalMetadata { facts.issues.append("Verified extracted bundle bytes, not a verdict about the original container or installation result.") }
                facts.issues.append("Local code and resource verification only; online trust, revocation and Gatekeeper are not checked.")
            }
            builder.add(facts)
        } else if let failure = inputs.signatureFailure {
            builder.add(.failed(.codeSignature, failure))
        } else if downloadedRoot != nil {
            builder.add(.init(analyzer: .codeSignature, state: .unavailable,
                              issues: ["Original archive signing metadata is not fully reconstructed. No signature validity verdict."]))
        } else {
            builder.expect(.codeSignature)
        }

        if let entitlements = inputs.entitlements {
            builder.add(EntitlementsAnatomyContributor(entitlements, applicationURL: url).facts())
        } else if let failure = inputs.entitlementsFailure {
            builder.add(.failed(.entitlements, failure))
        } else if downloadedRoot != nil {
            builder.add(.init(analyzer: .entitlements, state: .unavailable,
                              issues: ["Signature metadata is not yet available for this staged copy."]))
        } else {
            builder.expect(.entitlements)
        }

        if let privacy = inputs.privacy {
            var facts = PrivacyAnatomyContributor(privacy, applicationURL: url).facts()
            if downloadedRoot != nil {
                facts.state = .partial
                facts.issues.append(inputs.signature == nil ? "Only declarations and privacy manifests are inspected; grant decisions, capabilities and live activity are unavailable." : "Declarations, signing capabilities and privacy manifests are inspected; actual grant decisions and live activity are unavailable.")
            }
            builder.add(facts)
        } else if let failure = inputs.privacyFailure {
            builder.add(.failed(.privacy, failure))
        } else {
            builder.expect(.privacy)
        }

        if let uninstall = inputs.uninstall {
            builder.add(UninstallAnatomyContributor(uninstall, applicationURL: url).facts())
        } else if let failure = inputs.uninstallFailure {
            builder.add(.failed(.uninstall, failure))
        } else if downloadedRoot != nil {
            builder.add(.init(analyzer: .uninstall, state: .unavailable,
                              issues: ["Installed application data is not inspected for a download."]))
        } else {
            builder.expect(.uninstall)
        }

        if let processes = inputs.processes {
            builder.add(RuntimeAnatomyContributor(processes: processes,
                                                  network: inputs.network ?? .empty,
                                                  hostnames: inputs.hostnames,
                                                  openFiles: inputs.openFiles ?? .empty,
                                                  memoryMappings: inputs.memoryMappings ?? .empty,
                                                  applicationURL: url).facts())
        } else {
            builder.expect(.runtime, state: .unavailable)
        }

        return builder.build()
    }

    private func identity(from inputs: Inputs) -> AnatomyApplicationIdentity {
        AnatomyApplicationIdentity(
            name: inputs.bundle?.identity.preferredName ?? url.lastPathComponent,
            bundleIdentifier: inputs.bundle?.identity.bundleIdentifier,
            version: inputs.bundle?.identity.version,
            build: inputs.bundle?.identity.build,
            path: url.canonicalPath,
            bytes: inputs.bundle?.totalBytes,
            signingIdentity: inputs.bundle?.identity.signingIdentifier,
            teamIdentifier: inputs.bundle?.identity.teamIdentifier)
    }

    /// Reuse the installed-app contributors against a verified, privately
    /// staged bundle, never consult its installed twin, live state or an
    /// executable path outside the staged application. Incomplete metadata
    /// stays unavailable instead of creating a signature or entitlement claim.
    /// The caller must keep the staged tree alive throughout this operation.
    struct DownloadedSnapshot: Sendable {
        let anatomy: ApplicationAnatomy
        let signature: CodeSignatureAnatomy?
        let signatureFailure: String?
        let report: AnatomyReport
        let entitlements: EntitlementsInspection?
        let privacy: PrivacyInspection?
        let bundle: BundleAnatomy?
        let propertyList: BundlePropertyList?
    }

    func inspectDownloadedBundle(originalMetadata: Bool = false, expandedMetadata: Bool = false) async throws -> ApplicationAnatomy {
        try await inspectDownloadedSnapshot(originalMetadata: originalMetadata, expandedMetadata: expandedMetadata).anatomy
    }

    func inspectDownloadedSnapshot(originalMetadata: Bool = false, expandedMetadata: Bool = false) async throws -> DownloadedSnapshot {
        try Task.checkCancellation()
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        let report = try AnatomyEngine().inspect(at: root)
        var inputs = Inputs()
        var analyzer = BundleAnalyzer()
        analyzer.inspectionRoot = root
        inputs.bundle = await analyzer.analyze(report: report)
        try Task.checkCancellation()

        // Follow only the declared main executable found by the bundle's own
        // physical inventory; a malicious plist cannot introduce a host path.
        let binaries = report.root.components.filter { !$0.architectures.isEmpty &&
            MachODependencyResolver.contained($0.url, in: root) }
        let preferred = inputs.bundle?.mainExecutable?.url
        if let entry = binaries.first(where: { $0.url == preferred })?.url ?? binaries.first?.url {
            do {
                inputs.machO = try MachOBundleAnalyzer().analyze(entry: entry, components: binaries,
                                                                inspectionRoot: root)
            } catch is CancellationError { throw CancellationError() }
            catch { inputs.machOFailure = error.localizedDescription }
        } else { inputs.machOFailure = "No Mach-O binary was found in the downloaded bundle." }

        if originalMetadata || expandedMetadata {
            do {
                let plan = try ContainedBundleTreeValidator.plan(at: root)
                try ContainedBundleTreeValidator.validateSignatureInputs(at: root, plan: plan)
                var signatureAnalyzer = CodeSignatureAnalyzer()
                signatureAnalyzer.inspectionRoot = root
                let signature = try signatureAnalyzer.analyze(at: root)
                // An expanded package isn't the original filesystem. Only
                // a locally verified root can establish meaningful signature
                // evidence for the extracted bytes; failure isn't a verdict
                // about the original installer or its intended payload.
                if expandedMetadata && !originalMetadata && signature.status != .valid {
                    throw DownloadedSignatureFailure.unverifiedExpandedCopy
                }
                let nested = try signatureAnalyzer.nestedCode(of: root, teamIdentifier: signature.teamIdentifier)
                inputs.signature = signatureAnalyzer.merging(signature, nested: nested.components, nonCode: nested.nonCode, issue: nested.issue)
                inputs.entitlements = try EntitlementsAnalyzer().inspect(at: root)
            } catch is CancellationError { throw CancellationError() }
            catch {
                if inputs.signature == nil { inputs.signatureFailure = "Scoped signature inspection unavailable: " + error.localizedDescription }
                inputs.entitlementsFailure = "Scoped entitlement inspection unavailable: " + error.localizedDescription
            }
        }

        var options = PrivacyInspector.Options()
        options.readsCapabilities = inputs.signature != nil
        do {
            inputs.privacy = try PrivacyInspector(permissions: DownloadedPrivacyPermissionProvider(), options: options).inspect(at: root)
        } catch is CancellationError { throw CancellationError() }
        catch { inputs.privacyFailure = error.localizedDescription }
        try Task.checkCancellation()
        return DownloadedSnapshot(
            anatomy: ApplicationAnatomyEngine(url: root).assemble(inputs, downloadedRoot: root, originalMetadata: originalMetadata),
            signature: inputs.signature, signatureFailure: inputs.signatureFailure, report: report, entitlements: inputs.entitlements, privacy: inputs.privacy,
            bundle: inputs.bundle, propertyList: try? BundlePropertyList.read(at: root))
    }

    private enum DownloadedSignatureFailure: LocalizedError {
        case unverifiedExpandedCopy
        var errorDescription: String? {
            "The extracted copy did not pass local root signature verification. This is not a verdict about the original installer or installation result."
        }
    }

    // MARK: Full inspection

    /// Runs every static inspector and assembles the result.
    ///
    /// Used where nothing has been inspected yet — the command-line tool, and the tests. The
    /// app does not take this path: its panes have already produced these results and it
    /// assembles from those instead.
    ///
    /// - Parameter includeRuntime: whether to sample the processes running from this bundle.
    ///   Off by default, because a graph built for a report should describe the application
    ///   rather than the minute it was built in.
    func inspect(includeRuntime: Bool = false) async throws -> ApplicationAnatomy {
        var inputs = Inputs()

        let report: AnatomyReport?
        do {
            report = try AnatomyEngine().inspect(at: url)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            report = nil
            inputs.bundleFailure = error.localizedDescription
        }

        // The signature first, because the bundle analysis reads it for each component's team
        // and the entitlements and privacy inspections both take it as context.
        var summary: CodeSignature?
        do {
            let analyzer = CodeSignatureAnalyzer()
            var anatomy = try analyzer.analyze(at: url)
            let nested = try analyzer.nestedCode(of: url, teamIdentifier: anatomy.teamIdentifier)
            anatomy = analyzer.merging(anatomy, nested: nested.components, nonCode: nested.nonCode, issue: nested.issue)
            inputs.signature = anatomy
            summary = try? SecurityInspector().inspect(at: url)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            inputs.signatureFailure = error.localizedDescription
        }

        if let report {
            inputs.bundle = await BundleAnalyzer().analyze(report: report, signature: summary)
        }

        if let executable = report?.metadata?.executable {
            let entry = url.appendingPathComponent("Contents/MacOS/\(executable)")
            do {
                inputs.machO = try MachOBundleAnalyzer().analyze(
                    entry: entry, components: report?.root.components ?? [])
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                inputs.machOFailure = error.localizedDescription
            }
        } else {
            inputs.machOFailure = "The bundle names no executable, so there is no binary to start from."
        }

        do {
            inputs.entitlements = try EntitlementsAnalyzer().inspect(at: url, signature: summary)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            inputs.entitlementsFailure = error.localizedDescription
        }

        do {
            inputs.privacy = try PrivacyInspector().inspect(at: url, signature: summary)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            inputs.privacyFailure = error.localizedDescription
        }

        if includeRuntime {
            // Sampling is best-effort: a process table this tool may not fully read is a
            // smaller answer, not a failed one, and the static graph stands without it.
            // The full identity, so a component running from outside the bundle — a privileged
            // helper, a login item launchd keeps alive — can be recognised by what it is signed
            // as rather than missed for not being inside the folder.
            let identity = ApplicationIdentity(
                bundleURL: url,
                bundleIdentifier: report?.metadata?.identifier ?? inputs.signature?.bundleIdentifier,
                names: [report?.metadata?.displayName, report?.metadata?.name,
                        report?.metadata?.executable, url.deletingPathExtension().lastPathComponent]
                    .compactMap { $0 },
                teamIdentifier: inputs.signature?.teamIdentifier
            ).readingComponentsFromBundle()
            let processes = (try? ProcessInspector().snapshot(for: identity,
                                                              executableName: report?.metadata?.executable))
                ?? .empty
            inputs.processes = processes
            inputs.network = try? NetworkInspector().snapshot(for: processes.processes)
            inputs.openFiles = try? OpenFileInspector().snapshot(for: processes.processes, bundleURL: url)
            inputs.memoryMappings = try? MemoryMappingInspector().snapshot(for: processes.processes,
                                                                          bundleURL: url)
        }

        return assemble(inputs)
    }
}
