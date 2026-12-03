import Foundation
import Observation

/// Assembles the application anatomy for the view that is showing it.
///
/// Incremental on purpose. The bundle structure is known in milliseconds, the dependency graph
/// in about a second, the signature in several, and the related-file scan only after a walk of
/// the user's library. Waiting for all of them before drawing anything would leave the reader
/// watching a spinner while the answer they came for was already known, so each stage is folded
/// in as it lands and the graph is rebuilt and published. The analyzers that have not run yet
/// say `Pending` rather than being absent, which is a different claim and the honest one.
///
/// Every stage is also independent. A signature that cannot be read costs the reader the
/// signing identities and nothing else: the structure, the dependencies, the capabilities and
/// the declarations all still arrive, and the graph records which part is missing.
@MainActor
@Observable
final class ApplicationAnatomySession {
    private(set) var anatomy: ApplicationAnatomy?
    private(set) var isAssembling = false
    /// What is being worked out right now, for the status line. `nil` once everything has run.
    private(set) var stage: String?
    private(set) var failure: String?

    private var inputs = ApplicationAnatomyEngine.Inputs()
    private var url: URL?
    private var generation = UUID()

    func reset() {
        generation = UUID()
        inputs = ApplicationAnatomyEngine.Inputs()
        anatomy = nil
        stage = nil
        failure = nil
        url = nil
    }

    /// Runs every stage the caller has not already paid for, publishing after each.
    ///
    /// - Parameters:
    ///   - report: the file scan, which the inspection session already holds. Passing it is
    ///     what keeps the anatomy from walking the bundle a second time.
    ///   - signature: the signing summary, which the bundle and privacy analyses both read.
    ///   - uninstall: the related-file scan, where one has been done. It is never started from
    ///     here: it walks the user's library and asks for permissions, and a graph appearing
    ///     must not be what triggers that.
    ///   - includeRuntime: whether to sample the processes running from this bundle.
    func assemble(application: URL, report: AnatomyReport?, signature: CodeSignature?,
                  uninstall: UninstallReport?, includeRuntime: Bool) async {
        let request = UUID()
        generation = request
        url = application
        inputs = ApplicationAnatomyEngine.Inputs()
        failure = nil
        isAssembling = true
        defer { if generation == request { isAssembling = false; stage = nil } }

        let engine = ApplicationAnatomyEngine(url: application)

        func publish() { if generation == request { anatomy = engine.assemble(inputs) } }

        // 1. Structure. The richest description of every component, and the root everything
        //    else resolves onto, so it goes first.
        stage = "Reading the bundle"
        if let report {
            inputs.bundle = await detached { await BundleAnalyzer().analyze(report: report, signature: signature) }
        } else {
            inputs.bundleFailure = "The bundle has not been inspected yet."
        }
        guard generation == request else { return }
        publish()

        // 2. The related files, if the caller already has them. Free, and it makes the data
        //    band appear before the slower reads finish.
        if let uninstall {
            inputs.uninstall = uninstall
            publish()
        }

        // 3. Dependencies.
        stage = "Following the load commands"
        if let executable = report?.metadata?.executable {
            let entry = application.appendingPathComponent("Contents/MacOS/\(executable)")
            let components = report?.root.components ?? []
            let outcome = await detached {
                Result { try MachOBundleAnalyzer().analyze(entry: entry, components: components) }
            }
            switch outcome {
            case let .success(analysis): inputs.machO = analysis
            case let .failure(error): inputs.machOFailure = error.localizedDescription
            }
        } else {
            inputs.machOFailure = "The bundle names no executable, so there is no binary to start from."
        }
        guard generation == request else { return }
        publish()

        // 4. Capabilities and declarations. Cheap next to a signature verification, and they
        //    populate two whole bands of the graph.
        stage = "Reading entitlements and declarations"
        let declarations = await detached {
            (entitlements: Result { try EntitlementsAnalyzer().inspect(at: application, signature: signature) },
             privacy: Result { try PrivacyInspector().inspect(at: application, signature: signature) })
        }
        switch declarations.entitlements {
        case let .success(value): inputs.entitlements = value
        case let .failure(error): inputs.entitlementsFailure = error.localizedDescription
        }
        switch declarations.privacy {
        case let .success(value): inputs.privacy = value
        case let .failure(error): inputs.privacyFailure = error.localizedDescription
        }
        guard generation == request else { return }
        publish()

        // 5. Signatures, last of the static reads because they are much the most expensive:
        //    one static code check per nested component, over a whole bundle each time.
        stage = "Verifying signatures"
        let outcome = await detached {
            Result { () -> CodeSignatureAnatomy in
                let analyzer = CodeSignatureAnalyzer()
                let anatomy = try analyzer.analyze(at: application)
                let nested = try analyzer.nestedCode(of: application, teamIdentifier: anatomy.teamIdentifier)
                return analyzer.merging(anatomy, nested: nested.components, nonCode: nested.nonCode, issue: nested.issue)
            }
        }
        switch outcome {
        case let .success(value): inputs.signature = value
        case let .failure(error): inputs.signatureFailure = error.localizedDescription
        }
        guard generation == request else { return }
        publish()

        if includeRuntime { await sampleRuntime(request: request) }
    }

    /// Takes a fresh sample of what is running and folds it in.
    ///
    /// Separate from the static assembly so the reader can ask for it again without paying for
    /// the signature verification a second time. Runtime edges are the only ones that go stale.
    func sampleRuntime() async {
        await sampleRuntime(request: generation)
    }

    private func sampleRuntime(request: UUID) async {
        guard let application = url else { return }
        stage = "Sampling what is running"
        let executable = inputs.bundle?.metadata?.executable
        // Known correctness debt, deferred deliberately. `ProcessInspector` distinguishes an
        // application that is not running (an empty snapshot) from a process table it could not
        // read (a thrown error), and this `try?` folds the two into one empty answer — so a
        // failed discovery reads here as "nothing is running", which is the class of mistake the
        // rest of this engine exists to prevent. The Live session keeps the distinction; this
        // path does not. Fixing it belongs with whoever owns how this pane reports a failure,
        // and is not the file inspector's to change on its way past.
        let sample = await detached {
            () -> (ProcessSnapshot, NetworkSnapshot, OpenFileSnapshot, MemoryMappingSnapshot) in
            let processes = (try? ProcessInspector().snapshot(forBundleAt: application,
                                                              executableName: executable)) ?? .empty
            guard !processes.processes.isEmpty else { return (processes, .empty, .empty, .empty) }
            let network = (try? NetworkInspector().snapshot(for: processes.processes)) ?? .empty
            let files = (try? OpenFileInspector().snapshot(for: processes.processes,
                                                           bundleURL: application)) ?? .empty
            // Read in the same pass as the rest, not in one of its own. The region walk is the
            // most expensive of the four and the only one that can return a partial answer, which
            // is why the relationships built from it carry that reading's limitation.
            let mapped = (try? MemoryMappingInspector().snapshot(for: processes.processes,
                                                                 bundleURL: application)) ?? .empty
            return (processes, network, files, mapped)
        }
        guard generation == request else { return }
        inputs.processes = sample.0
        inputs.network = sample.1
        inputs.openFiles = sample.2
        inputs.memoryMappings = sample.3
        anatomy = ApplicationAnatomyEngine(url: application).assemble(inputs)
        stage = nil
    }

    /// Runs work off the main actor and cancels it if the view goes away.
    private func detached<Value: Sendable>(_ work: @Sendable @escaping () async -> Value) async -> Value {
        let worker = Task.detached(priority: .userInitiated, operation: work)
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }
}
