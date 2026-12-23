import Foundation

/// Reads everything an application says about the private data it may reach, and separates it
/// into what it declares, what it can technically do, what it has been allowed, and what has
/// been seen.
///
/// Three choices shape the whole thing.
///
/// It reads the application *and everything it ships*. A privacy declaration inside an embedded
/// analytics SDK is a fact about that SDK, and an inspector that folded it into the application's
/// own declarations would be making an accusation the evidence does not support. Every
/// declaration, capability and manifest carries the component it came from.
///
/// It reads entitlements without verifying signatures. Verification hashes every sealed file;
/// asked once per embedded framework it would cost a minute for an answer the privacy feature
/// does not need. An unverified entitlement is a declaration, and it is reported as one.
///
/// It refuses to guess at permissions. Nothing here reads a TCC database, and nothing infers a
/// granted permission from a declaration, an entitlement or a linked framework. Where the answer
/// cannot be established, the answer is Unknown — see `SystemPrivacyPermissionProvider` for why
/// that is the true answer on macOS rather than a missing feature.
struct PrivacyInspector: Sendable {
    struct Options: Sendable {
        /// A ceiling on components, so an application shipping hundreds of plug-ins cannot turn
        /// one inspection into an unbounded walk.
        var maximumComponents = 120
        /// How deep to look for bundles inside bundles. Frameworks carry XPC services, and those
        /// carry privacy metadata of their own.
        var maximumDepth = 4
        /// Whether to read entitlements. The capability layer needs them; a caller that only
        /// wants declarations can skip the Security.framework work.
        var readsCapabilities = true
    }

    private let permissions: any PrivacyPermissionProviding
    private let activities: any PrivacyActivityProviding
    private let entitlements: any PrivacyCapabilitySource
    private let options: Options

    init(permissions: any PrivacyPermissionProviding = SystemPrivacyPermissionProvider(),
         activities: any PrivacyActivityProviding = UnmonitoredPrivacyActivityProvider(),
         entitlements: any PrivacyCapabilitySource = SignatureCapabilitySource(),
         options: Options = Options()) {
        self.permissions = permissions
        self.activities = activities
        self.entitlements = entitlements
        self.options = options
    }

    // MARK: - Inspection

    /// - Parameters:
    ///   - url: the application, framework or plug-in to read.
    ///   - signature: the main bundle's signature where the caller already has it, so selecting an
    ///     application does not read the same entitlements twice.
    ///   - now: injected so a report is reproducible in a test.
    func inspect(at url: URL, signature: CodeSignature? = nil, now: Date = Date()) throws -> PrivacyInspection {
        try Task.checkCancellation()
        // Symlinks are resolved here rather than walked around: Safari and the other cryptex
        // applications are links into a sealed volume, and a bundle-relative path only means
        // anything once the root is the real one.
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        let values = try root.resourceValues(forKeys: [.isDirectoryKey])
        guard values.isDirectory == true else { throw CocoaError(.fileReadUnsupportedScheme) }

        var issues: [String] = []
        let found = components(of: root)
        var declarationInventoryComplete = found.coverageComplete
        var components: [PrivacyComponent] = []
        var declarations: [PrivacyDeclaration] = []
        var capabilities: [PrivacyCapability] = []
        var facts: [PrivacyFact] = []
        var manifests: [PrivacyManifest] = []
        var evidence: [PrivacyEvidence] = []

        for candidate in found.bundles {
            try Task.checkCancellation()
            let metadata = try? BundleMetadata.read(at: candidate.url)
            if metadata == nil { declarationInventoryComplete = false }
            if candidate.path == ".", metadata == nil {
                issues.append("Info.plist could not be read, so no declaration could be established.")
            }
            let name = candidate.path == "."
                ? (metadata?.displayName ?? metadata?.name ?? root.deletingPathExtension().lastPathComponent)
                : candidate.url.lastPathComponent
            components.append(PrivacyComponent(path: candidate.path, name: name, kind: candidate.kind,
                                               bundleIdentifier: metadata?.identifier))

            if let metadata {
                let plist = infoPlistPath(of: candidate, root: root)
                declarations += self.declarations(from: metadata, component: candidate.path, plist: plist)
                facts += bonjourFacts(from: metadata, component: candidate.path, plist: plist)
            }

            if options.readsCapabilities {
                // The caller usually already has the main bundle's signature; reading it again
                // would be the same answer at the same price, twice per selection.
                let carried = candidate.path == "." && signature != nil
                    ? signature!.entitlements
                    : entitlements.entitlements(at: candidate.url)
                let read = self.capabilities(from: carried, component: candidate.path)
                capabilities += read.capabilities
                facts += read.facts
            }

            if let manifest = manifest(in: candidate, root: root, issues: &issues) {
                manifests.append(manifest)
            }
        }

        evidence += declarations.map(\.evidence)
        evidence += capabilities.map(\.evidence)
        evidence += facts.map(\.evidence)
        evidence += manifests.flatMap(manifestEvidence)

        let summaries = categorySummaries(declarations: declarations, capabilities: capabilities,
                                          facts: facts, bundleIdentifier: components.first?.bundleIdentifier,
                                          now: now)
        let aggregate = aggregate(manifests: manifests, components: components)
        let metadata = try? BundleMetadata.read(at: root)

        return PrivacyInspection(
            url: root,
            name: metadata?.displayName ?? metadata?.name ?? root.deletingPathExtension().lastPathComponent,
            bundleIdentifier: metadata?.identifier,
            version: metadata?.version,
            categories: summaries,
            components: components,
            manifests: manifests,
            aggregate: aggregate,
            observations: observations(categories: summaries, manifests: manifests,
                                       aggregate: aggregate, declarations: declarations,
                                       capabilities: capabilities, components: components),
            evidence: evidence,
            issues: issues,
            truncated: found.truncated,
            inspectedAt: now, declarationInventoryComplete: declarationInventoryComplete)
    }

    // MARK: - Components

    private struct Candidate {
        let url: URL
        let path: String
        let kind: PrivacyComponent.Kind
    }

    /// Where a bundle keeps the bundles it ships. Both layouts are walked, because a framework
    /// puts its own nested code under `Versions/A` and an application does not.
    private static let nestedLocations = [
        "Contents/Frameworks", "Contents/XPCServices", "Contents/PlugIns", "Contents/Extensions",
        "Contents/Library/LoginItems", "Contents/Library/LaunchServices", "Contents/Library/QuickLook",
        "Contents/Library/Spotlight", "Contents/Library/Automator", "Contents/Helpers",
        "Contents/Resources", "Contents/Library/SystemExtensions",
        "Frameworks", "XPCServices", "PlugIns", "Resources",
        "Versions/A/Frameworks", "Versions/A/XPCServices", "Versions/A/Resources"
    ]

    /// Every bundle inside the application that could carry privacy metadata, the application
    /// itself first.
    ///
    /// Only bundles are collected. A loose executable in `Contents/MacOS` has no Info.plist and no
    /// privacy manifest of its own, so walking to it would cost time for nothing.
    private func components(of root: URL) -> (bundles: [Candidate], truncated: Bool, coverageComplete: Bool) {
        var result = [Candidate(url: root, path: ".", kind: .mainApplication)]
        var seen: Set<String> = ["."]
        var truncated = false
        var coverageComplete = true
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"

        func relative(_ url: URL) -> String? {
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { return nil }
            return String(path.dropFirst(prefix.count))
        }

        func walk(_ bundle: URL, depth: Int) {
            guard depth < options.maximumDepth else { coverageComplete = false; return }
            for location in Self.nestedLocations {
                guard result.count < options.maximumComponents else { truncated = true; coverageComplete = false; return }
                let directory = bundle.appendingPathComponent(location)
                let entries: [URL]
                do {
                    entries = try FileManager.default.contentsOfDirectory(
                        at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                        options: [.skipsHiddenFiles])
                } catch CocoaError.fileReadNoSuchFile { continue }
                catch CocoaError.fileNoSuchFile { continue }
                catch { coverageComplete = false; continue }
                for entry in entries.sorted(by: {
                    $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                }) {
                    guard result.count < options.maximumComponents else { truncated = true; coverageComplete = false; return }
                    guard let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
                        coverageComplete = false; continue
                    }
                    // `Versions/Current` and a framework's top-level symlinks point at code that
                    // is already counted under its real path.
                    guard values.isSymbolicLink != true, values.isDirectory == true else { continue }
                    guard let kind = kind(of: entry, in: location) else { continue }
                    guard let path = relative(entry), seen.insert(path).inserted else { continue }
                    result.append(Candidate(url: entry, path: path, kind: kind))
                    walk(entry, depth: depth + 1)
                }
            }
        }

        walk(root, depth: 0)
        return (result, truncated, coverageComplete)
    }

    private func kind(of url: URL, in location: String) -> PrivacyComponent.Kind? {
        switch url.pathExtension.lowercased() {
        case "framework": .framework
        case "appex": .appExtension
        case "xpc": .xpcService
        case "app": location.hasSuffix("LoginItems") ? .loginItem : .helperApplication
        case "bundle", "plugin", "qlgenerator", "mdimporter", "prefpane", "saver", "action", "systemextension":
            .plugin
        default: nil
        }
    }

    /// The Info.plist a declaration was read from, bundle-relative, for the evidence to name.
    private func infoPlistPath(of candidate: Candidate, root: URL) -> String {
        guard let location = BundleMetadata.location(at: candidate.url) else {
            return candidate.path == "." ? "Contents/Info.plist" : "\(candidate.path)/Contents/Info.plist"
        }
        let prefix = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        let path = location.path
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    // MARK: - Declarations

    private func declarations(from metadata: BundleMetadata, component: String,
                              plist: String) -> [PrivacyDeclaration] {
        metadata.privacyDeclarations.map { raw in
            let definition = PrivacyCatalog.definition(for: raw.key)
            return PrivacyDeclaration(
                category: definition?.category ?? .other,
                key: raw.key,
                usageDescription: raw.explanation,
                // An unrecognised key keeps its own name. Apple adds privacy metadata every
                // year, and dropping what this build has not been taught would quietly hide it.
                displayName: definition?.displayName ?? raw.key,
                variant: definition?.variant,
                availability: definition?.availability ?? .unknown,
                deprecated: definition?.deprecated ?? false,
                replacementKey: definition?.replacementKey,
                isKnown: definition != nil,
                component: component,
                evidence: PrivacyEvidence(
                    kind: .declaration, source: .infoPlist, location: plist, key: raw.key,
                    value: raw.explanation.isEmpty ? nil : raw.explanation,
                    detail: raw.explanation.isEmpty
                        ? "\(raw.key) is present with an empty usage description."
                        : "\(raw.key) is present in \(plist)."))
        }
    }

    private func bonjourFacts(from metadata: BundleMetadata, component: String,
                              plist: String) -> [PrivacyFact] {
        guard !metadata.bonjourServices.isEmpty else { return [] }
        return [PrivacyFact(
            category: .localNetwork, label: "Bonjour Services", values: metadata.bonjourServices,
            component: component,
            evidence: PrivacyEvidence(
                kind: .declaration, source: .infoPlist, location: plist, key: "NSBonjourServices",
                value: metadata.bonjourServices.joined(separator: ", "),
                detail: "The bundle declares \(metadata.bonjourServices.count) Bonjour service type\(metadata.bonjourServices.count == 1 ? "" : "s") it may browse for."))]
    }

    // MARK: - Capabilities

    private func capabilities(from entitlements: [Entitlement],
                              component: String) -> (capabilities: [PrivacyCapability], facts: [PrivacyFact]) {
        var capabilities: [PrivacyCapability] = []
        var facts: [PrivacyFact] = []
        let location = component == "." ? "Code signature" : "\(component) code signature"

        for entitlement in entitlements {
            // An entitlement set to false is a capability that was explicitly not taken.
            if case .boolean(false) = entitlement.value { continue }
            let values = list(entitlement.value)

            if let definition = PrivacyCatalog.capability(for: entitlement.key) {
                capabilities.append(PrivacyCapability(
                    category: definition.category, key: definition.key,
                    displayName: definition.displayName, meaning: definition.meaning,
                    values: values, component: component,
                    evidence: PrivacyEvidence(
                        kind: .capability, source: .codeSignature, location: location,
                        key: definition.key, value: entitlement.value.display,
                        detail: definition.meaning)))

                if definition.key == "com.apple.security.temporary-exception.apple-events", !values.isEmpty {
                    facts.append(PrivacyFact(
                        category: .automation, label: "Automation Targets",
                        values: values.map { identifier in
                            PrivacyCatalog.automationTarget(identifier).map { "\($0) · \(identifier)" } ?? identifier
                        },
                        component: component,
                        evidence: PrivacyEvidence(
                            kind: .capability, source: .codeSignature, location: location,
                            key: definition.key, value: values.joined(separator: ", "),
                            detail: "The sandbox exception names the applications this code may send Apple Events to.")))
                }
                continue
            }

            // Apple's private pre-grant entitlements name the services they cover. Only Apple can
            // sign them, and they are how a system app reaches a microphone without ever asking.
            guard PrivacyCatalog.preGrantEntitlementKeys.contains(entitlement.key) else { continue }
            var byCategory: [PrivacyCategory: [String]] = [:]
            for service in values {
                guard let category = PrivacyCatalog.category(forService: service) else { continue }
                byCategory[category, default: []].append(service)
            }
            for (category, services) in byCategory.sorted(by: { $0.key < $1.key }) {
                capabilities.append(PrivacyCapability(
                    category: category, key: entitlement.key,
                    displayName: "Pre-granted · \(services.map(PrivacyCatalog.serviceName).joined(separator: ", "))",
                    meaning: """
                        An Apple-private entitlement naming this service. Code signed by Apple with \
                        it does not have to ask. It is still a capability: it says what the code may \
                        reach, not that it has.
                        """,
                    values: services, component: component,
                    evidence: PrivacyEvidence(
                        kind: .capability, source: .codeSignature, location: location,
                        key: entitlement.key, value: services.joined(separator: ", "),
                        detail: "\(entitlement.key) names \(services.joined(separator: ", ")).")))
            }
        }
        return (capabilities, facts)
    }

    /// The strings inside an entitlement value, for the keys whose value is a list of names.
    private func list(_ value: PlistValue) -> [String] {
        switch value {
        case .array(let values): values.compactMap { if case .string(let text) = $0 { text } else { nil } }
        case .string(let text): [text]
        default: []
        }
    }

    // MARK: - Manifests

    private func manifest(in candidate: Candidate, root: URL, issues: inout [String]) -> PrivacyManifest? {
        for relative in PrivacyManifestParser.searchPaths {
            let file = candidate.url.appendingPathComponent(relative)
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let path = candidate.path == "." ? relative : "\(candidate.path)/\(relative)"
            do {
                return try PrivacyManifestParser.read(at: file, path: path, component: candidate.path,
                                                      kind: candidate.kind)
            } catch {
                issues.append("\(path): \(error.localizedDescription)")
                return nil
            }
        }
        return nil
    }

    private func manifestEvidence(_ manifest: PrivacyManifest) -> [PrivacyEvidence] {
        var result = [PrivacyEvidence(
            kind: .manifest, source: .privacyManifest, location: manifest.path, key: nil, value: nil,
            detail: "A privacy manifest is present.")]
        if let tracking = manifest.tracking {
            result.append(PrivacyEvidence(
                kind: .manifest, source: .privacyManifest, location: manifest.path,
                key: "NSPrivacyTracking", value: tracking ? "true" : "false",
                detail: tracking
                    ? "The manifest declares that this component tracks. That is a declaration, not an observation."
                    : "The manifest declares that this component does not track."))
        }
        if !manifest.trackingDomains.isEmpty {
            result.append(PrivacyEvidence(
                kind: .manifest, source: .privacyManifest, location: manifest.path,
                key: "NSPrivacyTrackingDomains", value: manifest.trackingDomains.joined(separator: ", "),
                detail: "\(manifest.trackingDomains.count) tracking domain\(manifest.trackingDomains.count == 1 ? " is" : "s are") declared."))
        }
        if !manifest.collectedDataTypes.isEmpty {
            result.append(PrivacyEvidence(
                kind: .manifest, source: .privacyManifest, location: manifest.path,
                key: "NSPrivacyCollectedDataTypes",
                value: manifest.collectedDataTypes.map(\.displayName).joined(separator: ", "),
                detail: "\(manifest.collectedDataTypes.count) collected data type\(manifest.collectedDataTypes.count == 1 ? " is" : "s are") declared."))
        }
        if !manifest.requiredReasonAPIs.isEmpty {
            result.append(PrivacyEvidence(
                kind: .manifest, source: .privacyManifest, location: manifest.path,
                key: "NSPrivacyAccessedAPITypes",
                value: manifest.requiredReasonAPIs.map(\.displayName).joined(separator: ", "),
                detail: "\(manifest.requiredReasonAPIs.count) required-reason API categor\(manifest.requiredReasonAPIs.count == 1 ? "y is" : "ies are") declared."))
        }
        return result
    }

    private func aggregate(manifests: [PrivacyManifest],
                           components: [PrivacyComponent]) -> PrivacyManifestAggregate {
        func name(_ path: String) -> String {
            components.first { $0.path == path }?.name ?? path
        }
        var domains: [String: [String]] = [:]
        var dataTypes: [String: [String]] = [:]
        var apis: [String: [String]] = [:]
        var tracking: [String] = []

        for manifest in manifests {
            let declaredBy = name(manifest.component)
            if manifest.tracking == true { tracking.append(declaredBy) }
            for domain in manifest.trackingDomains where !(domains[domain] ?? []).contains(declaredBy) {
                domains[domain, default: []].append(declaredBy)
            }
            for type in manifest.collectedDataTypes where !(dataTypes[type.displayName] ?? []).contains(declaredBy) {
                dataTypes[type.displayName, default: []].append(declaredBy)
            }
            for api in manifest.requiredReasonAPIs where !(apis[api.displayName] ?? []).contains(declaredBy) {
                apis[api.displayName, default: []].append(declaredBy)
            }
        }
        let withManifest = Set(manifests.map(\.component))
        return PrivacyManifestAggregate(
            manifestCount: manifests.count,
            componentsWithoutManifest: components.filter { !withManifest.contains($0.path) }.map(\.name),
            trackingDeclaredBy: tracking, trackingDomains: domains,
            collectedDataTypes: dataTypes, requiredReasonAPIs: apis)
    }

    // MARK: - Categories

    private func categorySummaries(declarations: [PrivacyDeclaration], capabilities: [PrivacyCapability],
                                   facts: [PrivacyFact], bundleIdentifier: String?,
                                   now: Date) -> [PrivacyCategorySummary] {
        PrivacyCategory.allCases.map { category in
            let own = declarations.filter { $0.category == category }
            let declaredKeys = Set(own.map(\.key))
            return PrivacyCategorySummary(
                category: category,
                declarations: own,
                capabilities: capabilities.filter { $0.category == category },
                permission: permissions.permission(for: category, bundleIdentifier: bundleIdentifier, now: now),
                activity: activities.activity(for: category, bundleIdentifier: bundleIdentifier),
                facts: facts.filter { $0.category == category },
                // Every named part of the area is listed, declared or not: "Always: Not Declared"
                // is the answer somebody came for, and an empty list would read as "unknown".
                variants: PrivacyCatalog.variants(of: category).map {
                    PrivacyCategorySummary.Variant(name: $0.variant ?? $0.displayName, key: $0.key,
                                                   declared: declaredKeys.contains($0.key),
                                                   deprecated: $0.deprecated)
                })
        }
    }

    // MARK: - Observations

    /// Areas where macOS actually presents a usage description, and so where its absence beside a
    /// matching capability is worth pointing out. Screen Recording and the rest are left out
    /// because nothing declares them; the file and network entitlements are left out because they
    /// are needed for far more than the privacy area they touch.
    private static let promptingCategories: Set<PrivacyCategory> = [
        .camera, .microphone, .location, .contacts, .calendars, .reminders, .photos, .bluetooth,
        .automation, .speechRecognition
    ]

    private func observations(categories: [PrivacyCategorySummary], manifests: [PrivacyManifest],
                              aggregate: PrivacyManifestAggregate, declarations: [PrivacyDeclaration],
                              capabilities: [PrivacyCapability],
                              components: [PrivacyComponent]) -> [PrivacyObservation] {
        var result: [PrivacyObservation] = []

        let declared = categories.filter { !$0.declarations.isEmpty }
        if declared.isEmpty {
            result.append(.init(.information, "No privacy usage declarations",
                                "The bundle's Info.plist files carry no NS…UsageDescription keys. That is not evidence the app reaches nothing; it means it declares nothing."))
        } else {
            result.append(.init(.confirmed, "\(declarations.count) privacy usage declaration\(declarations.count == 1 ? "" : "s")",
                                declared.map { $0.category.rawValue }.joined(separator: ", ")))
        }

        // §10: only where the reading is reliable. A sandbox entitlement for an area macOS
        // prompts about, with nothing anywhere in the bundle explaining why, is a real gap —
        // the prompt would appear with no reason in it. Code Apple has pre-granted is excluded,
        // because it is never prompted for and a usage description would never be shown; without
        // that exclusion every system application would collect five of these, which is exactly
        // the false-positive factory this feature is supposed not to be.
        for summary in categories where Self.promptingCategories.contains(summary.category) {
            guard summary.declarations.isEmpty else { continue }
            guard !summary.capabilities.contains(where: {
                PrivacyCatalog.preGrantEntitlementKeys.contains($0.key)
            }) else { continue }
            let sandbox = summary.capabilities.filter {
                $0.key.hasPrefix("com.apple.security.") || $0.key.hasPrefix("com.apple.developer.")
            }
            guard let first = sandbox.first else { continue }
            result.append(.init(.notable, "Possible missing privacy declaration",
                                "\(first.key) is present but no usage description explains why \(summary.category.rawValue.lowercased()) may be needed. macOS would show the prompt without a reason.",
                                category: summary.category))
        }

        for declaration in declarations where declaration.usageDescription.isEmpty {
            result.append(.init(.notable, "Empty usage description",
                                "\(declaration.key) is declared with an empty string, so the prompt macOS shows would explain nothing.",
                                category: declaration.category))
        }
        for declaration in declarations where declaration.deprecated {
            result.append(.init(.information, "Legacy privacy key in use",
                                "\(declaration.key) is superseded\(declaration.replacementKey.map { " by \($0)" } ?? ""). macOS still reads it; this is not a fault.",
                                category: declaration.category))
        }
        for declaration in declarations where declaration.availability == .otherPlatform {
            result.append(.init(.information, "Declaration macOS does not use",
                                "\(declaration.key) belongs to another Apple platform. Shared codebases ship these, and macOS ignores them.",
                                category: declaration.category))
        }
        for declaration in declarations where !declaration.isKnown {
            result.append(.init(.information, "Unknown privacy declaration",
                                "\(declaration.key) is not in this build's catalog. It is reported with its own name and value rather than dropped.",
                                category: .other))
        }

        let preGranted = capabilities.filter { PrivacyCatalog.preGrantEntitlementKeys.contains($0.key) }
        if !preGranted.isEmpty {
            result.append(.init(.notable, "Privacy access pre-granted by entitlement",
                                "\(preGranted.map { $0.category.rawValue }.joined(separator: ", ")) — an Apple-private entitlement names these services, so this code does not have to ask."))
        }
        if let automation = categories.first(where: { $0.category == .automation }), !automation.capabilities.isEmpty {
            // One line per key, not per component: an application and its three helpers all
            // carrying the same entitlement is one fact said once.
            var keys: [String] = []
            for capability in automation.capabilities where !keys.contains(capability.key) {
                keys.append(capability.key)
            }
            let components = Set(automation.capabilities.map(\.component))
            result.append(.init(.information, "Apple Events capability is present",
                                "\(keys.joined(separator: ", ")) — in \(components.count) component\(components.count == 1 ? "" : "s").",
                                category: .automation))
        }

        if manifests.isEmpty {
            result.append(.init(.information, "No privacy manifest found",
                                "Neither the application nor anything it ships carries a PrivacyInfo.xcprivacy file."))
        } else {
            result.append(.init(.confirmed, "\(manifests.count) privacy manifest\(manifests.count == 1 ? "" : "s")",
                                manifests.map(\.component).map { $0 == "." ? "the application" : $0 }.joined(separator: ", ")))
        }
        for manifest in manifests where manifest.tracking == true {
            result.append(.init(.notable,
                                manifest.isMainApplication ? "The application declares tracking"
                                                           : "Tracking declaration found in an embedded component",
                                manifest.isMainApplication
                                    ? "NSPrivacyTracking is true in \(manifest.path). This is what the manifest declares, not an observation of tracking."
                                    : "NSPrivacyTracking is true in \(manifest.path). It is declared by that component, and does not by itself mean the application tracks anybody."))
        }
        if aggregate.trackingDomainCount > 0 {
            result.append(.init(.notable, "\(aggregate.trackingDomainCount) tracking domain\(aggregate.trackingDomainCount == 1 ? " is" : "s are") declared",
                                aggregate.trackingDomains.keys.sorted().prefix(4).joined(separator: ", ")))
        }
        if aggregate.collectedDataTypeCount > 0 {
            result.append(.init(.information, "\(aggregate.collectedDataTypeCount) collected data type\(aggregate.collectedDataTypeCount == 1 ? " is" : "s are") declared",
                                aggregate.collectedDataTypes.keys.sorted().prefix(6).joined(separator: ", ")))
        }
        if aggregate.requiredReasonAPICount > 0 {
            result.append(.init(.information, "\(aggregate.requiredReasonAPICount) required-reason API categor\(aggregate.requiredReasonAPICount == 1 ? "y is" : "ies are") declared",
                                aggregate.requiredReasonAPIs.keys.sorted().joined(separator: ", ")))
        }
        for manifest in manifests where manifest.issue != nil {
            result.append(.init(.notable, "A privacy manifest could not be fully read", manifest.issue!))
        }

        // §35, in the direction that would actually matter. Nothing can reach it while activity
        // is Not Monitored, and it stays here so a future observer cannot quietly skip it.
        for summary in categories
        where summary.declarations.isEmpty
            && (summary.activity.state == .observed || summary.activity.state == .active) {
            result.append(.init(.notable, "Activity observed without a matching declaration",
                                "\(summary.category.rawValue) use was observed, and nothing in the bundle declares it.",
                                category: summary.category))
        }

        // Said once, and only while it is true. A provider that can answer would make these two
        // lines false, so they are conditioned on the answers rather than written in.
        if categories.allSatisfy({ $0.permission.state == .unavailable || $0.permission.state == .unknown }) {
            result.append(.init(.information, "Permissions were not read",
                                "macOS offers no supported way to read another application's privacy decisions, so every permission here is Unknown rather than guessed."))
        }
        if categories.allSatisfy({ $0.activity.state == .notMonitored }) {
            result.append(.init(.information, "Runtime use was not observed",
                                "This is a static inspection. Nothing observed is not the same as never used."))
        }
        return result
    }
}
