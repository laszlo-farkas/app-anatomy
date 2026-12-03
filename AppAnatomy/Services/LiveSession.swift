import AppKit
import Foundation
import Observation

/// The application a live session is watching, and everything the resolver needs to recognise
/// its components. Cheap to build on the main actor; the disk reads it implies happen in the
/// sampling task.
struct LiveTarget: Equatable, Sendable {
    let url: URL
    let name: String
    let bundleIdentifier: String?
    let executableName: String?
    let teamIdentifier: String?

    init(url: URL, name: String, bundleIdentifier: String? = nil,
         executableName: String? = nil, teamIdentifier: String? = nil) {
        self.url = url
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.executableName = executableName
        self.teamIdentifier = teamIdentifier
    }

    init(_ application: InstalledApplication, executableName: String? = nil,
         teamIdentifier: String? = nil) {
        self.init(url: application.url, name: application.name,
                  bundleIdentifier: application.bundleIdentifier,
                  executableName: executableName, teamIdentifier: teamIdentifier)
    }
}

/// Restarts a sampling loop when the application changes or continuous refresh is switched.
///
/// Without the refresh flag in the identity, turning the switch off ends the loop and turning
/// it back on never revives it, because the task's identity never changed. The interval is in
/// the key as well, so a session that slows down when the window loses focus actually slows
/// down instead of waiting for the next application.
struct SamplingKey: Equatable {
    let application: URL
    let continuous: Bool
    var interval: Duration = .seconds(2)
}

/// Watches one application while somebody is looking at it.
///
/// Sampling happens off the main actor behind a request generation, so a superseded sample
/// never publishes after the user selects another application. What each sample means — what
/// started, what exited, what the totals are — is worked out by `LiveAnatomyRecorder`, which
/// has no user interface and no system calls in it and can therefore be tested directly.
///
/// Two deliberate restraints, from §21 and §27 of the brief. Nothing is watched in the
/// background: a live session exists while somebody has it open and ends when they stop it.
/// And the pace is set by whether the window is in front, because a developer tool that keeps
/// a laptop's fans running while it sits behind Xcode is a tool people quit.
@MainActor
@Observable
final class LiveSession {
    private(set) var recorder = LiveAnatomyRecorder()
    private(set) var network = NetworkSnapshot.empty
    /// What the network session has seen over time, as opposed to what is open right now.
    private(set) var networkRecorder = NetworkSessionRecorder()
    private(set) var openFiles = OpenFileSnapshot.empty
    /// The files these processes have mapped into their virtual memory. Read in the same pass as
    /// the descriptors, because both answer "which filesystem objects is this application holding
    /// right now" and two passes would describe two different moments.
    private(set) var memoryMappings = MemoryMappingSnapshot.empty
    private(set) var failure: String?
    private(set) var isSampling = false
    /// Off by default: a reverse lookup sends an observed address to a name server, which is a
    /// thing a reader should ask for rather than a thing a pane does while they read it.
    var resolvesHostnames = false
    private(set) var isResolvingHostnames = false
    /// Set when the reader started an explicit inspection session rather than a single sample.
    private(set) var isInspecting = false
    /// The moment `Launch & Inspect` opened the application, so the wait for its first process
    /// can be told apart from an application that simply is not running.
    private(set) var launchedAt: Date?

    private var generation = UUID()
    /// The resolved identity, including the identifiers the bundle declares. Built once per
    /// application because it costs a handful of property-list reads.
    private var identity: (target: LiveTarget, value: ApplicationIdentity)?
    private let resolver = NetworkHostResolver()
    /// How many network events have already been folded into the session timeline.
    private var forwardedNetworkEvents = 0

    // MARK: Reading

    var processes: ProcessSnapshot { recorder.current }
    var state: ApplicationRunState { recorder.state }
    var isRunning: Bool { recorder.state.isRunning }
    /// False until the first sample completes, so "not running" is never shown prematurely.
    var hasSampled: Bool { recorder.hasSampled }
    var aggregate: RuntimeAggregate { recorder.aggregate }
    var cpuSeries: [Double] { recorder.cpuSeries }
    var memorySeries: [Double] { recorder.memorySeries }

    func cpuPercentage(for process: RunningProcess) -> Double? {
        recorder.cpuPercentage(for: process)
    }

    // MARK: Network reading

    /// What the network capture is doing, which is not what the application is doing.
    ///
    /// A refused sample is reported as restricted rather than as an empty one, because "the
    /// kernel would not say" and "there was nothing" are different answers and only one of them
    /// is about the application.
    var networkCaptureState: NetworkCaptureState {
        if failure != nil { return .unavailable }
        if networkRecorder.isPaused { return .paused }
        if !networkRecorder.hasSampled { return .stopped }
        if network.isRestricted { return .permissionRequired }
        return .monitoring
    }

    var networkFeatures: NetworkFeatureReport {
        .detect(snapshot: network, resolvesHostnames: resolvesHostnames)
    }

    /// Whether the application is still opening, which is a fair thing to say for a few
    /// seconds after launching it and a misleading thing to say for ever.
    var isAwaitingLaunch: Bool {
        guard let launchedAt else { return false }
        return recorder.current.isEmpty && Date().timeIntervalSince(launchedAt) < 20
    }

    // MARK: Session control

    func startInspection() {
        isInspecting = true
        recorder.start()
    }

    /// Ends the monitoring. The application is not touched: this stops the watching, and §30
    /// of the brief is emphatic that the two must not be the same button.
    func stopInspection() {
        isInspecting = false
        recorder.stop()
    }

    func reset() {
        generation = UUID()
        recorder.reset()
        network = .empty
        networkRecorder.reset()
        forwardedNetworkEvents = 0
        openFiles = .empty
        memoryMappings = .empty
        failure = nil
        isInspecting = false
        launchedAt = nil
        identity = nil
        Task { [resolver] in await resolver.clear() }
    }

    // MARK: Network session control
    //
    // Pausing the capture and clearing what it gathered are separate acts, per §58 and §59.
    // Clearing while monitoring continues is a reasonable thing to want; a Clear button that
    // silently stopped the watching would lose the very connections somebody cleared to see.

    func pauseNetworkCapture() { networkRecorder.pause() }

    func resumeNetworkCapture() { networkRecorder.resume() }

    func clearNetworkSession() {
        networkRecorder.clear()
        forwardedNetworkEvents = 0
    }

    /// Puts names to the addresses seen so far, when the reader has asked for it.
    ///
    /// Explicit, and only for addresses with no name yet. Nothing is looked up twice, and
    /// nothing is looked up at all while the switch is off.
    func resolveHostnames() async {
        guard resolvesHostnames, !isResolvingHostnames else { return }
        let pending = networkRecorder.unresolvedAddresses
        guard !pending.isEmpty else { return }
        isResolvingHostnames = true
        defer { isResolvingHostnames = false }
        let found = await resolver.resolve(pending)
        for (address, resolution) in found { networkRecorder.note(resolution, for: address) }
    }

    // MARK: Sampling

    func sampleProcesses(_ target: LiveTarget) async {
        await sample(target, includingSockets: false)
    }

    func sampleProcessesAndNetwork(_ target: LiveTarget) async {
        await sample(target, includingSockets: true)
    }

    func sampleProcessesAndFiles(_ target: LiveTarget) async {
        await sample(target, includingSockets: false, includingFiles: true)
    }

    /// Everything at once, for the summary inspector, which shows all of it side by side.
    func sampleEverything(_ target: LiveTarget) async {
        await sample(target, includingSockets: true, includingFiles: true)
    }

    private func sample(_ target: LiveTarget, includingSockets: Bool,
                        includingFiles: Bool = false) async {
        let request = UUID()
        generation = request
        isSampling = true
        defer { if generation == request { isSampling = false } }

        let known = identity?.target == target ? identity?.value : nil
        let worker = Task.detached(priority: .userInitiated) {
            () -> (ApplicationIdentity, ProcessSnapshot, NetworkSnapshot, OpenFileSnapshot,
                   MemoryMappingSnapshot) in
            let identity = known ?? ApplicationIdentity(
                bundleURL: target.url, bundleIdentifier: target.bundleIdentifier,
                names: [target.name, target.executableName,
                        target.url.deletingPathExtension().lastPathComponent].compactMap { $0 },
                teamIdentifier: target.teamIdentifier
            ).readingComponentsFromBundle()
            let processes = try ProcessInspector().snapshot(for: identity,
                                                            executableName: target.executableName)
            let sockets = includingSockets
                ? try NetworkInspector().snapshot(for: processes.processes) : .empty
            let files = includingFiles
                ? try OpenFileInspector().snapshot(for: processes.processes, bundleURL: target.url) : .empty
            let mapped = includingFiles
                ? try MemoryMappingInspector().snapshot(for: processes.processes, bundleURL: target.url) : .empty
            return (identity, processes, sockets, files, mapped)
        }
        do {
            let (resolved, sampled, sockets, files, mapped) = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            guard generation == request else { return }
            identity = (target, resolved)
            recorder.ingest(sampled)
            network = sockets
            if includingSockets {
                networkRecorder.ingest(sockets, processes: sampled)
                forwardNetworkEvents()
                if resolvesHostnames { Task { await resolveHostnames() } }
            }
            openFiles = files
            memoryMappings = mapped
            failure = nil
            if !sampled.isEmpty { launchedAt = nil }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, generation == request else { return }
            // A table that could not be read is not a table with nothing in it. Folding an
            // empty snapshot in here would report every process as having exited and the
            // application as not running, which is a claim this failure cannot support.
            failure = error.localizedDescription
        }
    }

    /// Copies what the network capture saw into the session timeline, so one timeline holds
    /// everything that happened while somebody was watching rather than one per pane.
    private func forwardNetworkEvents() {
        guard recorder.isRunning else {
            forwardedNetworkEvents = networkRecorder.eventCount
            return
        }
        let pending = networkRecorder.eventCount - forwardedNetworkEvents
        guard pending > 0 else { return }
        for event in networkRecorder.events.suffix(pending) { recorder.record(event) }
        forwardedNetworkEvents = networkRecorder.eventCount
    }

    // MARK: Acting on the application
    //
    // Three separate actions, kept apart on purpose. Opening an application is not inspecting
    // it, stopping the inspection is not quitting the application, and quitting is not forcing
    // it to quit — a tool that blurs those is a tool that loses somebody's unsaved work.

    /// Opens the application and begins an inspection session, so the processes that only exist
    /// during startup are in the record.
    func launchAndInspect(_ target: LiveTarget) {
        startInspection()
        launchedAt = Date()
        NSWorkspace.shared.openApplication(at: target.url, configuration: .init())
    }

    /// The running applications macOS associates with this bundle, which is what can be asked
    /// politely to quit. A background helper is not among them, and killing one from here would
    /// be a different and much less reversible act.
    func quittableApplications(_ target: LiveTarget) -> [NSRunningApplication] {
        let path = target.url.standardizedFileURL.resolvingSymlinksInPath().path
        return NSWorkspace.shared.runningApplications.filter {
            guard let url = $0.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() else { return false }
            return url.path == path && $0.processIdentifier != getpid()
        }
    }

    /// Asks the application to quit. It may refuse, or ask the person about unsaved work.
    @discardableResult
    func quitApplication(_ target: LiveTarget) -> Bool {
        let running = quittableApplications(target)
        for application in running { application.terminate() }
        return !running.isEmpty
    }

    /// Ends the application without letting it save. Deliberately behind a confirmation in the
    /// interface, and never the default action.
    @discardableResult
    func forceQuitApplication(_ target: LiveTarget) -> Bool {
        let running = quittableApplications(target)
        for application in running { application.forceTerminate() }
        return !running.isEmpty
    }

    // MARK: Export

    func exportJSON(_ target: LiveTarget) -> String {
        LiveAnatomyExport.json(recorder, application: target.url,
                               bundleIdentifier: target.bundleIdentifier)
    }

    func exportMarkdown(_ target: LiveTarget) -> String {
        LiveAnatomyExport.markdown(recorder, application: target.url,
                                   bundleIdentifier: target.bundleIdentifier)
    }

    func exportNetworkJSON(_ target: LiveTarget, capability: NetworkCapability,
                           redaction: NetworkExport.Redaction) -> String {
        NetworkExport.json(networkRecorder, application: target.url,
                           bundleIdentifier: target.bundleIdentifier, capability: capability,
                           features: networkFeatures, state: networkCaptureState,
                           redaction: redaction)
    }

    func exportNetworkMarkdown(_ target: LiveTarget, capability: NetworkCapability,
                               redaction: NetworkExport.Redaction) -> String {
        NetworkExport.markdown(networkRecorder, application: target.url,
                               bundleIdentifier: target.bundleIdentifier, capability: capability,
                               features: networkFeatures, state: networkCaptureState,
                               redaction: redaction)
    }
}

/// Analyses what one application leaves behind. Read-only; nothing is ever deleted.
///
/// The whole analysis — the scan, the safety judgement and the process-table reading — runs
/// off the main actor behind a request generation, so selecting another application cancels
/// the previous one and a superseded result never publishes.
@MainActor
@Observable
final class UninstallSession {
    private(set) var report: UninstallReport?
    private(set) var failure: String?
    private(set) var isScanning = false

    private var generation = UUID()

    func scan(_ request: UninstallAnalyzer.Request) async {
        let id = UUID()
        generation = id
        isScanning = true
        report = nil
        failure = nil
        defer { if generation == id { isScanning = false } }

        let worker = Task.detached(priority: .userInitiated) { try UninstallAnalyzer().analyze(request) }
        do {
            let value = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            guard generation == id else { return }
            report = value
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, generation == id else { return }
            failure = error.localizedDescription
        }
    }
}
