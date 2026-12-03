import Foundation
import Security

/// Reads the entitlements of an application and everything it ships, and turns them into
/// capabilities a person can read.
///
/// Four choices shape it.
///
/// **It reads components, not applications.** An application's entitlements are not one answer.
/// The main executable, each XPC service, each extension and each helper is separately signed
/// and separately entitled, and the interesting cases are exactly the ones where they differ:
/// the sandboxed app with an unsandboxed helper, the extension that can listen for connections
/// when the app cannot. Every value carries the component it came from.
///
/// **It does not verify.** Verification hashes every sealed file, which is the right price for
/// "does this signature hold" and the wrong one for "what is this helper entitled to do", asked
/// once per component. Nothing here claims a signature is valid; an unverified entitlement is a
/// declaration, and it is reported as one.
///
/// **It never runs `codesign`.** The entitlements come from `SecCodeCopySigningInformation`,
/// which returns a dictionary. Parsing the localized text a command-line tool prints would make
/// the feature depend on wording Apple is free to change, in a language that may not be English.
///
/// **It keeps what it does not understand.** A key with no catalog entry is reported with its
/// raw value and marked unknown. Apple adds entitlements every year, and the alternative — an
/// inspector that silently drops what it has not been taught — is wrong in precisely the cases
/// a reader most needs it to be right.
struct EntitlementsAnalyzer: Sendable {
    struct Options: Sendable {
        /// A ceiling on components, so an application shipping hundreds of plug-ins cannot turn
        /// one inspection into an unbounded walk.
        var maximumComponents = 120
        /// How deep to look for code inside code. A framework carries XPC services, and those
        /// carry entitlements of their own.
        var maximumDepth = 3

        init(maximumComponents: Int = 120, maximumDepth: Int = 3) {
            self.maximumComponents = maximumComponents
            self.maximumDepth = maximumDepth
        }
    }

    private let source: any EntitlementsSource
    private let options: Options

    init(source: any EntitlementsSource = SignatureEntitlementsSource(), options: Options = Options()) {
        self.source = source
        self.options = options
    }

    // MARK: - Inspection

    /// - Parameters:
    ///   - url: the application, framework, plug-in or executable to read.
    ///   - signature: the main bundle's signature where the caller already has it, so selecting
    ///     an application does not read the same entitlements twice.
    ///   - now: injected so a report is reproducible in a test.
    func inspect(at url: URL, signature: CodeSignature? = nil, now: Date = Date()) throws -> EntitlementsInspection {
        try Task.checkCancellation()
        // Safari and the other cryptex applications are links into a sealed volume, and a
        // bundle-relative path only means anything once the root is the real one.
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: root.path) else { throw CocoaError(.fileNoSuchFile) }

        var issues: [String] = []
        let metadata = try? BundleMetadata.read(at: root)
        let found = components(of: root, metadata: metadata)
        var components: [EntitlementsComponent] = []

        var readings: [(candidate: Candidate, reading: EntitlementsReading)] = []
        for candidate in found.components {
            try Task.checkCancellation()
            readings.append((candidate, source.read(at: candidate.url)))
        }

        for (candidate, reading) in deduplicated(readings) {
            // The interpretation travels inside the determination: interpreting a list we do
            // not have would produce an empty one, which is the answer we are careful not to
            // invent. `map` keeps the confidence and the absence exactly as they were.
            let entitlements = reading.entitlements.map { interpret($0, component: candidate.path) }
            components.append(EntitlementsComponent(
                path: candidate.path, name: candidate.name, kind: candidate.kind,
                determination: entitlements,
                rawEntitlements: reading.rawEntitlements,
                hardenedRuntime: reading.hardenedRuntime,
                teamIdentifier: reading.teamIdentifier,
                issue: reading.issue))
            if let issue = reading.issue {
                issues.append("\(candidate.path == "." ? candidate.name : candidate.path): \(issue)")
            }
        }

        let signatureTeam = signature?.teamID ?? components.first?.teamIdentifier
        let relationships = self.relationships(across: components)
        let observations = self.observations(components: components, relationships: relationships,
                                             signatureTeam: signatureTeam, distribution: signature?.distribution)
        if found.truncated {
            issues.append("The component scan reached its ceiling of \(options.maximumComponents), so the counts are partial.")
        }

        return EntitlementsInspection(
            url: root,
            name: metadata?.displayName ?? metadata?.name ?? root.deletingPathExtension().lastPathComponent,
            bundleIdentifier: metadata?.identifier,
            version: metadata?.version,
            signatureTeamIdentifier: signatureTeam,
            hardenedRuntime: components.first { $0.isMain }?.hardenedRuntime ?? .unknown,
            components: components,
            relationships: relationships,
            observations: observations,
            issues: issues,
            nonCodeComponents: found.nonCode,
            truncated: found.truncated,
            inspectedAt: now)
    }

    // MARK: - Components

    private struct Candidate {
        let url: URL
        let path: String
        let name: String
        let kind: EntitlementsComponent.Kind
    }

    /// The application itself, then every separately signed thing it ships.
    ///
    /// `NestedCodeScanner` already knows where macOS puts nested code and is used rather than
    /// reimplemented, so the Entitlements and Code Signature inspectors can never disagree about
    /// what an application contains. The recursion here is the one thing added: a framework
    /// carries XPC services, and those carry entitlements that belong to nobody else.
    ///
    /// Components that bear no code are left out, and counted instead. Entitlements are sealed
    /// into a code signature, so "what is this entitled to do?" is not a question a directory of
    /// images can answer — and running the inspection on one produced a row saying *unsigned*,
    /// which is true of the directory and misleading about the application. The question is
    /// scoped to its subject before it is asked rather than answered and then explained away.
    private func components(of root: URL, metadata: BundleMetadata?)
        -> (components: [Candidate], nonCode: [String], truncated: Bool) {
        let isBundle = root.pathExtension.isEmpty == false
            && (try? root.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        guard isBundle else {
            // A bare executable is one component and has nothing inside it.
            return ([Candidate(url: root, path: ".", name: root.lastPathComponent, kind: .mainExecutable)],
                    [], false)
        }

        var result = [Candidate(url: root, path: ".",
                                name: metadata?.displayName ?? metadata?.name ?? root.lastPathComponent,
                                kind: .mainApplication)]
        var seen: Set<String> = ["."]
        var nonCode: [String] = []
        var truncated = false

        func walk(bundle: URL, prefix: String, executable: String?, depth: Int) {
            guard depth < options.maximumDepth, result.count < options.maximumComponents else {
                if result.count >= options.maximumComponents { truncated = true }
                return
            }
            let main = executable.map { bundle.appending(path: "Contents/MacOS/\($0)") }
            let scan = NestedCodeScanner.scan(bundle: bundle, mainExecutable: main,
                                              limit: options.maximumComponents - result.count)
            if scan.truncated { truncated = true }
            for component in scan.components {
                guard result.count < options.maximumComponents else { truncated = true; return }
                // A bundle's main executable is not a second component: the bundle's signature
                // *is* that executable's signature, and counting both would double every
                // entitlement and turn every App Group into a relationship shared between an
                // application and itself. `mainExecutable` is still handed to the scanner so the
                // file is recognised and skipped rather than picked up again as a loose tool.
                guard component.type != .mainExecutable else { continue }
                let path = prefix.isEmpty ? component.path : "\(prefix)/\(component.path)"
                guard seen.insert(path).inserted else { continue }
                // Established to hold no executable — not merely unread. An unknown answer keeps
                // the component in scope, because dropping something on a guess is the worse
                // failure of the two.
                guard component.bearsCode != .no else {
                    nonCode.append(path)
                    continue
                }
                result.append(Candidate(url: component.url, path: path,
                                        name: component.url.lastPathComponent,
                                        kind: .init(component.type)))
                // Only bundles hold more code. A tool or a library is a leaf.
                switch component.type {
                case .framework, .helperApplication, .xpcService, .appExtension, .plugin, .loginItem:
                    let nested = try? BundleMetadata.read(at: component.url)
                    walk(bundle: component.url, prefix: path, executable: nested?.executable, depth: depth + 1)
                case .mainExecutable, .library, .tool, .other:
                    break
                }
            }
        }

        walk(bundle: root, prefix: "", executable: metadata?.executable, depth: 0)
        return (result, nonCode, truncated)
    }

    /// Drops the executables that are their enclosing bundle under another name.
    ///
    /// A bundle's signature *is* the signature of the executable inside it, so counting both
    /// doubles every entitlement and turns each App Group into a relationship an application
    /// shares with itself. The obvious test — match the name in `CFBundleExecutable` — is not
    /// reliable: applications ship in the wild whose declared executable name is not the name of
    /// the file on disk. So the test is the seal. Two paths whose code directory hash is the
    /// same byte for byte are the same signed code, whatever they are called, and that is a fact
    /// read from the signature rather than a guess about naming.
    private func deduplicated(_ readings: [(candidate: Candidate, reading: EntitlementsReading)])
        -> [(candidate: Candidate, reading: EntitlementsReading)] {
        let bundles = readings.filter { $0.candidate.kind.isBundle }
        return readings.filter { entry in
            guard !entry.candidate.kind.isBundle, let hash = entry.reading.cdHash else { return true }
            // Only the bundle this file actually sits inside counts. Two copies of one framework
            // in different places are two shipped things and stay two components.
            return !bundles.contains { bundle in
                entry.candidate.path.hasPrefix(bundle.candidate.path + "/") && bundle.reading.cdHash == hash
            }
        }
    }

    // MARK: - Interpretation

    /// One component's entitlements, each turned into what this build can say about it.
    ///
    /// Sorted by category and then by name, so the same application always reads the same way
    /// and two reports can be compared line by line.
    private func interpret(_ entitlements: [Entitlement], component: String) -> [InspectedEntitlement] {
        entitlements.map { entitlement in
            Self.interpret(key: entitlement.key, value: entitlement.value, component: component)
        }
        .sorted {
            $0.category == $1.category
                ? $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
                : $0.category < $1.category
        }
    }

    /// One entitlement, interpreted. Static so a test can reach it without a bundle on disk.
    static func interpret(key: String, value: PlistValue, component: String) -> InspectedEntitlement {
        let definition = EntitlementCatalog.definition(for: key)
        let classification = EntitlementCatalog.classification(of: key)
        let state = EntitlementState(value)
        let values = strings(in: value)
        // A value of the wrong shape is reported rather than read as a false. An App Group
        // entitlement that arrived as a string is not "no groups"; it is something unexpected,
        // and saying so is the only honest answer.
        var mismatch: String?
        if let definition, !definition.valueKind.accepts(value) {
            mismatch = "Expected \(definition.valueKind.rawValue.lowercased()), found \(value.typeName.lowercased())."
        }
        if case .unknown(let type) = value {
            mismatch = "The value is of a type this build does not read (\(type)). It is shown as it arrived."
        }

        let evidence = EntitlementEvidence(
            source: .codeSignature, component: component, key: key,
            value: Self.evidenceValue(value),
            detail: "Read from the entitlements sealed into the code signature.")

        return InspectedEntitlement(
            component: component,
            key: key,
            value: value,
            state: state,
            displayName: definition?.displayName ?? EntitlementCatalog.inferredName(of: key),
            category: definition?.category ?? EntitlementCatalog.inferredCategory(of: key),
            meaning: definition?.meaning,
            securityContext: definition?.securityContext,
            classification: classification,
            // A key with no entry is not assumed to be harmless, and not assumed to be
            // anything else either. Apple's private namespace is the one exception: those are
            // capabilities the rest of us cannot sign for, which is worth a reader's attention.
            securityRelevant: definition?.securityRelevant ?? (classification == .appleRestricted),
            values: values,
            valueMismatch: mismatch,
            documentation: definition?.documentation,
            evidence: evidence)
    }

    /// The strings a value names, at the depth they are worth naming.
    ///
    /// Arrays of strings become the list; a lone string becomes a list of one; a dictionary
    /// becomes `key: value` lines, which is how scripting targets and DriverKit matching
    /// dictionaries read. Anything else names nothing, and the raw value is shown instead.
    private static func strings(in value: PlistValue) -> [String] {
        switch value {
        case .string(let text): [text]
        case .array(let values): values.compactMap {
            switch $0 {
            case .string(let text): text
            case .number(let number): number
            default: nil
            }
        }
        case .dictionary(let values): values.keys.sorted().map { "\($0): \(values[$0]!.display)" }
        case .boolean, .number, .date, .data, .unknown: []
        }
    }

    /// The value as evidence: short enough to sit on one line, complete enough to check.
    private static func evidenceValue(_ value: PlistValue) -> String {
        let display = value.display
        return display.count <= 200 ? display : String(display.prefix(200)) + "…"
    }

    // MARK: - Relationships

    /// The identifiers components share, and what sharing each one means.
    ///
    /// This is the part the rest of App Anatomy uses. An App Group entitlement naming
    /// `group.com.example.shared` is proof — not resemblance — that
    /// `~/Library/Group Containers/group.com.example.shared` belongs to this application, which
    /// is the difference between the Uninstall inspector reporting a confirmed relationship and
    /// reporting a guess.
    private func relationships(across components: [EntitlementsComponent]) -> [EntitlementRelationship] {
        var result: [EntitlementRelationship] = []

        func gather(_ kind: EntitlementRelationship.Kind, key: String,
                    identifiers: (EntitlementsComponent) -> [String]) {
            var order: [String] = []
            var members: [String: [String]] = [:]
            for component in components {
                for identifier in identifiers(component) where !identifier.isEmpty {
                    if members[identifier] == nil { order.append(identifier) }
                    if !(members[identifier] ?? []).contains(component.path) {
                        members[identifier, default: []].append(component.path)
                    }
                }
            }
            for identifier in order {
                let paths = members[identifier] ?? []
                result.append(EntitlementRelationship(
                    kind: kind, identifier: identifier, members: paths, entitlementKey: key,
                    evidence: EntitlementEvidence(
                        source: .codeSignature,
                        component: paths.first ?? ".",
                        key: key, value: identifier,
                        detail: paths.count == 1
                            ? "Named in the entitlements of \(paths[0] == "." ? "the application itself" : paths[0])."
                            : "Named in the entitlements of \(paths.count) components: \(paths.map { $0 == "." ? "the application itself" : $0 }.joined(separator: ", ")).")))
            }
        }

        gather(.applicationGroup, key: EntitlementCatalog.applicationGroupsKey) {
            $0.strings(EntitlementCatalog.applicationGroupsKey)
        }
        gather(.keychainGroup, key: EntitlementCatalog.keychainGroupsKey) {
            $0.strings(EntitlementCatalog.keychainGroupsKey)
        }
        gather(.iCloudContainer, key: EntitlementCatalog.iCloudContainersKey) {
            $0.strings(EntitlementCatalog.iCloudContainersKey) + $0.strings(EntitlementCatalog.ubiquityContainersKey)
        }
        gather(.teamPrefix, key: EntitlementCatalog.teamIdentifierKey) { component in
            let identifiers = component.identifiers(signatureTeam: nil)
            return [identifiers.teamIdentifier ?? identifiers.teamPrefix].compactMap { $0 }
        }

        // The identifier namespace is what ties `ABCDE12345.com.example.helper` to
        // `ABCDE12345.com.example.app`: same team, and a bundle identifier inside the
        // application's own. Only the application's namespace is claimed, never a guess at
        // some shared ancestor of two unrelated identifiers.
        if let main = components.first(where: \.isMain) ?? components.first,
           let namespace = main.identifiers(signatureTeam: nil).bundleIdentifier {
            let members = components.filter { component in
                guard let identifier = component.identifiers(signatureTeam: nil).bundleIdentifier else { return false }
                return identifier == namespace || identifier.hasPrefix(namespace + ".")
            }.map(\.path)
            if members.count > 1 {
                result.append(EntitlementRelationship(
                    kind: .identifierNamespace, identifier: namespace, members: members,
                    entitlementKey: EntitlementCatalog.applicationIdentifierKeys[0],
                    evidence: EntitlementEvidence(
                        source: .codeSignature, component: main.path,
                        key: EntitlementCatalog.applicationIdentifierKeys[0], value: namespace,
                        detail: "\(members.count) components were provisioned with application identifiers inside \(namespace).")))
            }
        }

        return result
    }

    /// Component paths as a phrase, with the application itself named rather than shown as ".".
    ///
    /// Long lists are cut off with a count. Twelve paths in one sentence is not evidence a
    /// reader can use, and the per-component rows carry the full list anyway.
    private static func list(_ paths: [String], limit: Int = 4) -> String {
        let names = paths.map { $0 == "." ? "the application itself" : $0 }
        guard names.count > limit else { return names.joined(separator: ", ") }
        return names.prefix(limit).joined(separator: ", ") + " and \(names.count - limit) more"
    }

    // MARK: - Observations

    /// The statements worth making about what was found, each with its reason.
    ///
    /// Everything here is a fact with the evidence beside it. Nothing is a finding, nothing is
    /// scored, and the wording of each one has to stay true for an application that carries the
    /// capability entirely legitimately — which, for every capability in this list, most of them
    /// do.
    private func observations(components: [EntitlementsComponent],
                              relationships: [EntitlementRelationship],
                              signatureTeam: String?,
                              distribution: CodeSignature.Distribution?) -> [EntitlementObservation] {
        var result: [EntitlementObservation] = []
        guard let main = components.first(where: \.isMain) ?? components.first else { return result }

        // MARK: Sandbox
        switch main.state(of: EntitlementCatalog.sandboxKey) {
        case .enabled:
            result.append(.init(.confirmed, "App Sandbox is enabled",
                                "\(EntitlementCatalog.sandboxKey) is true in the signed entitlements.",
                                component: main.path, category: .sandbox))
        case .notPresent, .disabled:
            result.append(.init(.information, "App Sandbox is not enabled",
                                "The signed entitlements do not set \(EntitlementCatalog.sandboxKey). This is ordinary outside the Mac App Store and is not a fault.",
                                component: main.path, category: .sandbox))
        case .present, .configured, .unknown:
            result.append(.init(.information, "App Sandbox could not be established",
                                "\(EntitlementCatalog.sandboxKey) is present with a value this build could not read as a Boolean.",
                                component: main.path, category: .sandbox))
        }

        // A sandboxed application that ships unsandboxed code is the case component-level
        // reading exists for. Said as a count and a list, never as a warning.
        if main.state(of: EntitlementCatalog.sandboxKey) == .enabled {
            let unsandboxed = components.filter {
                !$0.isMain && $0.determination.value?.isEmpty == false
                    && !$0.state(of: EntitlementCatalog.sandboxKey).isRequested
                    && !$0.state(of: EntitlementCatalog.inheritKey).isRequested
            }
            if !unsandboxed.isEmpty {
                result.append(.init(.notable,
                                    "\(unsandboxed.count) component\(unsandboxed.count == 1 ? "" : "s") ship\(unsandboxed.count == 1 ? "s" : "") entitlements without the sandbox",
                                    "\(unsandboxed.map(\.path).joined(separator: ", ")). The application is sandboxed; these are separately signed and are not.",
                                    category: .sandbox))
            }
        }

        // MARK: Hardened Runtime exceptions
        //
        // One observation per exception, naming every component that asks for it. An
        // application with eight helpers that all allow JIT is one fact about the application,
        // and eight identical paragraphs would bury the one exception only the updater asks for.
        for key in EntitlementCatalog.hardenedRuntimeKeys {
            let carriers = components.filter { $0.state(of: key).isRequested }
            guard !carriers.isEmpty else { continue }
            let definition = EntitlementCatalog.definition(for: key)
            let name = definition?.displayName ?? EntitlementCatalog.inferredName(of: key)
            result.append(.init(.notable, "\(name) is enabled",
                                ["\(key) is true in \(Self.list(carriers.map(\.path))).",
                                 definition?.meaning, definition?.securityContext]
                                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " "),
                                component: carriers.count == 1 ? carriers[0].path : nil,
                                category: .hardenedRuntime))
        }
        let relaxedWithoutRuntime = components.filter {
            $0.wasRead && $0.hardenedRuntime == .no
                && !$0.hardenedRuntimeProfile.requested.isEmpty
        }
        if !relaxedWithoutRuntime.isEmpty {
            result.append(.init(.information, "Runtime exceptions without the Hardened Runtime",
                                "\(Self.list(relaxedWithoutRuntime.map(\.path))) carr\(relaxedWithoutRuntime.count == 1 ? "ies" : "y") runtime exception entitlements without CS_RUNTIME set, so they relax restrictions that were not applied.",
                                component: relaxedWithoutRuntime.count == 1 ? relaxedWithoutRuntime[0].path : nil,
                                category: .hardenedRuntime))
        }

        // MARK: Debug entitlement
        let debuggable = components.filter(\.allowsDebuggerAttachment)
        if !debuggable.isEmpty {
            let distributed = distribution == .notarized || distribution == .appStore
            result.append(.init(.notable,
                                distributed ? "Debug entitlement in a distribution-signed build"
                                            : "Debug entitlement is enabled",
                                "get-task-allow is true in \(Self.list(debuggable.map(\.path))). "
                                    + (distributed
                                       ? "The code is distributed as \(distribution == .appStore ? "a Mac App Store build" : "notarized software"). Ordinary in development builds; worth noticing in one that shipped."
                                       : "Other processes may attach to it. Ordinary in a development build."),
                                component: debuggable.count == 1 ? debuggable[0].path : nil,
                                category: .developerTools))
        }

        // MARK: Automation
        if main.state(of: EntitlementCatalog.appleEventsKey).isRequested {
            result.append(.init(.information, "Apple Events automation capability is present",
                                "\(EntitlementCatalog.appleEventsKey) is set. The application may ask to control other applications. This is a capability, not a permission: macOS still asks the person the first time.",
                                component: main.path, category: .automation))
        }
        let exceptions = components.flatMap { component in
            component.strings(EntitlementCatalog.appleEventsExceptionKey).map { (component.path, $0) }
        }
        if !exceptions.isEmpty {
            result.append(.init(.notable, "Apple Events exception names \(exceptions.count) target\(exceptions.count == 1 ? "" : "s")",
                                exceptions.map { "\($0.1)" }.joined(separator: ", ") + ". A sandbox exception naming what this code may control.",
                                category: .automation))
        }

        // MARK: Temporary exceptions
        let temporary = components.flatMap { component in
            component.entitlements.filter {
                $0.key.hasPrefix(EntitlementCatalog.temporaryExceptionPrefix) && $0.state.isRequested
            }
        }
        if !temporary.isEmpty {
            result.append(.init(.notable,
                                "\(temporary.count) temporary sandbox exception\(temporary.count == 1 ? "" : "s") present",
                                temporary.map(\.key).joined(separator: ", ") + ". A temporary exception widens the sandbox beyond the ordinary entitlements. Apple asks developers to justify these, and many are justified.",
                                category: .sandbox))
        }

        // MARK: Shared containers and secrets
        for relationship in relationships where relationship.isShared {
            let names = relationship.members.map { $0 == "." ? "the application itself" : $0 }
            switch relationship.kind {
            case .applicationGroup:
                result.append(.init(.confirmed, "Application group shared by \(relationship.members.count) components",
                                    "\(relationship.identifier) is named by \(names.joined(separator: ", ")). \(relationship.kind.meaning)",
                                    category: .appGroups))
            case .keychainGroup:
                result.append(.init(.notable, "Keychain access group shared by \(relationship.members.count) components",
                                    "\(relationship.identifier) is named by \(names.joined(separator: ", ")). \(relationship.kind.meaning)",
                                    category: .keychain))
            case .iCloudContainer, .teamPrefix, .identifierNamespace:
                break
            }
        }
        let groups = relationships.filter { $0.kind == .applicationGroup }
        if !groups.isEmpty {
            result.append(.init(.information,
                                "Application uses \(groups.count) app group\(groups.count == 1 ? "" : "s")",
                                groups.map(\.identifier).joined(separator: ", ") + ". Each one names a container under ~/Library/Group Containers.",
                                category: .appGroups))
        }

        // MARK: System capabilities
        let capabilities = main.systemCapabilities
        if capabilities.endpointSecurity.isRequested {
            result.append(.init(.notable, "Endpoint Security client entitlement is present",
                                "\(EntitlementCatalog.endpointSecurityKey) is set. Apple grants this individually. It allows access to the Endpoint Security APIs when the system authorises it, and is not evidence that the application uses them.",
                                component: main.path, category: .systemExtensions))
        }
        let extensions = components.filter { $0.systemCapabilities.networkExtension.isRequested }
        if !extensions.isEmpty {
            let types = Array(Set(extensions.flatMap { $0.systemCapabilities.networkExtensionTypes })).sorted()
            result.append(.init(.information, "Network Extension is configured",
                                "\(Self.list(extensions.map(\.path))) "
                                    + (types.isEmpty
                                       ? "carr\(extensions.count == 1 ? "ies" : "y") \(EntitlementCatalog.networkExtensionKey) and name\(extensions.count == 1 ? "s" : "") no provider type."
                                       : "name provider types: \(types.joined(separator: ", ")). A provider only runs once the person approves its configuration."),
                                component: extensions.count == 1 ? extensions[0].path : nil,
                                category: .systemExtensions))
        }
        if capabilities.systemExtensionInstall.isRequested {
            result.append(.init(.information, "The application may install system extensions",
                                "\(EntitlementCatalog.systemExtensionKey) is set. Installing one still asks the person for approval.",
                                component: main.path, category: .systemExtensions))
        }
        if capabilities.driverKit.isRequested {
            result.append(.init(.notable, "DriverKit entitlements are present",
                                ([capabilities.driverKitFamilies.joined(separator: ", ")]
                                    .filter { !$0.isEmpty } + ["The code is provisioned to run a driver in user space."])
                                    .joined(separator: ". "),
                                component: main.path, category: .systemExtensions))
        }

        // MARK: Identifiers
        let identifiers = main.identifiers(signatureTeam: signatureTeam)
        if identifiers.teamIdentifiersDiffer {
            result.append(.init(.notable, "Team identifier differs between signature and entitlement",
                                "The signature names \(identifiers.signatureTeamIdentifier ?? "an unknown team") and the entitlements name \(identifiers.teamIdentifier ?? identifiers.teamPrefix ?? "another"). Provisioning and signing are separate steps; this states the difference and not what it means.",
                                component: main.path, category: .distribution))
        }

        // MARK: Keys with no entry
        let unknown = components.flatMap(\.unknownEntitlements)
        let restricted = unknown.filter { $0.classification == .appleRestricted }
        if !restricted.isEmpty {
            let keys = Set(restricted.map(\.key)).sorted()
            result.append(.init(.notable,
                                "\(keys.count) entitlement\(keys.count == 1 ? "" : "s") in Apple's private namespace",
                                keys.joined(separator: ", ") + ". Only Apple can sign code carrying these. They are shown with their raw values.",
                                category: .other))
        }
        let unrecognised = unknown.filter { $0.classification != .appleRestricted }
        if !unrecognised.isEmpty {
            let keys = Set(unrecognised.map(\.key)).sorted()
            result.append(.init(.information,
                                "\(keys.count) entitlement\(keys.count == 1 ? "" : "s") this build has no entry for",
                                keys.joined(separator: ", ") + ". Shown with their raw values rather than dropped, so a capability added after this build is still visible."))
        }

        // MARK: Values that were not the shape they should be
        let mismatched = components.flatMap { $0.entitlements.filter { $0.valueMismatch != nil } }
        if !mismatched.isEmpty {
            result.append(.init(.information,
                                "\(mismatched.count) entitlement value\(mismatched.count == 1 ? "" : "s") of an unexpected type",
                                mismatched.map { "\($0.key): \($0.valueMismatch ?? "")" }.joined(separator: " ")))
        }

        // MARK: What could not be read
        let unreadable = components.filter {
            $0.couldNotBeRead
        }
        if !unreadable.isEmpty {
            result.append(.init(.information,
                                "\(unreadable.count) component\(unreadable.count == 1 ? "" : "s") could not be read",
                                unreadable.map { "\($0.path) (\($0.determination.absence?.reason.rawValue.lowercased() ?? "not read"))" }.joined(separator: ", ")
                                    + ". Nothing is claimed about their entitlements in either direction."))
        }

        return result
    }
}

// MARK: - Where entitlements come from

/// What one read of a component's signature produced.
struct EntitlementsReading: Sendable, Equatable {
    /// The answer to "what entitlements does this component's signature carry?" — a list where
    /// one could be read, including the empty list, and a reason where none could.
    var entitlements: Determination<[Entitlement]>
    /// The entitlement dictionary as XML, for a reader who wants the bytes.
    var rawEntitlements: String?
    /// From the signing flags, not from an entitlement.
    var hardenedRuntime: EvidenceState = .unknown
    var teamIdentifier: String?
    /// The seal over this code. Two paths with the same one are the same signed thing.
    var cdHash: Data?
    var issue: String?
}

/// Answers "what is this piece of code entitled to do?".
///
/// Injectable because the interesting cases cannot be built in a test otherwise. A test cannot
/// mint a signed bundle, and the interpretation is exactly the part that has to behave when a
/// value is an array, a dictionary, absent, false, or of a type nobody expected.
protocol EntitlementsSource: Sendable {
    func read(at url: URL) -> EntitlementsReading
}

/// Reads them out of the code signature, without verifying it.
///
/// One call to `SecCodeCopySigningInformation` answers three questions at once — the
/// entitlements, the signing flags and the team — so the runtime state of each component comes
/// for free rather than for a second pass over the same signature.
struct SignatureEntitlementsSource: EntitlementsSource {
    func read(at url: URL) -> EntitlementsReading {
        var code: SecStaticCode?
        let creation = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard creation == errSecSuccess, let code else {
            return EntitlementsReading(entitlements: .absent(absence(creation, at: url)),
                                       issue: CodeSignatureAnalyzer.message(creation))
        }
        var dictionary: CFDictionary?
        let status = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dictionary)
        guard status == errSecSuccess, let info = dictionary as? [String: Any] else {
            return EntitlementsReading(entitlements: .absent(absence(status, at: url)),
                                       issue: CodeSignatureAnalyzer.message(status))
        }
        // No signing identifier means nothing was signed. Entitlements are carried *inside* a
        // signature, so there is nowhere for them to be — which is a different answer from
        // signed code that carries none, and is deliberately not written as an empty list.
        guard info[kSecCodeInfoIdentifier as String] as? String != nil else {
            return EntitlementsReading(entitlements: .absent(Self.unsigned))
        }

        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value
        let runtime: EvidenceState = flags.map {
            $0 & SecCodeSignatureFlags.runtime.rawValue != 0 ? .yes : .no
        } ?? .unknown
        let team = info[kSecCodeInfoTeamIdentifier as String] as? String
        let cdHash = info[kSecCodeInfoUnique as String] as? Data

        guard let raw = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] else {
            // The blob is there and the dictionary is not: the entitlements demonstrably exist
            // and this build does not decode that form. The gap is ours, and saying so is more
            // use to a reader than calling it a platform limit — and far more use than "none".
            if info[kSecCodeInfoEntitlements as String] != nil {
                return EntitlementsReading(
                    entitlements: .absent(.notImplemented(
                        because: "The signature carries an entitlements blob that this build does not decode.")),
                    hardenedRuntime: runtime, teamIdentifier: team, cdHash: cdHash,
                    issue: "Entitlements are present in a format this inspector cannot read.")
            }
            // Signed, read, and carrying none. A complete answer, and an empty one.
            return EntitlementsReading(entitlements: .known([], Self.confidence(for: url)),
                                       hardenedRuntime: runtime, teamIdentifier: team, cdHash: cdHash)
        }

        let values = raw.mapValues(PlistValue.parse)
        let entitlements = values.keys.sorted().map { Entitlement(key: $0, value: values[$0]!) }
        let xml = (try? PropertyListSerialization.data(fromPropertyList: raw, format: .xml, options: 0))
            .flatMap { String(data: $0, encoding: .utf8) }
        // An empty dictionary is the same complete answer as no dictionary at all: read, and
        // there are none. Nothing here distinguishes them, because nothing should.
        return EntitlementsReading(entitlements: .known(entitlements, Self.confidence(for: url)),
                                   rawEntitlements: xml, hardenedRuntime: runtime,
                                   teamIdentifier: team, cdHash: cdHash)
    }

    /// Derived, never asserted: the reading itself is the evidence, and it is decisive.
    private static func confidence(for url: URL) -> Confidence {
        .observed("Read from the code signature with SecCodeCopySigningInformation.",
                  by: .entitlements, kind: .systemReport, value: url.lastPathComponent,
                  origin: .signature)
    }

    /// No signature means no place for entitlements to be, which is not the same as carrying
    /// none. The old model said this in a comment; now the type says it.
    private static let unsigned = Absence.notApplicable(
        because: "No signature is present, and entitlements are carried inside one. That is not the same as carrying none.")

    /// What a failure means, kept apart from what it does not mean.
    ///
    /// A file this process has no rights to open is reported as access restricted and never as
    /// "no entitlements" — the difference between "we looked and there are none" and "we were
    /// not allowed to look" is the whole point of §69.
    private func absence(_ status: OSStatus, at url: URL) -> Absence {
        switch status {
        case errSecCSUnsigned:
            return Self.unsigned
        case errSecCSSignatureNotVerifiable:
            // No remediation: this is not a permission the reader can grant. A button here would
            // be a button that cannot help.
            return .accessRestricted(
                because: "The signature could not be examined with the rights this inspector has.")
        case errSecCSBadObjectFormat:
            // The old model called this "unsupported" alongside the two below. It is a different
            // statement: this file is not code of a kind that carries a signature at all.
            return .notApplicable(
                because: "This file is not code in a form that carries a signature, so there are no entitlements to ask about.")
        case errSecCSSignatureUnsupported, errSecCSNotSupported:
            return .unavailable(
                because: "The system does not read entitlements from code in this form.")
        default:
            let manager = FileManager.default
            if manager.fileExists(atPath: url.path), !manager.isReadableFile(atPath: url.path) {
                return .accessRestricted(because: "The file could not be opened for reading.")
            }
            return .unreadable(
                because: "The signature could not be read: \(CodeSignatureAnalyzer.message(status) ?? "no reason was reported").")
        }
    }
}
