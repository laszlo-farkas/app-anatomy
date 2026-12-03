import Foundation

// MARK: - Run state

/// What the application is doing, as far as the process table can say.
///
/// Derived from readings rather than from what the user just clicked: an application launched
/// from somewhere else is in exactly the same state as one launched from here, and a monitor
/// that tracked its own button presses would disagree with the machine sooner or later.
enum ApplicationRunState: String, Sendable, CaseIterable {
    case notRunning = "Not Running"
    case launching = "Launching"
    case running = "Running"
    /// The main application is gone and components of it are still running. The answer to "I
    /// closed the app — why is the fan still going?", which is the observation this whole
    /// section exists to make possible.
    case backgroundOnly = "Background Components Running"
    case terminating = "Terminating"
    case unknown = "Unknown"

    var symbol: String {
        switch self {
        case .notRunning: "moon.zzz"
        case .launching: "arrow.up.circle"
        case .running: "play.circle.fill"
        case .backgroundOnly: "clock.arrow.circlepath"
        case .terminating: "stop.circle"
        case .unknown: "questionmark.circle"
        }
    }

    var isRunning: Bool {
        switch self {
        case .running, .launching, .backgroundOnly, .terminating: true
        case .notRunning, .unknown: false
        }
    }
}

// MARK: - Aggregate

/// The application's totals at one moment, each under the name of the thing it measures.
///
/// macOS counts memory several ways and they disagree by hundreds of megabytes. Resident memory
/// is the pages held in RAM now; the physical footprint is what the system charges the process,
/// including what it has compressed away, and is the figure Activity Monitor calls "Memory".
/// Both are carried, and whichever is shown is named, because an unlabelled number here is a
/// number that cannot be checked against anything.
///
/// Every figure is a `ProcessTotal`, which is to say none of them is a bare number. A plain
/// `UInt64` here could not distinguish the application whose every process was read from the one
/// where macOS refused two of three, nor the processes this application is established to own
/// from the processes it was merely worth considering — and both of those differences had
/// reached the screen as a single confident figure.
struct RuntimeAggregate: Sendable {
    var processCount: ProcessTotal<Int> = .none
    var cpuPercentage: ProcessTotal<Double> = .none
    var residentBytes: ProcessTotal<UInt64> = .none
    var footprintBytes: ProcessTotal<UInt64> = .none
    var threadCount: ProcessTotal<Int> = .none
    var diskReadBytes: ProcessTotal<UInt64> = .none
    var diskWriteBytes: ProcessTotal<UInt64> = .none
    /// How long the main process has been alive, or the oldest component when there is none.
    var uptime: Duration?
    /// How the processes admitted on weaker evidence are named, or `nil` when there are none.
    var qualifiedSummary: String?

    static let empty = RuntimeAggregate()
}

// MARK: - Recorder

/// Turns a series of process samples into a session: a state, a history and a list of events.
///
/// This is the part of the live inspector that has no user interface and no system calls in it,
/// which is deliberate — everything it concludes can then be tested by handing it snapshots,
/// including the ones that are hard to arrange on a real Mac: a process that exits between two
/// samples, a PID the kernel hands out twice, a table that could not be read.
///
/// Three rules shape it:
///
/// - **Nothing grows without bound.** A session left open all afternoon keeps a fixed number of
///   samples, events and departed processes, because a monitor that slowly eats memory is the
///   problem it was written to find.
/// - **A process is identified by more than its number.** Every lookup goes through
///   `ProcessIdentity`, so a reused PID reads as a new process rather than as the old one
///   continuing, which is what stops one process's history from being attributed to another.
/// - **Departures are kept.** A process that ran for three seconds is not dropped from the
///   session the moment it exits; it moves to the recent list with its lifetime.
struct LiveAnatomyRecorder: Sendable {
    /// Bounded buffers, per §84 of the brief: recent history, not a recording.
    var historyLimit = 120
    var processHistoryLimit = 60
    var recentLimit = 40
    var eventLimit = 500

    private(set) var startedAt: Date?
    private(set) var endedAt: Date?
    private(set) var current = ProcessSnapshot.empty
    private(set) var previous = ProcessSnapshot.empty
    private(set) var hasSampled = false

    private(set) var events: [RuntimeEvent] = []
    /// Processes seen during the session that are no longer running, most recent first.
    private(set) var recent: [ObservedProcess] = []
    private(set) var history: [ResourceSample] = []
    private(set) var processHistory: [ProcessIdentity: [ResourceSample]] = [:]

    private var firstSeen: [ProcessIdentity: Date] = [:]

    init() {}

    // MARK: Session

    var isRunning: Bool { startedAt != nil && endedAt == nil }

    /// How long the inspection session has been open.
    func duration(at moment: Date) -> Duration? {
        guard let startedAt else { return nil }
        let end = endedAt ?? moment
        return end > startedAt ? .seconds(end.timeIntervalSince(startedAt)) : nil
    }

    mutating func start(at moment: Date = Date()) {
        guard !isRunning else { return }
        reset()
        startedAt = moment
        append(RuntimeEvent(timestamp: moment, kind: .sessionStarted,
                            title: "Live inspection started"))
    }

    mutating func stop(at moment: Date = Date()) {
        guard isRunning else { return }
        endedAt = moment
        append(RuntimeEvent(timestamp: moment, kind: .sessionEnded,
                            title: "Live inspection stopped",
                            detail: "The application was not affected; only the monitoring stopped."))
    }

    mutating func reset() {
        startedAt = nil
        endedAt = nil
        current = .empty
        previous = .empty
        hasSampled = false
        events = []
        recent = []
        history = []
        processHistory = [:]
        firstSeen = [:]
    }

    // MARK: Ingestion

    /// Folds one sample in, recording what changed since the last one.
    mutating func ingest(_ snapshot: ProcessSnapshot) {
        let wasRunning = !current.isEmpty
        let hadMain = current.mainProcess != nil
        previous = current
        current = snapshot

        let existing = Set(previous.processes.map(\.identity))
        let arriving = Set(snapshot.processes.map(\.identity))

        for process in snapshot.processes where !existing.contains(process.identity) {
            firstSeen[process.identity] = process.identity.startedAt ?? snapshot.capturedAt
            guard hasSampled else { continue }  // The first sample is a census, not an event.
            append(RuntimeEvent(
                timestamp: snapshot.capturedAt, kind: .processStarted, process: process.identity,
                title: "\(process.name) started",
                detail: "\(process.classification.rawValue) · PID \(process.pid) · \(process.componentLabel)"))
        }

        for process in previous.processes where !arriving.contains(process.identity) {
            let seen = firstSeen[process.identity] ?? previous.capturedAt
            var record = ObservedProcess(process, firstSeen: seen,
                                         lastSeen: snapshot.capturedAt, lifecycle: .exited)
            // A process the sample could not read is not the same as one that exited, and the
            // difference is exactly what a restricted sample takes away.
            if snapshot.restrictedCount > previous.restrictedCount { record.lifecycle = .unknown }
            recent.insert(record, at: 0)
            if recent.count > recentLimit { recent.removeLast(recent.count - recentLimit) }
            processHistory[process.identity] = nil
            firstSeen[process.identity] = nil
            append(RuntimeEvent(
                timestamp: snapshot.capturedAt,
                kind: record.lifecycle == .exited ? .processExited : .accessRestricted,
                process: process.identity,
                title: record.lifecycle == .exited ? "\(process.name) exited" : "\(process.name) is no longer readable",
                detail: record.lifetime.map { "Ran for \(Self.formatted($0))\(record.isLifetimeBounded ? " or longer" : "")" }))
        }

        if !hadMain, let main = snapshot.mainProcess {
            append(RuntimeEvent(timestamp: snapshot.capturedAt, kind: .applicationLaunched,
                                process: main.identity, title: "\(main.name) is running",
                                detail: "Main process · PID \(main.pid)"))
        } else if hadMain, snapshot.mainProcess == nil, wasRunning {
            let remaining = snapshot.processes.count
            append(RuntimeEvent(
                timestamp: snapshot.capturedAt, kind: .applicationExited,
                title: "The main application exited",
                detail: remaining == 0 ? nil
                    : "\(remaining) \(remaining == 1 ? "component is" : "components are") still running."))
        }

        record(sample: snapshot)
        hasSampled = true
    }

    /// Adds the aggregate and per-process readings for this sample.
    ///
    /// The history plots what the whole application was doing, so it charts both populations
    /// together — a chart of one line per ownership grade would answer a question nobody asked
    /// of a sparkline. What it must not do is chart a subtotal as though it were everything,
    /// which is why each series point carries the reading or nothing at all.
    private mutating func record(sample snapshot: ProcessSnapshot) {
        history.append(ResourceSample(
            timestamp: snapshot.capturedAt,
            cpuPercentage: snapshot.cpuPercentage(since: previous).everything.reading,
            residentBytes: snapshot.residentBytes.everything.reading,
            footprintBytes: snapshot.footprintBytes.everything.reading,
            threadCount: snapshot.threads.everything.reading,
            processCount: snapshot.processes.count))
        if history.count > historyLimit { history.removeFirst(history.count - historyLimit) }

        for process in snapshot.processes {
            var series = processHistory[process.identity] ?? []
            series.append(ResourceSample(
                timestamp: snapshot.capturedAt,
                cpuPercentage: snapshot.cpuPercentage(for: process, since: previous),
                residentBytes: process.metrics.residentBytes,
                footprintBytes: process.metrics.physicalFootprintBytes,
                threadCount: process.metrics.threadCount, processCount: 1))
            if series.count > processHistoryLimit {
                series.removeFirst(series.count - processHistoryLimit)
            }
            processHistory[process.identity] = series
        }
    }

    /// Folds in an event another inspector observed, so one timeline holds everything that
    /// happened during the session rather than one per pane.
    mutating func record(_ event: RuntimeEvent) { append(event) }

    private mutating func append(_ event: RuntimeEvent) {
        events.append(event)
        if events.count > eventLimit { events.removeFirst(events.count - eventLimit) }
    }

    // MARK: Reading

    /// What the application is doing, from the sample rather than from intent.
    var state: ApplicationRunState {
        guard hasSampled else { return .unknown }
        guard !current.isEmpty else { return .notRunning }
        guard let main = current.mainProcess else { return .backgroundOnly }
        switch main.state {
        case .exiting, .zombie: return .terminating
        case .starting: return .launching
        default: break
        }
        // A main process the kernel created a moment ago, which the previous sample had not
        // seen, is still opening. Two seconds is the window; after it the process is running
        // whether or not its window is on screen, because that is all the table can say.
        if let start = main.identity.startedAt, previous.process(main.identity) == nil,
           current.capturedAt.timeIntervalSince(start) < 2 {
            return .launching
        }
        return .running
    }

    /// Components still running with no main application process.
    var backgroundComponents: [RunningProcess] {
        current.mainProcess == nil ? current.processes : []
    }

    var aggregate: RuntimeAggregate {
        var value = RuntimeAggregate()
        value.processCount = current.processCount
        value.cpuPercentage = current.cpuPercentage(since: previous)
        value.residentBytes = current.residentBytes
        value.footprintBytes = current.footprintBytes
        value.threadCount = current.threads
        value.diskReadBytes = current.diskReadBytes
        value.diskWriteBytes = current.diskWriteBytes
        value.qualifiedSummary = current.qualifiedSummary
        let oldest = (current.mainProcess ?? current.processes.min {
            ($0.identity.startedAt ?? .distantFuture) < ($1.identity.startedAt ?? .distantFuture)
        })
        value.uptime = oldest?.uptime(at: current.capturedAt)
        return value
    }

    func cpuPercentage(for process: RunningProcess) -> Double? {
        current.cpuPercentage(for: process, since: previous)
    }

    /// Recent readings for one process, oldest first.
    func history(for process: RunningProcess) -> [ResourceSample] {
        processHistory[process.identity] ?? []
    }

    /// The CPU series, with the samples that had no rate left out rather than zeroed.
    var cpuSeries: [Double] { history.compactMap(\.cpuPercentage) }

    /// The memory series, on the same terms: a sample nothing could be read for is left out
    /// rather than plotted on the floor.
    var memorySeries: [Double] { history.compactMap { $0.footprintBytes.map(Double.init) } }

    /// Events most recent first, which is the order a timeline is read in.
    var timeline: [RuntimeEvent] { events.reversed() }

    static func formatted(_ duration: Duration) -> String {
        let seconds = duration.seconds
        if seconds < 1 { return String(format: "%.1f s", seconds) }
        if seconds < 60 { return String(format: "%.0f s", seconds) }
        return duration.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }
}
