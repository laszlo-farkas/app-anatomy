import Foundation

/// `appanatomy` — the signature and privacy inspectors without the window.
///
/// Two commands, and the difference between them is who is reading. `inspect` prints what the
/// signature says, or what the application declares about private data, for a person or for a
/// script that wants the whole report. `verify` states expectations and exits non-zero when they
/// are not met, for a pipeline that is about to ship a build and needs a yes or a no.
///
/// The same engine answers both, and it is the same one the application uses: the tool is
/// compiled from `AppAnatomy/Engine` rather than from a copy of it, the way the verification and
/// smoke tools in `scripts/` are. A rule that holds on somebody's Mac holds in continuous
/// integration, because there is only one implementation of it.
///
/// What is left in this file is input and output. Parsing, the policy and the exit statuses live
/// in `SignatureCommandLine` and `SignaturePolicy`, where they are covered by tests — a tool
/// whose contract is its exit status should not have that contract sitting in a file nothing
/// can run.
@main
struct AppAnatomyCLI {
    static func main() {
        let command: SignatureCommandLine.Command
        do {
            command = try SignatureCommandLine.parse(Array(CommandLine.arguments.dropFirst()))
        } catch {
            complain(error.localizedDescription)
            exit(SignatureCommandLine.Status.badInput)
        }

        switch command {
        case .help:
            print(SignatureCommandLine.usage)
            exit(SignatureCommandLine.Status.ok)
        case .version:
            print("appanatomy \(SignatureCommandLine.version)")
            exit(SignatureCommandLine.Status.ok)
        case let .inspect(path, subject, format, includeNested, gatekeeper, onlineTrust, hash):
            switch subject {
            case .signature:
                let anatomy = analyse(path, includeNested: includeNested,
                                      gatekeeper: gatekeeper, onlineTrust: onlineTrust)
                report(anatomy, as: format)
            case .privacy:
                report(privacy(path), as: format)
            case .entitlements:
                report(entitlements(path), as: format)
            case .bundle:
                let anatomy = bundle(path)
                report(anatomy, as: format, digests: hash ? digests(of: anatomy) : [:])
            case .anatomy:
                report(applicationAnatomy(path), as: format)
            }
            exit(SignatureCommandLine.Status.ok)
        case let .network(path, seconds, interval, format, resolveHostnames):
            watchNetwork(path, seconds: seconds, interval: interval, format: format,
                         resolveHostnames: resolveHostnames)
            exit(SignatureCommandLine.Status.ok)
        case let .files(path, format):
            readOpenFiles(path, format: format)
            exit(SignatureCommandLine.Status.ok)
        case let .verify(path, policy, privacyPolicy, entitlementPolicy, format):
            // Two subjects, one result: a pipeline wants one pass or fail, with every check that
            // was asked for listed in it.
            var checks: [SignaturePolicy.Check] = []
            var subject = URL(fileURLWithPath: path).lastPathComponent
            if SignatureCommandLine.needsSignature(command) {
                let anatomy = analyse(path, includeNested: SignatureCommandLine.needsNestedCode(command),
                                      gatekeeper: false, onlineTrust: false)
                let result = policy.evaluate(anatomy)
                subject = result.subject
                checks += result.checks
            }
            if SignatureCommandLine.needsEntitlements(command) {
                let result = entitlementPolicy.evaluate(entitlements(path))
                subject = result.subject
                checks += result.checks
            }
            if SignatureCommandLine.needsPrivacy(command) {
                let result = privacyPolicy.evaluate(privacy(path))
                subject = result.subject
                checks += result.checks
            }
            let result = SignaturePolicy.Result(subject: subject, checks: checks, evaluatedAt: Date())
            report(result, as: format)
            exit(result.passed ? SignatureCommandLine.Status.ok : SignatureCommandLine.Status.policyFailed)
        }
    }

    // MARK: - Open files

    /// Reads one application's open files and prints them.
    ///
    /// The same engine the pane uses: `ProcessInspector` decides which processes belong to the
    /// application and why, and `OpenFileInspector` reads their descriptors. A pipeline and a
    /// person get the same answer with the same limits attached.
    ///
    /// Exit status is about whether the *reading* could be produced, not about what it found.
    /// A refused helper, an application that is not running, and an application holding nothing
    /// open are all successful readings that say so precisely — turning any of them into a
    /// failure would make a correct report look like a broken tool, and would push a script
    /// towards treating "partial" as "try again".
    private static func readOpenFiles(_ path: String, format: SignatureCommandLine.Format) {
        guard format != .dot else { unsupportedDOT("an open-files reading") }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { fail("No such file: \(url.path)") }

        let report = try? AnatomyEngine().inspect(at: url)
        let executable = report?.metadata?.executable
        let bundleIdentifier = report?.metadata?.identifier
        let identity = ApplicationIdentity(
            bundleURL: url, bundleIdentifier: bundleIdentifier,
            names: [url.deletingPathExtension().lastPathComponent, executable].compactMap { $0 }
        ).readingComponentsFromBundle()

        let started = Date()
        let processes: ProcessSnapshot
        do {
            processes = try ProcessInspector().snapshot(for: identity, executableName: executable)
        } catch {
            // The process table itself could not be read, which is not the same as an
            // application that is not running and is the one case here that is a real failure.
            fail("The process table could not be read: \(error.localizedDescription)")
        }

        let snapshot: OpenFileSnapshot
        // The same processes, asked the second question of the same domain: what they hold open
        // and what they have mapped are two readings of one subject, so one command reports both.
        let mappings: MemoryMappingSnapshot
        if processes.processes.isEmpty {
            // Not running. A reading with no subject, said as such rather than as no files.
            snapshot = OpenFileSnapshot(applicationURL: url, readings: [],
                                        startedAt: started, completedAt: Date())
            mappings = MemoryMappingSnapshot(applicationURL: url, readings: [],
                                             startedAt: started, completedAt: Date())
        } else {
            do {
                snapshot = try OpenFileInspector().snapshot(for: processes.processes, bundleURL: url)
                mappings = try MemoryMappingInspector().snapshot(for: processes.processes,
                                                                 bundleURL: url)
            } catch {
                fail("The open files could not be read: \(error.localizedDescription)")
            }
        }

        switch format {
        case .json:
            do { print(try OpenFileExport.json(snapshot, application: url,
                                               bundleIdentifier: bundleIdentifier,
                                               mappings: mappings)) }
            catch { fail("The reading could not be written as JSON: \(error.localizedDescription)") }
        case .markdown:
            print(OpenFileExport.markdown(snapshot, application: url, mappings: mappings))
        case .text, .dot:
            printOpenFiles(snapshot, application: url, mappings: mappings)
        }
    }

    /// The mapping reading in the text output: the second half of one filesystem question.
    private static func printMappings(_ snapshot: MemoryMappingSnapshot, openFiles: OpenFileSnapshot) {
        print("")
        print("Memory Mappings")
        guard snapshot.hasRunningProcesses else {
            print("  No running process of this application was found to inspect.")
            return
        }
        let objects = snapshot.objectCount
        let inspected = snapshot.coverage.inspectedProcessCount
        print("  \(objects) filesystem \(objects == 1 ? "object" : "objects") observed mapped into memory across \(snapshot.regionCount) \(snapshot.regionCount == 1 ? "region" : "regions") in \(inspected) inspected \(inspected == 1 ? "process" : "processes").")
        print("  A mapping says the file is in the process's address space. It does not say the process read it, wrote it or needs it.")
        print("  \(snapshot.coverage.summary)")
        if snapshot.anonymousRegionCount > 0 {
            print("  \(snapshot.anonymousRegionCount) further regions have no file behind them and are counted rather than listed.")
        }
        if snapshot.unidentifiedRegionCount > 0 {
            print("  \(snapshot.unidentifiedRegionCount) region(s) carry a path with no filesystem identity and are counted rather than listed.")
        }
        for reading in snapshot.incompleteReadings {
            print("  \(reading.endedEarly ?? "")")
        }
        for record in snapshot.objects.prefix(40) {
            let open = openFiles.objects.first { $0.object == record.object }?.descriptorCount
            let alsoOpen = open.map { ", also held open with \($0) descriptor\($0 == 1 ? "" : "s")" } ?? ""
            print("  \(record.name) — \(record.regionCount) region\(record.regionCount == 1 ? "" : "s") in \(record.processCount) process\(record.processCount == 1 ? "" : "es"), \(MemoryMappingsPresentation.addressSpaceDescription(record.mappedAddressSpace))\(alsoOpen)")
            print("      \(record.displayPath)")
        }
        if snapshot.objects.count > 40 {
            print("  … \(snapshot.objects.count - 40) more. Use --json for all of them.")
        }
    }

    /// The default rendering: what a person running this in a terminal wants to see.
    private static func printOpenFiles(_ snapshot: OpenFileSnapshot, application: URL,
                                       mappings: MemoryMappingSnapshot? = nil) {
        let name = application.deletingPathExtension().lastPathComponent
        print("\(name) — Open Files")
        print("")
        guard snapshot.hasRunningProcesses else {
            print("No running process of this application was found to inspect.")
            return
        }
        let objects = snapshot.objectCount
        let inspected = snapshot.coverage.inspectedProcessCount
        print("\(objects) filesystem \(objects == 1 ? "object" : "objects") observed open across \(inspected) inspected \(inspected == 1 ? "process" : "processes").")
        print(snapshot.coverage.summary)
        print("")

        var byRelationship: [FileRelationship: [OpenFileRecord]] = [:]
        for record in snapshot.objects {
            byRelationship[record.observedPaths.first?.relationship ?? .unknown, default: []]
                .append(record)
        }
        for relationship in FileRelationship.allCases {
            guard let group = byRelationship[relationship], !group.isEmpty else { continue }
            print("\(relationship.rawValue) (\(group.count))")
            for record in group {
                let modes = Set(record.descriptors.compactMap(\.access.value))
                let access = modes.count == 1 ? (modes.first?.rawValue ?? "—")
                    : (modes.isEmpty ? "—" : "Mixed")
                var notes = ["\(record.processCount)p", "\(record.descriptorCount)fd", access]
                if record.isDeletedButOpen { notes.append("deleted, still open") }
                print("  \(record.displayPath)  [\(notes.joined(separator: " · "))]")
            }
            print("")
        }

        if !snapshot.absentReadings.isEmpty {
            print("Not inspected:")
            for reading in snapshot.absentReadings {
                guard let absence = reading.descriptors.absence else { continue }
                print("  \(reading.processName) (PID \(reading.process.pid)) — \(absence.label). \(absence.explanation)")
            }
            print("")
        }

        let capability = OpenFileCapability.report(for: snapshot)
        let unobserved = capability.unobserved
        if !unobserved.isEmpty {
            print("Not inspected by this tool:")
            for feature in unobserved {
                let count = feature.observedCount.map { " (\($0))" } ?? ""
                print("  \(feature.name): \(feature.state.label)\(count)")
            }
        }
        if let mappings { printMappings(mappings, openFiles: snapshot) }
    }

    // MARK: - Network

    /// Watches one application's sockets and prints the session.
    ///
    /// The same engine the pane uses: `ProcessInspector` decides which processes belong to the
    /// application and why, `NetworkInspector` reads their sockets, and `NetworkSessionRecorder`
    /// turns the samples into a session. A pipeline and a person therefore get the same answer,
    /// with the same limits attached to it.
    private static func watchNetwork(_ path: String, seconds: Double, interval: Double,
                                     format: SignatureCommandLine.Format,
                                     resolveHostnames: Bool) {
        guard format != .dot else { unsupportedDOT("a network session") }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { fail("No such file: \(url.path)") }

        let report = try? AnatomyEngine().inspect(at: url)
        let executable = report?.metadata?.executable
        let bundleIdentifier = report?.metadata?.identifier
        let identity = ApplicationIdentity(
            bundleURL: url, bundleIdentifier: bundleIdentifier,
            names: [url.deletingPathExtension().lastPathComponent, executable].compactMap { $0 }
        ).readingComponentsFromBundle()

        var recorder = NetworkSessionRecorder()
        let resolver = NetworkHostResolver()
        let deadline = Date().addingTimeInterval(seconds)
        var snapshot = NetworkSnapshot.empty
        var signature: CodeSignature?
        repeat {
            do {
                let processes = try ProcessInspector().snapshot(for: identity, executableName: executable)
                snapshot = try NetworkInspector().snapshot(for: processes.processes)
                recorder.ingest(snapshot, processes: processes)
            } catch {
                complain("A sample could not be read: \(error.localizedDescription)")
            }
            if Date() < deadline { Thread.sleep(forTimeInterval: interval) }
        } while Date() < deadline

        if resolveHostnames {
            // Explicit, and only for the addresses with no name. The lookups are awaited here
            // because a tool that exits before its answers arrive has not asked anything.
            let pending = recorder.unresolvedAddresses
            let group = DispatchGroup()
            group.enter()
            let found = UncheckedBox<[String: HostnameResolution]>([:])
            Task {
                found.value = await resolver.resolve(pending)
                group.leave()
            }
            group.wait()
            for (address, resolution) in found.value { recorder.note(resolution, for: address) }
        }

        signature = try? SecurityInspector().inspect(at: url)
        let capability = NetworkCapability.read(signature)
        let features = NetworkFeatureReport.detect(snapshot: snapshot, resolvesHostnames: resolveHostnames)
        switch format {
        case .json:
            print(NetworkExport.json(recorder, application: url, bundleIdentifier: bundleIdentifier,
                                     capability: capability, features: features, state: .stopped))
        case .markdown, .text:
            print(NetworkExport.markdown(recorder, application: url,
                                         bundleIdentifier: bundleIdentifier, capability: capability,
                                         features: features, state: .stopped))
        case .dot:
            break
        }
    }

    /// A box for one value crossing a `DispatchGroup`, which has no typed result of its own.
    private final class UncheckedBox<Value>: @unchecked Sendable {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    // MARK: - Output

    /// `--dot` only means something for the anatomy graph.
    ///
    /// Printing text instead would be the wrong kindness: a pipeline that asked for DOT and got
    /// prose would fail somewhere further along, with nothing to say which flag was ignored.
    private static func unsupportedDOT(_ subject: String) -> Never {
        complain("--dot describes a graph, and \(subject) is not one. Use --anatomy for the graph, or --json for \(subject).")
        exit(SignatureCommandLine.Status.badInput)
    }

    private static func report(_ anatomy: CodeSignatureAnatomy, as format: SignatureCommandLine.Format) {
        switch format {
        case .json:
            do { print(try CodeSignatureExport.json(anatomy)) }
            catch {
                complain("The report could not be encoded: \(error.localizedDescription)")
                exit(SignatureCommandLine.Status.badInput)
            }
        case .markdown:
            print(CodeSignatureExport.markdown(anatomy))
        case .dot: unsupportedDOT("a signature report")
        case .text:
            print(CodeSignatureExport.summary(anatomy))
            guard !anatomy.observations.isEmpty else { return }
            print("")
            print("Observations (worth knowing, not faults):")
            for observation in anatomy.observations {
                print("  [\(observation.tone.rawValue)] \(observation.title) — \(observation.evidence)")
            }
        }
    }

    private static func report(_ inspection: PrivacyInspection, as format: SignatureCommandLine.Format) {
        switch format {
        case .json:
            do { print(try PrivacyExport.json(inspection)) }
            catch {
                complain("The report could not be encoded: \(error.localizedDescription)")
                exit(SignatureCommandLine.Status.badInput)
            }
        case .markdown:
            print(PrivacyExport.markdown(inspection))
        case .dot: unsupportedDOT("a privacy report")
        case .text:
            print(PrivacyExport.summary(inspection))
            guard !inspection.observations.isEmpty else { return }
            print("")
            print("Observations (worth knowing, not faults):")
            for observation in inspection.observations {
                print("  [\(observation.tone.rawValue)] \(observation.title) — \(observation.evidence)")
            }
        }
    }

    private static func report(_ inspection: EntitlementsInspection, as format: SignatureCommandLine.Format) {
        switch format {
        case .json:
            do { print(try EntitlementsExport.json(inspection)) }
            catch {
                complain("The report could not be encoded: \(error.localizedDescription)")
                exit(SignatureCommandLine.Status.badInput)
            }
        case .markdown:
            print(EntitlementsExport.markdown(inspection))
        case .dot: unsupportedDOT("an entitlements report")
        case .text:
            print(EntitlementsExport.text(inspection))
        }
    }

    private static func report(_ result: SignaturePolicy.Result, as format: SignatureCommandLine.Format) {
        guard format != .json else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(result) { print(String(decoding: data, as: UTF8.self)) }
            return
        }
        print("\(result.subject): \(result.summary)")
        for check in result.checks {
            print("  \(check.passed ? "pass" : "FAIL")  \(check.name) — expected \(check.expected), found \(check.actual)")
        }
    }

    // MARK: - Analysis

    private static func analyse(_ path: String, includeNested: Bool,
                                gatekeeper: Bool, onlineTrust: Bool) -> CodeSignatureAnatomy {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { fail("No such file: \(url.path)") }
        let analyzer = CodeSignatureAnalyzer()
        var anatomy: CodeSignatureAnatomy
        do { anatomy = try analyzer.analyze(at: url) }
        catch { fail("The signature could not be read: \(error.localizedDescription)") }

        if includeNested, let nested = try? analyzer.nestedCode(of: url, teamIdentifier: anatomy.teamIdentifier) {
            anatomy = analyzer.merging(anatomy, nested: nested.components, nonCode: nested.nonCode,
                                       issue: nested.issue)
        }
        if gatekeeper { anatomy = anatomy.with(gatekeeper: GatekeeperAssessment.assess(at: url)) }
        if onlineTrust { anatomy = anatomy.with(onlineTrust: OnlineTrustCheck.evaluate(at: url)) }
        return anatomy
    }

    private static func privacy(_ path: String) -> PrivacyInspection {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { fail("No such file: \(url.path)") }
        do { return try PrivacyInspector().inspect(at: url) }
        catch { fail("The privacy metadata could not be read: \(error.localizedDescription)") }
    }

    private static func entitlements(_ path: String) -> EntitlementsInspection {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { fail("No such file: \(url.path)") }
        do { return try EntitlementsAnalyzer().inspect(at: url) }
        catch { fail("The entitlements could not be read: \(error.localizedDescription)") }
    }

    /// The bundle analysis, built from the same engine the application uses.
    ///
    /// `AnatomyEngine` and `BundleAnalyzer` are the same types the window drives; the tool is
    /// compiled from `AppAnatomy/Engine` rather than from a copy of it, so a fact that holds in
    /// the interface holds in a pipeline. The signature is read first because the identifier
    /// comparison needs it, and a failure to read it is not fatal: an unsigned or unreadable
    /// bundle still has a structure worth printing.
    private static func bundle(_ path: String) -> BundleAnatomy {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { fail("No such file: \(url.path)") }
        let report: AnatomyReport
        do { report = try AnatomyEngine().inspect(at: url) }
        catch { fail("The bundle could not be read: \(error.localizedDescription)") }
        let signature = try? SecurityInspector().inspect(at: url)
        // The analyser is asynchronous because the interface needs it to be; a command-line
        // tool has nothing else to do while it runs, so it waits here rather than complicating
        // the engine with a second, synchronous path that could drift from the first.
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: BundleAnatomy?
        Task {
            result = await BundleAnalyzer().analyze(report: report, signature: signature)
            semaphore.signal()
        }
        semaphore.wait()
        guard let result else { fail("The bundle analysis did not complete.") }
        return result
    }

    /// The whole application as one graph, built from the same engine the window drives.
    ///
    /// Runtime is left out. A graph printed into a report should describe the application
    /// rather than the minute the report was made, and a pipeline running on a build machine
    /// has nothing of this application running on it to observe anyway.
    private static func applicationAnatomy(_ path: String) -> ApplicationAnatomy {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { fail("No such file: \(url.path)") }
        // The engine is asynchronous because the interface needs it to be; a command-line tool
        // has nothing else to do while it runs, so it waits here rather than growing a second
        // synchronous path that could drift from the first.
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: ApplicationAnatomy?
        Task {
            result = try? await ApplicationAnatomyEngine(url: url).inspect()
            semaphore.signal()
        }
        semaphore.wait()
        guard let result else { fail("The application anatomy could not be assembled.") }
        return result
    }

    private static func report(_ anatomy: ApplicationAnatomy, as format: SignatureCommandLine.Format) {
        switch format {
        case .json:
            print(ApplicationAnatomyExport.json(anatomy))
        case .dot:
            print(ApplicationAnatomyExport.graphviz(anatomy))
        case .markdown, .text:
            // One rendering for both: the Markdown is already the plain-text shape a person
            // reads, and a third near-identical formatter would be three places to keep true.
            print(ApplicationAnatomyExport.markdown(anatomy))
        }
    }

    private static func report(_ anatomy: BundleAnatomy, as format: SignatureCommandLine.Format,
                               digests: [String: BundleContentHash.Digest] = [:]) {
        switch format {
        case .json:
            do { print(try BundleExport.json(anatomy, digests: digests)) }
            catch {
                complain("The report could not be encoded: \(error.localizedDescription)")
                exit(SignatureCommandLine.Status.badInput)
            }
        case .dot: unsupportedDOT("a bundle report")
        case .markdown, .text:
            // One rendering for both: the Markdown is already the plain-text shape a person
            // reads, and a third near-identical formatter would be three places to keep true.
            print(BundleExport.markdown(anatomy))
            guard !digests.isEmpty else { return }
            print("")
            print("## Content Digests")
            print("")
            for component in anatomy.components.sorted(by: { $0.id < $1.id }) {
                guard let digest = digests[component.id] else { continue }
                print("- `\(digest.hex)`  \(component.id)\(digest.isPartial ? "  (partial)" : "")")
            }
        }
    }

    /// SHA-256 for every component, for `--hash`.
    ///
    /// Opt-in because it reads every byte of the bundle. What it is for: proving a build is
    /// reproducible, or that the copy on one machine is the copy that was shipped.
    private static func digests(of anatomy: BundleAnatomy) -> [String: BundleContentHash.Digest] {
        var result: [String: BundleContentHash.Digest] = [:]
        for component in anatomy.components {
            guard let digest = try? BundleContentHash.component(at: component.url) else { continue }
            result[component.id] = digest
        }
        return result
    }

    private static func complain(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    private static func fail(_ message: String) -> Never {
        complain(message)
        exit(SignatureCommandLine.Status.badInput)
    }
}
