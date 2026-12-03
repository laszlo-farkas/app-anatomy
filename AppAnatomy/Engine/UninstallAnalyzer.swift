import Foundation

/// Decides what removing a finding would involve, conservatively.
///
/// The rule the product follows is "never delete what we cannot explain", and this is where
/// that is enforced: anything short of decisive evidence, anything outside the user's own
/// library, and anything another application might rely on is marked for review or for
/// keeping. App Anatomy deletes nothing either way; the label exists so a person acting by
/// hand knows which items are the easy ones and which need thought.
struct DeletionSafetyAnalyzer: Sendable {
    let identity: ApplicationIdentity

    /// Paths the system protects. Removing anything here is neither possible nor desirable.
    private static let protectedPrefixes = ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"]

    func annotate(_ file: inout RelatedFile) {
        let path = file.url.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let isInsideHome = path.hasPrefix(home + "/")
        // The honest question is not "is this in /Library" but "could this user remove it",
        // which the filesystem already answers: removing an item needs write access to the
        // folder holding it, not to the item. /Applications is writable by an administrator;
        // /Library/LaunchDaemons is not.
        file.requiresPrivileges = !FileManager.default.isWritableFile(
            atPath: file.url.deletingLastPathComponent().path)

        let sharing = sharedEvidence(for: file)
        if !sharing.isEmpty {
            file.isShared = true
            for piece in sharing where !file.evidence.contains(piece) { file.evidence.append(piece) }
        }

        if Self.protectedPrefixes.contains(where: path.hasPrefix) {
            file.deletionSafety = .protected
        } else if file.isShared {
            file.deletionSafety = .shared
        } else if file.confidence == .possible {
            file.deletionSafety = .reviewRequired
        } else if file.requiresPrivileges || !isInsideHome && file.category != .application {
            file.deletionSafety = .reviewRequired
        } else if file.confidence == .confirmed {
            file.deletionSafety = .safe
        } else {
            file.deletionSafety = .reviewRequired
        }
    }

    /// Why something might not belong to this application alone.
    private func sharedEvidence(for file: RelatedFile) -> [Evidence] {
        var evidence: [Evidence] = []
        // A group container is shared storage by definition: it exists so that several
        // bundles of one vendor can read the same files. Ours may be the only one installed
        // today and another may arrive tomorrow.
        if file.category == .groupContainers {
            evidence.append(.init(kind: .sharedUse,
                                  description: "Group containers are shared storage. Other applications from the same developer can use this one.",
                                  weight: .moderate, origin: .signature, polarity: .context))
        }

        let name = file.name
        let stem = (name as NSString).deletingPathExtension
        let tokens = Self.tokens(in: stem)
        let isExclusivelyOurs = file.evidence.contains {
            $0.weight == .decisive && $0.kind != .applicationGroup
        }

        for other in identity.otherApplications {
            if let identifier = other.identifier, !identifier.isEmpty,
               identifier != identity.bundleIdentifier,
               stem == identifier || name == identifier || stem.hasPrefix(identifier + ".") {
                evidence.append(.init(kind: .sharedUse,
                                      description: "Named for \(other.name), a different application that is also installed.",
                                      weight: .strong, origin: .installedApplications, polarity: .contradicts))
                continue
            }
            // A vendor folder or a namespace match is not exclusive: another app from the
            // same developer writes into the same places. A decisive match on our own
            // identifier is exclusive, so it is left alone.
            guard !isExclusivelyOurs, other.identifier != identity.bundleIdentifier,
                  !Self.tokens(in: other.identifier ?? "").union(Self.tokens(in: other.name))
                    .intersection(tokens).isEmpty else { continue }
            evidence.append(.init(kind: .sharedUse,
                                  description: "\(other.name) is installed and shares this name, so the folder may not belong to this application alone.",
                                  weight: .moderate, origin: .installedApplications, polarity: .context))
        }
        return evidence
    }

    /// Vendor-identifying words in a name, with the parts that identify nobody removed.
    private static func tokens(in text: String) -> Set<String> {
        let generic: Set<String> = ["com", "org", "net", "io", "co", "app", "www", "group", "apple"]
        let parts = text.lowercased().split(whereSeparator: { ".-_ ".contains($0) }).map(String.init)
        return Set(parts.filter { $0.count >= 4 && !generic.contains($0) })
    }
}

/// Puts one application's uninstall anatomy together: what belongs to it, what that
/// occupies, what is running, and what removing any of it would involve.
///
/// Deliberately a plain value: the scanner finds and explains, the safety analyzer judges,
/// the process table answers what is running, and the footprint is arithmetic over the
/// result. Nothing here is a service, and nothing here writes to disk.
struct UninstallAnalyzer: Sendable {
    struct Request: Sendable {
        let identity: ApplicationIdentity
        /// The bundle's logical size, already measured by the bundle inspection, so the
        /// application is not walked a second time.
        var applicationBytes: Int64?
        /// Whether the `.app` is still installed. Orphaned data has no bundle to report.
        var includesApplication = true
        /// Reading the process table costs a moment; tests and previews can skip it.
        var readsRunningState = true
        /// Reading the main executable's dependencies costs one Mach-O parse; tests can skip it.
        var readsBinaryDependencies = true
        /// The application's own Mach-O components, from the bundle inspection that already ran.
        ///
        /// Supplying them is what lets a leftover be recognised as a *copy* of one of them. They
        /// are passed in rather than discovered here because walking a large bundle again would
        /// cost seconds; without them the build evidence is simply not available.
        var applicationBinaries: [URL] = []
    }

    var scanner = RelatedFileScanner()
    var processes = ProcessInspector()

    func analyze(_ request: Request) throws -> UninstallReport {
        let identity = request.identity.readingComponentsFromBundle()
        // The same recogniser serves both halves: the scan, which may report a folder no name
        // could have matched, and the findings, which gain the evidence for one they already had.
        let recogniser = request.readsBinaryDependencies
            ? Self.recogniser(binaries: request.applicationBinaries, bundle: identity.bundleURL)
            : MachOBuildIndex(binaries: [])
        var scanner = scanner
        scanner.recognisesCopies = recogniser.isEmpty ? nil : recogniser
        var scan = try scanner.scan(identity)
        try Task.checkCancellation()

        let runningPaths = request.readsRunningState ? (try? processes.runningExecutablePaths()) : nil
        let linked = request.readsBinaryDependencies ? Self.linkedPathsOutsideBundle(identity) : []
        let safety = DeletionSafetyAnalyzer(identity: identity)

        var application: RelatedFile?
        if request.includesApplication, var bundle = applicationFile(identity, bytes: request.applicationBytes) {
            bundle.isRunning = runningPaths.map { Self.isRunning(bundle.url, in: $0) } ?? false
            safety.annotate(&bundle)
            application = bundle
        }

        var files = scan.files
        for position in files.indices {
            try Task.checkCancellation()
            if let runningPaths, Self.isRunning(files[position].url, in: runningPaths) {
                files[position].isRunning = true
                files[position].evidence.append(.init(
                    kind: .running,
                    description: "A process is running from this path right now.",
                    weight: .moderate, origin: .processTable))
            }
            if !files[position].evidence.contains(where: { $0.kind == .sameBuild }),
               let match = recogniser.match(at: files[position].url) {
                files[position].evidence.append(.init(
                    kind: .sameBuild,
                    description: UninstallEvidenceKind.copyDescription(match),
                    weight: .strong, origin: .binaryAnalysis))
            }
            if let link = linked.first(where: { Self.covers(files[position].url, $0.path) }) {
                files[position].evidence.append(.init(
                    kind: .linkedBinary,
                    description: "The application's own executable links \(link.installName), which resolves here.",
                    weight: .strong, origin: .binaryAnalysis))
            }
            safety.annotate(&files[position])
        }
        var issues = scan.issues
        if recogniser.isPartial {
            issues.append("Some folders hold more files than were examined for copies of this application's own binaries, so that check is incomplete for them.")
        }
        scan = RelatedFileReport(files: files, issues: issues, scannedAt: scan.scannedAt,
                                 deniedLocations: scan.deniedLocations)

        return UninstallReport(
            application: application,
            related: scan,
            running: runningState(identity, files: files, paths: runningPaths),
            analyzedAt: Date()
        )
    }

    /// The recogniser the scan and the findings share.
    ///
    /// It is built from the binaries the bundle inspection already found. When that list is not
    /// available — the Uninstall section opened before the inspection finished — a bounded walk
    /// of the bundle stands in, so the evidence does not quietly disappear.
    private static func recogniser(binaries: [URL], bundle: URL) -> MachOBuildIndex {
        guard binaries.isEmpty else { return MachOBuildIndex(binaries: binaries) }
        var found: [URL] = []
        var files = 0
        let walker = FileManager.default.enumerator(at: bundle, includingPropertiesForKeys: [.isRegularFileKey, .isExecutableKey],
                                                    options: [.skipsHiddenFiles])
        while let url = walker?.nextObject() as? URL {
            files += 1
            if files > 60_000 || found.count > 2_000 { break }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isExecutableKey]),
                  values.isRegularFile == true,
                  values.isExecutable == true || ["dylib", "so"].contains(url.pathExtension.lowercased())
            else { continue }
            found.append(url)
        }
        return MachOBuildIndex(binaries: found)
    }

    /// Libraries the application loads from outside its own bundle.
    ///
    /// This is the dependency analysis answering an uninstall question. A leftover framework in
    /// `/Library/Frameworks` normally has only its name to argue for it; if the application's
    /// executable names it in a load command and that name resolves to this exact file, the
    /// connection is the app's own declaration rather than a resemblance.
    ///
    /// It is strong evidence, not decisive: a shared framework can be loaded by this application
    /// and still belong to another one, which is what the shared-use caveat is for. Apple's own
    /// locations are excluded, and only the main executable is read, so the cost is one parse.
    private static func linkedPathsOutsideBundle(_ identity: ApplicationIdentity) -> [(installName: String, path: String)] {
        guard let executable = (try? BundleMetadata.read(at: identity.bundleURL))?.executable else { return [] }
        let url = identity.bundleURL.appendingPathComponent("Contents/MacOS/\(executable)")
        guard let binary = try? MachOInspector.details(at: url), let slice = binary.primarySlice else { return [] }
        let inside = identity.bundleURL.standardizedFileURL.path + "/"
        return slice.dependencies.compactMap { dependency in
            guard let path = dependency.resolvedPath, !path.hasPrefix(inside),
                  !path.hasPrefix("/usr/"), !path.hasPrefix("/System/") else { return nil }
            return (dependency.installName, path)
        }
    }

    /// Whether a found file is, or contains, the file the executable actually loads.
    private static func covers(_ url: URL, _ path: String) -> Bool {
        let own = url.standardizedFileURL.path
        return path == own || path.hasPrefix(own + "/")
    }

    /// The bundle itself, reported as a finding so the footprint and the list agree.
    private func applicationFile(_ identity: ApplicationIdentity, bytes: Int64?) -> RelatedFile? {
        let url = identity.bundleURL
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return RelatedFile(
            id: url.standardizedFileURL.path,
            url: url,
            name: url.lastPathComponent,
            category: .application,
            evidence: [.init(kind: .applicationBundle,
                             description: "The application bundle itself, at \(RelatedFileScanner.displayPath(url)).",
                             weight: .decisive, origin: .bundleContents)],
            isDirectory: true,
            bytes: bytes,
            modificationDate: values?.contentModificationDate,
            ownerBundleIdentifier: identity.bundleIdentifier
        )
    }

    private func runningState(_ identity: ApplicationIdentity, files: [RelatedFile],
                              paths: [String]?) -> RunningState {
        guard let paths else { return .unknown }
        let prefix = identity.bundleURL.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        return RunningState(
            isKnown: true,
            applicationProcessCount: paths.count { $0.hasPrefix(prefix) },
            runningComponents: files.filter(\.isRunning).map(\.name)
        )
    }

    /// Whether a running executable is this path or sits inside it.
    private static func isRunning(_ url: URL, in paths: [String]) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return paths.contains { $0 == path || $0.hasPrefix(path + "/") }
    }
}
