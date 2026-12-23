import Foundation

/// Turns a scanned file tree into an explained application.
///
/// The input is the `AnatomyReport` the file scan already produced, so the expensive part —
/// walking the bundle — is never done twice. What this adds is interpretation: which files are
/// components, what each component is for, which one belongs to which, and what is worth saying
/// about the result.
///
/// Work is staged the way the reader reads. Classification is pure and immediate; the component
/// metadata reads come next; the Mach-O build versions, which cost the most, come last and are
/// budgeted. Every stage checks for cancellation, because selecting a different application must
/// not have to wait for the one before it to finish.
///
/// Nothing here executes, maps or loads the code it describes. It reads property lists and
/// Mach-O headers, and that is all.
struct BundleAnalyzer: Sendable {
    /// A ceiling on identified components. A bundle that ships thousands of plug-ins is real —
    /// Xcode does — and the inspection has to stay bounded without pretending the rest is absent.
    var maximumComponents = 600
    /// How deep nested bundles are followed. App inside framework inside app happens; six levels
    /// of it does not, and a malformed bundle must not be able to drive the scan without end.
    var maximumDepth = 6
    /// How many component Info.plists are read. Each is a small file, but six hundred of them
    /// is six hundred opens, and the answers past the first few dozen change no summary.
    var metadataBudget = 96
    /// How many binaries are parsed for their build version. The most expensive stage but one.
    var deploymentBudget = 24
    /// How many component signatures are read. The most expensive stage there is: each one is a
    /// static code check over a whole nested bundle, so the outermost components come first and
    /// the reader gets the rest from the Code Signature inspector, which does the job properly.
    var signingBudget = 24
    /// How many candidate script files are opened to read a shebang.
    var scriptBudget = 200
    /// Set only for a verified private staged bundle. Avoid host dependency
    /// lookups and shared cached binaries; incomplete filesystem metadata
    /// must never produce a real signature assessment.
    var inspectionRoot: URL? = nil

    func analyze(report: AnatomyReport, signature: CodeSignature? = nil) async -> BundleAnatomy {
        let root = report.root.url
        let kind = BundleKind.detect(url: root, packageType: report.metadata?.packageType)
        let scan = discover(report: report, kind: kind)
        try? Task.checkCancellation()

        var components = await withMetadata(scan.components)
        try? Task.checkCancellation()
        let candidates = mainExecutableCandidates(report: report, kind: kind)
        let mainExecutableID = candidates.first { id in components.contains { $0.id == id } }
        components = await withBuildVersions(components, mainExecutableID: mainExecutableID)
        try? Task.checkCancellation()
        if inspectionRoot == nil {
            components = await withSignatures(components, mainExecutableID: mainExecutableID,
                                              applicationSignature: signature)
        }

        let mainExecutable = components.first { $0.id == mainExecutableID }
        // Technology answers come last: they are pure apart from the shebang reads, and they
        // depend on components having been named and classified first.
        let runtimes = BundleRuntimeDetector.detect(
            components: components, paths: scan.paths,
            linkedLibraries: await linkedLibraries(of: mainExecutable))
        let duplicates = BundleDuplicateDetector.detect(
            components: components,
            resources: scan.files.map { ($0.path, $0.bytes) })
        let scripts = await scripts(in: scan.files)
        let iconPath = iconPath(declared: report.metadata?.iconName, paths: scan.paths)
        let identity = BundleIdentity(
            name: root.lastPathComponent,
            displayName: report.metadata?.displayName ?? report.metadata?.name,
            bundleIdentifier: report.metadata?.identifier,
            version: report.metadata?.version, build: report.metadata?.build,
            packageType: report.metadata?.packageType,
            signingIdentifier: inspectionRoot == nil ? signature?.identifier : nil,
            teamIdentifier: inspectionRoot == nil ? signature?.teamID : nil)

        let relationships = relationships(components: components, identity: identity,
                                          metadata: report.metadata, rootName: root.lastPathComponent)
        let deployment = deployment(components: components, metadata: report.metadata,
                                    rootName: identity.preferredName)
        let observations = observations(
            report: report, kind: kind, identity: identity, components: components,
            mainExecutable: mainExecutable, candidates: candidates,
            resources: scan.resources, deployment: deployment,
            runtimes: runtimes, duplicates: duplicates, scripts: scripts)

        return BundleAnatomy(
            url: root, kind: kind, identity: identity, metadata: report.metadata,
            metadataIssue: report.metadataIssue, mainExecutable: mainExecutable,
            components: components, directories: scan.directories, resources: scan.resources,
            observations: observations, relationships: relationships,
            runtimes: runtimes, duplicates: duplicates, scripts: scripts, iconPath: iconPath,
            totalBytes: report.root.bytes, fileCount: report.fileCount, issues: report.issues,
            inspectedAt: report.inspectedAt, deployment: deployment, launchd: report.launchd, componentInventoryPartial: scan.partial)
    }

    // MARK: Discovery

    private struct Scan {
        var components: [BundleComponent] = []
        var partial = false
        var directories: [BundleDirectory] = []
        var resources = BundleResourceSummary.empty
        /// Every path seen, for the runtime evidence that lives in directory names.
        var paths: [String] = []
        /// Files that could be scripts, and large files that could be shipped twice.
        var files: [(path: String, url: URL, bytes: Int64, isExecutable: Bool)] = []
    }

    /// One pass over the tree that produces components, directories and the resource summary.
    ///
    /// They come from one walk rather than three because the tree can hold a hundred thousand
    /// nodes, and because the three answers depend on each other: a file is a resource exactly
    /// when it is not part of a component, and a privacy manifest belongs to whichever component
    /// encloses it.
    private func discover(report: AnatomyReport, kind: BundleKind) -> Scan {
        var scan = Scan()
        var resourceCounts: [BundleResourceSummary.Category: (files: Int, bytes: Int64)] = [:]
        var localizations: [String: (files: Int, bytes: Int64)] = [:]
        var manifests: [BundleResourceSummary.PrivacyManifest] = []
        var resourceFiles = 0
        var resourceBytes: Int64 = 0
        let privileged = Set(report.metadata?.privilegedExecutables ?? [])
        let mainExecutableCandidates = Set(mainExecutableCandidates(report: report, kind: kind))

        /// - Parameters:
        ///   - enclosing: the nearest component this node sits inside, if any.
        ///   - language: the `.lproj` this node sits inside, if any.
        func walk(_ node: AnatomyNode, enclosing: BundleComponent?, language: String?, depth: Int) {
            guard scan.components.count < maximumComponents, depth <= maximumDepth else { scan.partial = true; return }
            let isDirectory = node.children != nil
            if scan.paths.count < 200_000 { scan.paths.append(node.id) }
            if !isDirectory, node.kind != .symbolicLink, node.kind != .accessRestricted {
                scan.files.append((node.id, node.url, node.bytes, node.isExecutable))
            }
            let language = language ?? (node.url.pathExtension == "lproj"
                                        ? String(node.url.deletingPathExtension().lastPathComponent) : nil)

            if node.url.lastPathComponent == PrivacyManifestParser.fileName {
                manifests.append(BundleResourceSummary.PrivacyManifest(
                    path: node.id, owner: enclosing?.name ?? report.root.url.lastPathComponent))
            }

            if var type = componentType(node, enclosing: enclosing) {
                // The binary the Info.plist names is its own category, not one more executable
                // in the folder: it is the thing that runs when somebody opens the app.
                if type == .executable, mainExecutableCandidates.contains(node.id) { type = .mainExecutable }
                let component = BundleComponent(
                    id: node.id, url: node.url, name: node.url.lastPathComponent, type: type,
                    role: role(for: type, node: node, enclosing: enclosing,
                               privilegedLabels: privileged),
                    bundleIdentifier: nil, version: nil, executableName: nil, extensionPoint: nil,
                    parentID: enclosing?.id, bytes: node.bytes, architectures: node.architectures,
                    declaredMinimumSystem: nil, builtMinimumSystem: nil,
                    carriesPrivacyManifest: false,
                    location: (node.id as NSString).deletingLastPathComponent,
                    modifiedAt: node.modifiedAt, signing: nil)
                scan.components.append(component)
                // A component that is a bundle is descended into, so the framework inside a
                // helper app is found; a lone executable has nothing to descend into.
                for child in node.children ?? [] {
                    walk(child, enclosing: component, language: language, depth: depth + 1)
                }
                return
            }

            if isDirectory {
                for child in node.children ?? [] { walk(child, enclosing: enclosing, language: language, depth: depth) }
                return
            }
            // A regular file that is not part of any component is content the bundle carries.
            guard enclosing == nil, node.kind != .symbolicLink else { return }
            let category = language != nil && BundleResourceSummary.Category.of(node.url) == .other
                ? .localization : BundleResourceSummary.Category.of(node.url)
            let current = resourceCounts[category] ?? (0, 0)
            resourceCounts[category] = (current.files + 1, current.bytes + node.bytes)
            resourceFiles += 1
            resourceBytes += node.bytes
            if let language {
                let counted = localizations[language] ?? (0, 0)
                localizations[language] = (counted.files + 1, counted.bytes + node.bytes)
            }
        }

        for child in report.root.children ?? [] {
            walk(child, enclosing: nil, language: nil, depth: 0)
        }

        // A component carries a privacy manifest when one was found anywhere inside it.
        let manifestOwners = Set(manifests.map(\.owner))
        scan.components = scan.components.map { component in
            guard manifestOwners.contains(component.name) else { return component }
            return component.with(carriesPrivacyManifest: true)
        }

        scan.directories = directories(of: report)
        scan.resources = BundleResourceSummary(
            categories: BundleResourceSummary.Category.allCases.compactMap { category in
                guard let counted = resourceCounts[category] else { return nil }
                return .init(category: category, fileCount: counted.files, bytes: counted.bytes)
            }.sorted { $0.bytes > $1.bytes },
            localizations: localizations.keys.sorted().map { code in
                .init(code: code, fileCount: localizations[code]?.files ?? 0,
                      bytes: localizations[code]?.bytes ?? 0)
            },
            privacyManifests: manifests.sorted { $0.path < $1.path },
            fileCount: resourceFiles, totalBytes: resourceBytes)
        return scan
    }

    /// What kind of component a node is, or `nil` when it is not one.
    ///
    /// Inside a component only nested bundles and libraries count. A framework's own binary is
    /// part of that framework, not a separate executable the application ships, and reporting it
    /// as one would turn a fourteen-framework app into a list of twenty-eight "executables".
    private func componentType(_ node: AnatomyNode, enclosing: BundleComponent?) -> BundleComponentType? {
        let isNested = enclosing != nil
        switch node.url.pathExtension.lowercased() {
        case "framework" where node.children != nil: return .framework
        case "xpc" where node.children != nil: return .xpcService
        case "appex" where node.children != nil: return .appExtension
        case "app" where node.children != nil:
            return node.id.contains("Contents/Library/LoginItems/") ? .loginItem : .helperApplication
        case "plugin" where node.children != nil, "qlgenerator" where node.children != nil,
             "mdimporter" where node.children != nil, "action" where node.children != nil,
             "prefpane" where node.children != nil, "saver" where node.children != nil,
             "component" where node.children != nil, "appextension" where node.children != nil:
            return .plugin
        // A .bundle can be loadable code or a pile of resources. Which one it is shows in
        // whether it has an executable, and that is decided when its Info.plist is read.
        case "bundle" where node.children != nil: return .bundle
        default: break
        }
        guard !isNested else { return nil }
        switch node.kind {
        case .library: return .dynamicLibrary
        case .staticLibrary: return .staticLibrary
        case .executable where node.children == nil:
            // Executables count where code belongs. An executable bit on a resource file is
            // common and meaningless, and a shell script in Resources is not a component.
            let directory = (node.id as NSString).deletingLastPathComponent
            let codeLocations = ["Contents/MacOS", "Contents/Helpers", "Contents/Library/LaunchServices",
                                 "Contents/SharedSupport", "Contents/Library/LoginItems"]
            guard codeLocations.contains(directory) || !node.architectures.isEmpty else { return nil }
            return .executable
        default: return nil
        }
    }

    /// What the component is for, from what it is and where it was found.
    private func role(for type: BundleComponentType, node: AnatomyNode, enclosing: BundleComponent?,
                      privilegedLabels: Set<String>) -> BundleComponentRole {
        let directory = (node.id as NSString).deletingLastPathComponent
        switch type {
        case .framework: return .embeddedFramework
        case .dynamicLibrary, .staticLibrary: return .embeddedLibrary
        case .xpcService: return .xpcExecutable
        case .appExtension: return .extensionExecutable
        case .plugin: return .plugin
        case .helperApplication: return .helperApplication
        case .loginItem: return .loginItem
        case .bundle: return .resourceBundle
        case .privacyManifest: return .privacyManifest
        case .mainExecutable: return .mainExecutable
        case .executable, .unknown:
            // A privileged helper is named by its launchd label, which by convention is also
            // the file name. The declaration is what is being reported, not an installation.
            if privilegedLabels.contains(node.url.lastPathComponent) { return .privilegedHelper }
            switch directory {
            case "Contents/MacOS": return .helperExecutable
            case "Contents/Library/LaunchServices": return .privilegedHelper
            case "Contents/Helpers", "Contents/SharedSupport": return .embeddedTool
            default: return enclosing == nil ? .unknown : .embeddedTool
            }
        }
    }

    /// Where the main executable could be, from the declared name and the bundle's shape.
    ///
    /// More than one answer because a framework does not keep its binary in one place: the name
    /// at the top of the bundle is a symlink into `Versions/Current`, and the file the scan
    /// actually found is the one under the version folder. Looking only at the top-level name
    /// would report every framework as missing its executable.
    private func mainExecutableCandidates(report: AnatomyReport, kind: BundleKind) -> [String] {
        guard let name = report.metadata?.executable, !name.isEmpty else { return [] }
        // The declared name can itself be a path — "MacOS/Tool" — in bundles that do that.
        if name.contains("/") { return [name.hasPrefix("Contents/") ? name : "Contents/\(name)"] }
        switch kind {
        case .framework:
            return [name, "Versions/Current/\(name)", "Versions/A/\(name)"]
        default:
            let directory = kind.executableDirectory
            return [directory.isEmpty ? name : "\(directory)/\(name)"]
        }
    }

    /// The icon file the bundle ships, matched against what Info.plist declares.
    ///
    /// The declaration is allowed to leave the extension off, to name an asset-catalog set
    /// rather than a file, or to name nothing at all — so the name is tried as written, with
    /// `.icns` appended, and finally the conventional `AppIcon.icns` is looked for.
    private func iconPath(declared: String?, paths: [String]) -> String? {
        let known = Set(paths)
        var candidates: [String] = []
        if let declared, !declared.isEmpty {
            let base = declared.hasSuffix(".icns") ? String(declared.dropLast(5)) : declared
            candidates += ["Contents/Resources/\(base).icns", "Contents/Resources/\(declared)",
                           "Resources/\(base).icns"]
        }
        candidates += ["Contents/Resources/AppIcon.icns", "Contents/Resources/Icon.icns",
                       // An asset catalog holds the icon with no separate file of its own.
                       // Only this bundle's own catalog: searching by suffix would find a
                       // login item's catalog three folders down and report a helper's icon
                       // as the application's.
                       "Contents/Resources/Assets.car", "Resources/Assets.car"]
        return candidates.first(where: known.contains)
    }

    /// The bundle's top-level folders, with a note on what each standard one is for.
    private func directories(of report: AnatomyReport) -> [BundleDirectory] {
        var result: [BundleDirectory] = []
        func count(_ node: AnatomyNode) -> Int {
            node.children.map { $0.reduce(0) { $0 + count($1) } } ?? 1
        }
        func collect(_ node: AnatomyNode, depth: Int) {
            guard let children = node.children else { return }
            for child in children where child.children != nil {
                // Bundles inside the folder are components, not folders of the bundle.
                guard child.url.pathExtension.isEmpty || BundleDirectory.purpose(of: child.id) != nil else { continue }
                result.append(BundleDirectory(
                    path: child.id, purpose: BundleDirectory.purpose(of: child.id),
                    fileCount: count(child), bytes: child.bytes,
                    isStandard: BundleDirectory.purpose(of: child.id) != nil))
                // One level further only where macOS itself nests meaning, as Contents/Library does.
                if depth < 1 { collect(child, depth: depth + 1) }
            }
        }
        collect(report.root, depth: 0)
        return result.sorted { $0.path < $1.path }
    }

    // MARK: Enrichment

    /// Reads each bundle component's own Info.plist, within budget.
    private func withMetadata(_ components: [BundleComponent]) async -> [BundleComponent] {
        var result = components
        var read = 0
        for index in result.indices where result[index].type.isBundle {
            guard read < metadataBudget else { break }
            guard !Task.isCancelled else { break }
            read += 1
            let url = result[index].url
            let worker = Task.detached(priority: .userInitiated) { try? BundleMetadata.read(at: url) }
            guard let metadata = await worker.value else { continue }
            // A .bundle with an executable is loadable code; one without is a pile of resources.
            let refined: BundleComponentType = result[index].type == .bundle && metadata.executable != nil
                ? .plugin : result[index].type
            result[index] = result[index].with(
                type: refined, role: refined == .plugin && result[index].type == .bundle ? .plugin : nil,
                bundleIdentifier: metadata.identifier, version: metadata.version,
                executableName: metadata.executable, extensionPoint: metadata.extensionPointIdentifier,
                declaredMinimumSystem: metadata.minimumSystemVersion)
        }
        return result
    }

    /// Reads the build version out of the binaries that matter, within budget.
    ///
    /// The main executable first, because the comparison against the Info.plist's declared
    /// minimum is the one a reader asks for; then the largest components, because those are
    /// the ones a deployment difference would most likely come from.
    private func withBuildVersions(_ components: [BundleComponent], mainExecutableID: String?) async -> [BundleComponent] {
        var result = components
        let ordered = result.indices
            .filter { !result[$0].architectures.isEmpty }
            .sorted { left, right in
                if result[left].id == mainExecutableID { return true }
                if result[right].id == mainExecutableID { return false }
                return result[left].bytes > result[right].bytes
            }
        for index in ordered.prefix(deploymentBudget) {
            guard !Task.isCancelled else { break }
            let url = result[index].url
            guard let binary = try? await binaryDetails(at: url),
                  let minimum = binary.primarySlice?.minimumOS else { continue }
            result[index] = result[index].with(builtMinimumSystem: minimum)
        }
        return result
    }

    /// Reads each component's own signature, outermost and largest first, within budget.
    ///
    /// The application's own signature is reused for the main executable rather than checked
    /// again: the outer seal covers it, and asking the system twice for the same answer is the
    /// slowest thing this analysis could do.
    private func withSignatures(_ components: [BundleComponent], mainExecutableID: String?,
                                applicationSignature: CodeSignature?) async -> [BundleComponent] {
        var result = components
        if let applicationSignature, let index = result.firstIndex(where: { $0.id == mainExecutableID }) {
            result[index] = result[index].with(signing: .init(applicationSignature))
        }
        // Outermost first — a framework matters more than something nested inside it — then
        // largest, since that is where a reader's attention goes.
        let ordered = result.indices
            .filter { result[$0].type.isCode && result[$0].id != mainExecutableID }
            .sorted { left, right in
                let outerLeft = result[left].parentID == nil, outerRight = result[right].parentID == nil
                if outerLeft != outerRight { return outerLeft }
                return result[left].bytes > result[right].bytes
            }
        for index in ordered.prefix(signingBudget) {
            guard !Task.isCancelled else { break }
            let url = result[index].url
            let worker = Task.detached(priority: .utility) { try? SecurityInspector().inspect(at: url) }
            guard let signature = await worker.value else { continue }
            result[index] = result[index].with(signing: .init(signature))
        }
        return result
    }

    /// The install names the main executable links, for the runtime evidence that only a load
    /// command can give — SwiftUI and Mac Catalyst leave no file inside the bundle at all.
    private func linkedLibraries(of mainExecutable: BundleComponent?) async -> [String] {
        guard let mainExecutable, !mainExecutable.architectures.isEmpty,
              let binary = try? await binaryDetails(at: mainExecutable.url),
              let slice = binary.primarySlice else { return [] }
        return slice.dependencies.map(\.installName)
    }

    private func binaryDetails(at url: URL) async throws -> MachOBinary {
        if let inspectionRoot {
            return try MachOInspector.details(at: url, inspectionRoot: inspectionRoot)
        }
        return try await MachOCache.shared.details(at: url)
    }

    /// Reads shebangs off the main actor; every other stage of this analysis is already off it,
    /// and two hundred file opens is not work to do on the thread drawing the window.
    private func scripts(in files: [(path: String, url: URL, bytes: Int64, isExecutable: Bool)]) async -> [BundleScript] {
        let budget = scriptBudget
        let worker = Task.detached(priority: .utility) {
            BundleScriptScanner.scan(files: files, limit: budget)
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    // MARK: Relationships

    private func relationships(components: [BundleComponent], identity: BundleIdentity,
                               metadata: BundleMetadata?, rootName: String) -> [BundleRelationship] {
        let namespace = identity.bundleIdentifier
        let privileged = Set(metadata?.privilegedExecutables ?? [])
        return components.compactMap { component in
            var evidence = ["Embedded in \(component.parentID ?? rootName)"]
            // A shared identifier prefix is the strongest thing a bundle can say about
            // ownership without reading two signatures. It is evidence, not proof: anybody
            // can name a bundle anything.
            if let namespace, let identifier = component.bundleIdentifier {
                evidence.append(Self.namespaceEvidence(component: identifier, application: namespace))
            }
            if let team = identity.teamIdentifier {
                evidence.append("Enclosing bundle is signed by team \(team); each component's own team is shown in Security")
            }
            let kind: BundleRelationship.Kind
            switch component.type {
            case .loginItem: kind = .loginItemOf
            case .xpcService: kind = .serviceOf
            case .appExtension: kind = .extensionOf
            case .helperApplication: kind = .helperOf
            case .executable where privileged.contains(component.name):
                kind = .declaredPrivilegedHelper
                evidence.append("Declared under SMPrivilegedExecutables. This is the declaration only; whether a copy is installed under /Library/PrivilegedHelperTools is a separate question about the system.")
            case .framework, .dynamicLibrary, .staticLibrary, .plugin, .bundle, .executable,
                 .mainExecutable, .privacyManifest, .unknown:
                kind = .containedIn
            }
            if let point = component.extensionPointName { evidence.append("Extension point: \(point)") }
            return BundleRelationship(source: component.id, target: component.parentID ?? rootName,
                                      kind: kind, evidence: evidence)
        }
    }


    /// What a component's identifier says about who it belongs to.
    ///
    /// Three answers, not two. `com.1password.1password-launcher` is not inside
    /// `com.1password.1password`, but calling it "outside the namespace" and stopping there
    /// reads like a finding when the vendor prefix plainly matches. The shared prefix is the
    /// honest middle answer, and it is still evidence rather than a conclusion: anybody can
    /// name a bundle anything they like.
    static func namespaceEvidence(component: String, application: String) -> String {
        if component == application || component.hasPrefix(application + ".") {
            return "Identifier \(component) is inside the \(application) namespace"
        }
        let left = component.split(separator: ".")
        let right = application.split(separator: ".")
        // A shared *prefix*, so the first difference ends it. Collecting every matching
        // component would call com.a.tool and com.b.tool related because both end in "tool".
        var shared: [Substring] = []
        for (a, b) in zip(left, right) {
            guard a == b else { break }
            shared.append(a)
        }
        guard shared.count >= 2 else {
            return "Identifier \(component) shares no reverse-DNS prefix with \(application)"
        }
        return "Identifier \(component) shares the reverse-DNS prefix \(shared.joined(separator: ".")) with \(application), but is outside its namespace"
    }

    private func deployment(components: [BundleComponent], metadata: BundleMetadata?,
                            rootName: String) -> [BundleAnatomy.DeploymentEntry] {
        var entries = [BundleAnatomy.DeploymentEntry(
            component: rootName, declared: metadata?.minimumSystemVersion, built: nil)]
        entries += components
            .filter { $0.declaredMinimumSystem != nil || $0.builtMinimumSystem != nil }
            .map { .init(component: $0.name, declared: $0.declaredMinimumSystem, built: $0.builtMinimumSystem) }
        return entries
    }

    // MARK: Observations

    private func observations(report: AnatomyReport, kind: BundleKind, identity: BundleIdentity,
                              components: [BundleComponent], mainExecutable: BundleComponent?,
                              candidates: [String], resources: BundleResourceSummary,
                              deployment: [BundleAnatomy.DeploymentEntry],
                              runtimes: [BundleRuntime], duplicates: [BundleDuplicate],
                              scripts: [BundleScript]) -> [BundleObservation] {
        var result: [BundleObservation] = []

        if report.metadata == nil {
            // A bundle with no Info.plist and one whose Info.plist will not parse are different
            // situations, and the difference is whether the file is there.
            let isAbsent = BundleMetadata.location(at: report.root.url) == nil
            result.append(.init(
                type: isAbsent ? .missingInfoPlist : .unreadableInfoPlist,
                weight: .notable, title: "Bundle metadata is unavailable",
                detail: "The bundle's structure is inspected below. Identity, version and declared integrations come from Info.plist and could not be read.",
                evidence: [isAbsent ? "No Info.plist was found in this bundle."
                                    : (report.metadataIssue ?? "The Info.plist could not be parsed.")]))
        }

        if let declared = report.metadata?.executable, !declared.isEmpty, mainExecutable == nil {
            result.append(.init(
                type: .missingMainExecutable, weight: .notable,
                title: "Declared main executable was not found",
                detail: "CFBundleExecutable names a binary that is not present where a bundle of this kind keeps it. The rest of the bundle is inspected normally.",
                evidence: ["CFBundleExecutable: \(declared)"]
                    + candidates.map { "Looked for: \($0)" }))
        }

        if identity.identifierAgreement == .differs,
           let declared = identity.bundleIdentifier, let signed = identity.signingIdentifier {
            result.append(.init(
                type: .identifierMismatch, weight: .notable,
                title: "Bundle identifier differs from signing identifier",
                detail: "Info.plist and the code signature name this bundle differently. Signing can legitimately be given another identifier, so this is a fact to be aware of rather than a fault — but anything keyed on the bundle identifier depends on which one is meant.",
                evidence: ["Info.plist: \(declared)", "Code signature: \(signed)"]))
        }

        if let declared = report.metadata?.minimumSystemVersion,
           let built = mainExecutable?.builtMinimumSystem,
           BundleAnatomy.compare(declared, built) != .orderedSame {
            result.append(.init(
                type: .deploymentTargetMismatch, weight: .informational,
                title: "Bundle and executable deployment targets differ",
                detail: "The Info.plist and the main binary's build command state different minimums. Launch Services enforces the Info.plist value; the binary's is what it was compiled against.",
                evidence: ["Info.plist: macOS \(declared)", "Main executable: macOS \(built)"]))
        }

        if let declared = report.metadata?.packageType,
           let expected = expectedPackageType(for: kind), declared != expected {
            result.append(.init(
                type: .packageTypeMismatch, weight: .informational,
                title: "Package type does not match the bundle's extension",
                detail: "CFBundlePackageType and the bundle's extension describe different kinds of bundle. macOS dispatches on the extension.",
                evidence: ["CFBundlePackageType: \(declared)", "Extension implies: \(expected)"]))
        }

        let gaps = components.filter { component in
            guard let main = mainExecutable, !main.architectures.isEmpty,
                  !component.architectures.isEmpty, component.id != main.id else { return false }
            return !Set(component.architectures).isSuperset(of: Set(main.architectures))
        }
        if !gaps.isEmpty, let main = mainExecutable {
            result.append(.init(
                type: .architectureGap, weight: .notable,
                title: "Not every component supports the architectures the main executable does",
                detail: "The application will still run, on whichever architecture all of its parts share. A component missing a slice cannot be loaded on that architecture.",
                evidence: ["Main executable: \(main.architectures.joined(separator: ", "))"]
                    + gaps.prefix(8).map { "\($0.name): \($0.architectures.joined(separator: ", "))" }
                    + (gaps.count > 8 ? ["and \(gaps.count - 8) more"] : [])))
        }

        let unknown = components.filter { $0.role == .unknown }
        if !unknown.isEmpty {
            result.append(.init(
                type: .unknownExecutable, weight: .informational,
                title: "\(unknown.count) component\(unknown.count == 1 ? "" : "s") could not be classified",
                detail: "Executable code was found somewhere macOS gives no defined meaning to. This is shown rather than hidden; applications are free to organise themselves however they like.",
                evidence: unknown.prefix(8).map(\.id) + (unknown.count > 8 ? ["and \(unknown.count - 8) more"] : [])))
        }

        let thirdParty = resources.privacyManifests.filter { $0.owner != identity.name }
        if !thirdParty.isEmpty {
            result.append(.init(
                type: .thirdPartyPrivacyManifest, weight: .informational,
                title: "\(thirdParty.count) embedded component\(thirdParty.count == 1 ? " ships" : "s ship") a privacy manifest",
                detail: "Apple's privacy manifests describe data collection and required-reason API use. A manifest inside a framework describes that framework, not the application around it.",
                evidence: thirdParty.prefix(8).map { "\($0.owner): \($0.path)" }
                    + (thirdParty.count > 8 ? ["and \(thirdParty.count - 8) more"] : [])))
        }

        if let environment = report.metadata?.launchEnvironment, !environment.isEmpty {
            result.append(.init(
                type: .launchEnvironment, weight: .notable,
                title: "The bundle declares launch environment variables",
                detail: "LSEnvironment asks Launch Services to set these variables in the process when it starts. They are reported exactly as written; nothing is expanded or evaluated.",
                evidence: environment.prefix(8).map { "\($0.name) = \($0.value)" }
                    + (environment.count > 8 ? ["and \(environment.count - 8) more"] : [])))
        }

        if let helpers = report.metadata?.privilegedExecutables, !helpers.isEmpty {
            result.append(.init(
                type: .privilegedHelperDeclared, weight: .notable,
                title: "\(helpers.count) privileged helper\(helpers.count == 1 ? " is" : "s are") declared",
                detail: "SMPrivilegedExecutables lists tools the application may install with elevated rights, and the signing requirement each must satisfy. This is the declaration in the bundle. Whether anything is installed on this Mac is a separate question the bundle cannot answer.",
                evidence: helpers))
        }

        for runtime in runtimes {
            result.append(.init(
                type: .embeddedRuntime, weight: .informational,
                title: "\(runtime.kind.rawValue) appears to be shipped inside this bundle",
                detail: runtime.kind.explanation + " This is an observation about how the application is built, not a judgement about it.",
                evidence: runtime.evidence.prefix(8).map { $0 }
                    + (runtime.evidence.count > 8 ? ["and \(runtime.evidence.count - 8) more"] : [])))
        }

        if !duplicates.isEmpty {
            let redundant = duplicates.reduce(0) { $0 + $1.redundantBytes }
            result.append(.init(
                type: .duplicateComponent, weight: .informational,
                title: "\(duplicates.count) item\(duplicates.count == 1 ? " is" : "s are") shipped more than once",
                detail: "Components are matched by name; resources by name and size, which is strong evidence of the same file but not proof — comparing the bytes is available per finding. Copies at different versions cannot simply be shared, so this is a measurement rather than a suggestion. Sharing every copy that could be shared would save about \(FileSize.string(redundant)).",
                evidence: duplicates.prefix(8).map {
                    "\($0.name) — \($0.copies) copies, \($0.versionSummary), \(FileSize.string($0.redundantBytes)) redundant"
                } + (duplicates.count > 8 ? ["and \(duplicates.count - 8) more"] : [])))
        }

        let executableScripts = scripts.filter(\.isExecutable)
        if !executableScripts.isEmpty {
            result.append(.init(
                type: .executableScript, weight: .informational,
                title: "\(executableScripts.count) executable script\(executableScripts.count == 1 ? "" : "s") ship\(executableScripts.count == 1 ? "s" : "") with this bundle",
                detail: "Scripts carrying the executable bit, with the interpreter their first line names. The shebang was read as bytes; nothing was run, sourced or evaluated.",
                evidence: executableScripts.prefix(8).map {
                    "\($0.path) — \($0.interpreter ?? $0.language.rawValue)"
                } + (executableScripts.count > 8 ? ["and \(executableScripts.count - 8) more"] : [])))
        }

        if let team = identity.teamIdentifier {
            let others = components.filter { $0.signing?.teamID != nil && $0.signing?.teamID != team }
            if !others.isEmpty {
                result.append(.init(
                    type: .componentTeamDiffers, weight: .notable,
                    title: "\(others.count) component\(others.count == 1 ? " is" : "s are") signed by another team",
                    detail: "A component signed by a different development team than the application around it. This happens legitimately — a licensed framework can carry its vendor's team — and it is also what an injected component would look like, so it is reported either way.",
                    evidence: ["Application team: \(team)"]
                        + others.prefix(8).map { "\($0.name): \($0.signing?.teamID ?? "unknown")" }
                        + (others.count > 8 ? ["and \(others.count - 8) more"] : [])))
            }
        }

        let unsigned = components.filter { $0.signing?.presence == .unsigned }
        if !unsigned.isEmpty {
            result.append(.init(
                type: .unsignedComponent, weight: .notable,
                title: "\(unsigned.count) component\(unsigned.count == 1 ? " carries" : "s carry") no signature",
                detail: "These were checked and found unsigned. Components whose signature was not read are not listed here: not looked at and not signed are different answers, and only one of them is a fact about the bundle.",
                evidence: unsigned.prefix(8).map(\.id)
                    + (unsigned.count > 8 ? ["and \(unsigned.count - 8) more"] : [])))
        }

        // Taken from the tree rather than from the issue text: a folder the scan could not
        // open is recorded as such, and matching on error wording would break the moment the
        // system phrased it differently.
        var restricted: [String] = []
        func findRestricted(_ node: AnatomyNode) {
            if node.kind == .accessRestricted { restricted.append(node.id) }
            for child in node.children ?? [] { findRestricted(child) }
        }
        findRestricted(report.root)
        if !restricted.isEmpty {
            result.append(.init(
                type: .accessRestricted, weight: .notable, title: "Part of the bundle could not be read",
                detail: "These folders exist but could not be opened. Their contents are missing from the counts and sizes below — this is a limit on access, not an empty folder.",
                evidence: restricted.prefix(8).map { $0 } + (restricted.count > 8 ? ["and \(restricted.count - 8) more"] : [])))
        } else if !report.issues.isEmpty {
            result.append(.init(
                type: .partialScan, weight: .informational, title: "The scan returned partial results",
                detail: "A limit was reached or a file could not be read. Counts and sizes below cover what was scanned.",
                evidence: Array(report.issues.prefix(8))))
        }

        return result
    }

    private func expectedPackageType(for kind: BundleKind) -> String? {
        switch kind {
        case .application: "APPL"
        case .framework: "FMWK"
        case .xpcService: "XPC!"
        case .appExtension, .plugin, .quickLookPlugin, .spotlightImporter, .preferencePane,
             .screenSaver, .bundle: "BNDL"
        case .unknown: nil
        }
    }
}
