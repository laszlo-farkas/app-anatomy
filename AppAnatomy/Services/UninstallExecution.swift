import AppKit
import Darwin
import Foundation
import Observation

/// What stopping the running components achieved, and what it could not.
struct StopReport: Sendable {
    var stopped: [String] = []
    var stillRunning: [String] = []
    /// Processes this user is not allowed to signal, such as a root-owned daemon.
    var refused: [String] = []

    var isClear: Bool { stillRunning.isEmpty && refused.isEmpty }
}

/// Drives one Safe Uninstall from proposal to report.
///
/// The stages are deliberately separate and in this order: stop what is running, show what
/// would be removed, remove it, then look again. Nothing moves until the person has seen the
/// preview, and what moves goes to the Trash.
@MainActor
@Observable
final class UninstallExecution {
    enum Stage: Sendable {
        /// Something is running; it is offered for stopping before anything else.
        case stopping
        /// The list, with its selection, exactly as it will be carried out.
        case preview
        case working
        case finished
    }

    private(set) var stage: Stage
    private(set) var plan: UninstallPlan
    private(set) var stopReport: StopReport?
    private(set) var outcome: UninstallOutcome?
    /// The second analysis, run after removal: what is still there.
    private(set) var leftovers: UninstallReport?
    private(set) var isStopping = false
    private(set) var isRescanning = false

    let application: InstalledApplication
    private let request: UninstallAnalyzer.Request

    init(application: InstalledApplication, report: UninstallReport, request: UninstallAnalyzer.Request) {
        self.application = application
        self.request = request
        plan = .proposing(report)
        // Skipping the stop stage when nothing runs keeps the flow honest rather than
        // ceremonial: a step that has nothing to do should not be shown as though it did.
        stage = report.running.isAnythingRunning ? .stopping : .preview
    }

    func select(_ id: String, _ isSelected: Bool) { plan.select(id, isSelected) }

    func selectAll(_ eligibility: UninstallPlan.Eligibility, _ isSelected: Bool) {
        plan.selectAll(eligibility, isSelected)
    }

    func skipStopping() { stage = .preview }

    /// Asks the application to quit and signals the helpers this user owns.
    ///
    /// Polite first: `terminate()` lets an application save its state, and `SIGTERM` lets a
    /// helper shut down. Force is a second, separate decision — never the first thing tried.
    func stopRunningComponents(force: Bool) async {
        isStopping = true
        defer { isStopping = false }
        var report = StopReport()
        let targets = stopTargets()

        for application in runningApplications() {
            let name = application.localizedName ?? application.bundleURL?.lastPathComponent ?? "Application"
            _ = force ? application.forceTerminate() : application.terminate()
            report.stopped.append(name)
        }

        // Anything still running from a path about to be removed: a helper, a daemon, an
        // updater. Our own process is excluded before any signal is sent.
        for process in ownedProcesses(under: targets) {
            if kill(process.pid, force ? SIGKILL : SIGTERM) == 0 {
                report.stopped.append((process.path as NSString).lastPathComponent)
            } else {
                let name = (process.path as NSString).lastPathComponent
                if errno == EPERM { report.refused.append(name) } else { report.stillRunning.append(name) }
            }
        }

        // A quit is a request, not an instruction, so the answer is read back rather than
        // assumed. Four seconds is long enough for a save prompt to appear and be seen.
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(500))
            if runningApplications().isEmpty && ownedProcesses(under: targets).isEmpty { break }
        }
        let survivors = runningApplications().compactMap(\.localizedName)
            + ownedProcesses(under: targets).map { ($0.path as NSString).lastPathComponent }
        for name in survivors where !report.stillRunning.contains(name) && !report.refused.contains(name) {
            report.stillRunning.append(name)
        }
        report.stopped.removeAll { report.stillRunning.contains($0) || report.refused.contains($0) }
        stopReport = report
    }

    /// Carries the plan out, then looks again to see what the removal left behind.
    func perform() async {
        stage = .working
        let plan = plan
        let result = await Task.detached(priority: .userInitiated) {
            UninstallPerformer().perform(plan)
        }.value
        outcome = result
        stage = .finished
        await rescanForLeftovers()
    }

    /// The post-uninstall scan. Valuable precisely because it can contradict the report just
    /// shown: whatever the removal missed is still named here.
    func rescanForLeftovers() async {
        isRescanning = true
        defer { isRescanning = false }
        let request = request
        leftovers = try? await Task.detached(priority: .utility) {
            try UninstallAnalyzer().analyze(request)
        }.value
    }

    // MARK: Processes

    /// Paths whose processes should stop: the bundle, and everything selected for removal.
    private func stopTargets() -> [String] {
        var paths = plan.selected.map { $0.file.url.standardizedFileURL.resolvingSymlinksInPath().path }
        paths.append(application.url.standardizedFileURL.resolvingSymlinksInPath().path)
        return paths
    }

    private func runningApplications() -> [NSRunningApplication] {
        let prefix = application.url.standardizedFileURL.resolvingSymlinksInPath().path
        return NSWorkspace.shared.runningApplications.filter {
            guard let url = $0.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() else { return false }
            return url.path == prefix && $0.processIdentifier != getpid()
        }
    }

    /// Processes running from one of the target paths, excluding App Anatomy itself.
    ///
    /// The self-exclusion is not theoretical: this application can be pointed at its own
    /// bundle, and an inspector that kills itself mid-uninstall would be a poor one.
    private func ownedProcesses(under targets: [String]) -> [(pid: pid_t, path: String)] {
        let own = Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath().path
        let processes = (try? ProcessInspector().runningProcesses()) ?? []
        return processes.filter { process in
            guard process.pid != getpid(), !process.path.hasPrefix(own + "/"), process.path != own else {
                return false
            }
            return targets.contains { process.path == $0 || process.path.hasPrefix($0 + "/") }
        }
    }
}
