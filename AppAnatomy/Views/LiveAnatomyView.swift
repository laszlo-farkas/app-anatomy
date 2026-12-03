import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What actually runs when this application runs.
///
/// Not an Activity Monitor with a filter on it. The question this pane answers is not "which
/// processes are running" — macOS already answers that — but "which of them belong to *this*
/// application, how do they map onto the parts of it that were found on disk, and why does App
/// Anatomy believe any of that". Every row carries its reason, and a row whose reason is only a
/// resemblance says so rather than quietly joining the ones that are certain.
///
/// Watching is an explicit act. A session is started and stopped by the reader, nothing is
/// monitored in the background, and the sampling slows down when the window is not in front,
/// because the tool that tells you what is eating your battery should not be it.
struct LiveAnatomyView: View {
    @Environment(ApplicationStore.self) private var store
    @Environment(\.controlActiveState) private var activeState

    let application: InstalledApplication
    let executableName: String?
    let teamIdentifier: String?
    @Binding var selectedNodeID: String?
    /// Follows a process into the pane that can say more about its executable.
    let show: (InspectionSection) -> Void

    @State private var session = LiveSession()
    @State private var mode = Mode.current
    @State private var selection: ProcessIdentity?
    @State private var sampledApplication: URL?
    @State private var isConfirmingForceQuit = false
    @State private var exportFailure: String?

    private enum Mode: String, CaseIterable {
        case current = "Now"
        case timeline = "Timeline"
    }

    private var target: LiveTarget {
        LiveTarget(application, executableName: executableName, teamIdentifier: teamIdentifier)
    }

    /// The selected process as it stands in the latest sample, so the detail follows the live
    /// numbers rather than freezing on the sample that was showing when it was clicked. A
    /// process that has since exited falls out of the selection by itself.
    private var selectedProcess: RunningProcess? {
        selection.flatMap { session.processes.process($0) }
    }

    /// Two seconds while the window is in front, fifteen when it is not.
    ///
    /// The slow pace is still a live view — a helper that starts while App Anatomy is behind
    /// Xcode is still caught — but it costs a process-table walk every fifteen seconds instead
    /// of a constant trickle of work on battery.
    private var interval: Duration {
        activeState == .inactive ? .seconds(15) : .seconds(2)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .task(id: SamplingKey(application: application.id, continuous: session.isInspecting,
                              interval: interval)) {
            // Only a change of application starts over; starting or stopping a session keeps
            // the history, which is what the CPU rate and the sparklines are built from.
            if sampledApplication != application.id {
                session.reset()
                selection = nil
                sampledApplication = application.id
            }
            // The first pass always takes two samples a moment apart. A CPU percentage cannot
            // be stated from one reading, and opening on a column of dashes reads as "this
            // application is using no processor" rather than as "nothing has been measured".
            var samples = 0
            repeat {
                // Sockets and descriptors are read per process, so a passive glance does not
                // pay for them. An explicit inspection session is the reader asking for the
                // fuller picture, and that is where the connection and file counts come from.
                if session.isInspecting {
                    await session.sampleEverything(target)
                } else {
                    await session.sampleProcesses(target)
                }
                samples += 1
                guard session.isInspecting || samples < 2 else { break }
                try? await Task.sleep(for: session.isInspecting ? interval : .milliseconds(1200))
            } while !Task.isCancelled && (session.isInspecting || samples < 2)
        }
        .confirmationDialog("Force quit \(application.name)?", isPresented: $isConfirmingForceQuit) {
            Button("Force Quit", role: .destructive) { session.forceQuitApplication(target) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The application ends immediately and is not asked to save anything. Unsaved work is lost.")
        }
        .alert("The session could not be saved", isPresented: .init(
            get: { exportFailure != nil }, set: { if !$0 { exportFailure = nil } })) {
            Button("OK", role: .cancel) { exportFailure = nil }
        } message: {
            Text(exportFailure ?? "")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            statusLabel
            if !session.isInspecting {
                ProgressView().controlSize(.small).opacity(session.isSampling ? 1 : 0)
            }
            Spacer(minLength: 8)
            Picker("View", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            sessionButton
            actionsMenu
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private var statusLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: session.state.symbol)
                .foregroundStyle(session.state == .running ? Color.green : Color.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Processes").font(.headline)
                Text(statusDetail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var statusDetail: String {
        if session.failure != nil { return "Access restricted" }
        if session.isAwaitingLaunch { return "Launching…" }
        guard session.hasSampled else { return "Sampling…" }
        var parts = [session.state.rawValue]
        if session.isInspecting, let duration = session.recorder.duration(at: Date()) {
            parts.append("inspecting for \(LiveAnatomyRecorder.formatted(duration))")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var sessionButton: some View {
        if session.isInspecting {
            Button("Stop Live Inspection", systemImage: "stop.fill") { session.stopInspection() }
                .help("Stops the monitoring. The application keeps running.")
        } else if session.hasSampled && !session.isRunning {
            Button("Launch & Inspect", systemImage: "play.fill") { session.launchAndInspect(target) }
                .help("Opens the application and records what starts with it.")
        } else {
            Button("Start Live Inspection", systemImage: "record.circle") { session.startInspection() }
                .help("Watches the processes already running. The application is not restarted.")
        }
    }

    private var actionsMenu: some View {
        Menu {
            Button("Sample Now", systemImage: "arrow.clockwise") {
                Task { await session.sampleProcesses(target) }
            }
            .disabled(session.isSampling)
            Divider()
            Button("Launch Application", systemImage: "arrow.up.forward.app") {
                session.launchAndInspect(target)
            }
            .disabled(session.state == .running)
            Button("Quit Application", systemImage: "power") { session.quitApplication(target) }
                .disabled(session.quittableApplications(target).isEmpty)
            Button("Force Quit Application…", systemImage: "exclamationmark.octagon") {
                isConfirmingForceQuit = true
            }
            .disabled(session.quittableApplications(target).isEmpty)
            Divider()
            Button("Export Session as JSON…", systemImage: "curlybraces") { export(.json) }
            Button("Export Session as Markdown…", systemImage: "doc.text") { export(.markdown) }
        } label: {
            Label("Live Actions", systemImage: "ellipsis")
        }
        .menuStyle(.button).fixedSize().labelStyle(.iconOnly)
        .help("Sampling, launching, quitting and export")
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let failure = session.failure {
            ContentUnavailableView {
                Label("Processes Unavailable", systemImage: "lock")
            } description: {
                Text(failure)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !session.hasSampled {
            ProgressView("Reading the process table…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if mode == .timeline {
            timeline
        } else if !session.isRunning {
            notRunning
        } else {
            running
        }
    }

    private var notRunning: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ContentUnavailableView {
                    Label(session.isAwaitingLaunch ? "Launching" : "Application Not Running",
                          systemImage: session.isAwaitingLaunch ? "hourglass" : "moon.zzz")
                } description: {
                    Text(session.isAwaitingLaunch
                         ? "The application was opened from here. Its first process should appear in a moment."
                         : "No process of this application is running. Components running under another user account are not visible to App Anatomy without rights it does not ask for.")
                } actions: {
                    Button("Launch & Inspect") { session.launchAndInspect(target) }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity)
                if !session.recorder.recent.isEmpty {
                    recentProcesses
                }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var running: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                overview
                if session.state == .backgroundOnly { backgroundNotice }
                breakdown
                processes
                if let selected = selectedProcess {
                    ProcessDetailInspector(
                        process: selected, session: session, application: application,
                        show: show,
                        showComponent: { selectedNodeID = $0 },
                        dismiss: { selection = nil })
                }
                if !session.recorder.recent.isEmpty { recentProcesses }
                footnotes
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Overview

    private var overview: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 26) {
                    statistic("Status", session.state.rawValue)
                    if let main = session.processes.mainProcess {
                        statistic("Main Process", String(main.pid), caption: main.name)
                    }
                    // The established count, with the rest named underneath rather than added
                    // in. The caption is part of the spoken statistic, so the distinction
                    // reaches a screen reader as one sentence and not as a decoration. The
                    // count says its own qualification — "+4 possible" — because running it
                    // through the measurement wording would say the number twice.
                    statistic("Processes",
                              "\(session.aggregate.processCount.confirmed.value)",
                              caption: session.aggregate.qualifiedSummary.map { "+\($0)" })
                    if let uptime = session.aggregate.uptime {
                        statistic("Uptime", LiveAnatomyRecorder.formatted(uptime))
                    }
                    Spacer(minLength: 0)
                }
                Divider()
                HStack(alignment: .top, spacing: 26) {
                    VStack(alignment: .leading, spacing: 4) {
                        total("CPU", session.aggregate.cpuPercentage) {
                            String(format: "%.1f%%", $0)
                        }
                        Sparkline(values: session.cpuSeries).frame(width: 90, height: 16)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        total("Physical Footprint", session.aggregate.footprintBytes, format: bytes)
                        Sparkline(values: session.memorySeries, tint: .purple)
                            .frame(width: 90, height: 16)
                    }
                    total("Resident Memory", session.aggregate.residentBytes, format: bytes)
                    total("Threads", session.aggregate.threadCount) { "\($0)" }
                    Spacer(minLength: 0)
                }
                if session.isInspecting { activity }
            }
            .padding(10)
        }
    }

    /// What the application is reaching, counted here and explained in the panes that own it.
    ///
    /// Only shown during an inspection session, because that is the only time these are read:
    /// a count that silently stopped updating would be worse than no count.
    private var activity: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(alignment: .top, spacing: 26) {
                Button { show(.network) } label: {
                    statistic("Open Sockets", "\(session.network.connections.count)",
                              caption: "Network Inspector")
                }
                .buttonStyle(.plain)
                Button { show(.openFiles) } label: {
                    statistic("Open Files", "\(session.openFiles.objectCount)",
                              caption: "filesystem objects")
                }
                .buttonStyle(.plain)
                // Shown only where something was actually read, so a pair of dashes never
                // appears under a heading promising figures.
                let read = session.aggregate.diskReadBytes.stated(qualifiedAs: nil, format: bytes)
                let written = session.aggregate.diskWriteBytes.stated(qualifiedAs: nil, format: bytes)
                if let read = read.value, let written = written.value {
                    statistic("Disk Since Launch", "\(read) read",
                              caption: "\(written) written")
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var backgroundNotice: some View {
        GroupBox {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("The main application is not running").font(.headline)
                    Text("\(session.processes.processes.count) \(session.processes.processes.count == 1 ? "component of it is" : "components of it are") still running. Closing the window does not necessarily stop everything an application installed.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
        }
    }

    /// Where the application's resources are going, grouped by what each process is.
    @ViewBuilder
    private var breakdown: some View {
        let rows = session.processes.breakdown(since: session.recorder.previous)
        if rows.count > 1 {
            GroupBox("Where the resources go") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(rows) { row in
                        // A classification is not an ownership grade: an updater shipped in the
                        // bundle and an updater found under Caches are both updaters, and only
                        // the first is established. So a row that mixes them says so, and a row
                        // nothing could be measured in shows no figure rather than a zero.
                        // The figure is the whole row's, both populations together, because the
                        // count beside it already says how the row splits. Taking only the
                        // established half here would report "not read" for a row made entirely
                        // of qualified processes that every one of them answered.
                        let cpu = row.cpuPercentage.everything.stated {
                            String(format: "%.1f%%", $0)
                        }
                        let memory = row.footprintBytes.everything.stated(format: bytes)
                        let qualified = row.processCount.qualified.value
                        HStack {
                            Label(row.classification.rawValue, systemImage: row.classification.symbol)
                                .labelStyle(.titleAndIcon)
                            Text(qualified > 0
                                 ? "×\(row.count), \(qualified) on weaker evidence"
                                 : "×\(row.count)")
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 12)
                            Text(cpu.value ?? "—")
                                .monospacedDigit().frame(width: 64, alignment: .trailing)
                            Text(memory.value ?? "—")
                                .monospacedDigit().frame(width: 84, alignment: .trailing)
                        }
                        .font(.callout)
                        // Read as one sentence, because the qualification is the part that
                        // keeps the row honest and four separate fragments can be missed.
                        // The trait is not optional: ignoring children leaves an element with
                        // a label and no role, which is the silent element §9 went looking for.
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Self.spoken(row, cpu: cpu.value, memory: memory.value))
                        .accessibilityAddTraits(.isStaticText)
                    }
                    Text("CPU is a share of one core, so several busy processes can add up to more than 100%. Memory is the physical footprint macOS charges each process. A dash is a reading that could not be taken, never a zero.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
            }
        }
    }

    // MARK: Processes

    private var processes: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Processes").font(.headline)
                    Spacer()
                    Text("Parentage inside the application forms the tree; a component started by launchd is shown at the top level.")
                        .font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                .padding(.bottom, 8)
                ForEach(session.processes.treeRows()) { row in
                    processRow(row.process, depth: row.depth)
                }
            }
            .padding(10)
        }
    }

    private func processRow(_ process: RunningProcess, depth: Int) -> some View {
        Button {
            selection = selection == process.identity ? nil : process.identity
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: process.classification.symbol)
                    .foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(process.name).font(.headline)
                        Image(systemName: process.ownership.confidence.symbol)
                            .foregroundStyle(process.ownership.confidence == .confirmed
                                             ? Color.secondary : Color.orange)
                            .help("\(process.ownership.summary) · \(process.ownership.confidence.rawValue)")
                    }
                    Text("\(process.classification.rawValue) · PID \(process.pid, format: .number.grouping(.never)) · \(process.componentLabel)")
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(session.cpuPercentage(for: process).map { String(format: "%.1f%%", $0) } ?? "—")
                        .font(.callout).monospacedDigit()
                    Text(process.metrics.physicalFootprintBytes.map { bytes($0) } ?? "—")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.leading, Double(depth) * 18)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(selection == process.identity
                    ? Color.accentColor.opacity(0.12) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .contextMenu { processMenu(process) }
    }

    @ViewBuilder
    private func processMenu(_ process: RunningProcess) -> some View {
        Button("Show in Anatomy") { store.showInAnatomy(.process(process.pid)) }
        if let component = process.component {
            Button("Show Component in Contents") { selectedNodeID = component }
        }
        Button("Reveal Executable in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([process.executableURL])
        }
        Divider()
        Button("Copy PID") { copy("\(process.pid)") }
        Button("Copy Executable Path") { copy(process.executableURL.path) }
    }

    // MARK: Recent and timeline

    private var recentProcesses: some View {
        GroupBox("Ended during this session") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(session.recorder.recent) { record in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: record.classification.symbol)
                            .foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.name)
                            Text("\(record.classification.rawValue) · PID \(record.identity.pid, format: .number.grouping(.never))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(record.lifecycle.rawValue).font(.callout)
                            if let lifetime = record.lifetime {
                                Text("ran \(LiveAnatomyRecorder.formatted(lifetime))\(record.isLifetimeBounded ? " or longer" : "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .font(.callout)
                }
                Text("A helper that lives for four seconds is most of what an application does at runtime. These are kept so the list is not only what happened to be running at the last refresh.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
        }
    }

    private var timeline: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if session.recorder.events.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing Recorded Yet", systemImage: "clock")
                    } description: {
                        Text(session.isInspecting
                             ? "Processes that start and end while the session is open are recorded here."
                             : "Start a live inspection to record what starts and ends while you watch.")
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    ForEach(session.recorder.timeline) { event in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(event.timestamp.formatted(date: .omitted, time: .standard))
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                                .frame(width: 84, alignment: .leading)
                            Image(systemName: event.kind.symbol).foregroundStyle(.secondary)
                                .frame(width: 18).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(event.title)
                                if let detail = event.detail {
                                    Text(detail).font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .font(.callout)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footnotes: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(session.processes.issues, id: \.self) { issue in
                Label(issue, systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Sampled at \(session.processes.capturedAt.formatted(date: .omitted, time: .standard)). CPU is measured between two samples; the first sample shows none. Nothing is injected into the application and nothing leaves this Mac.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Helpers

    private func statistic(_ title: String, _ value: String, caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold()).monospacedDigit()
            if let caption {
                Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// One breakdown row as a screen reader hears it, with everything the eye gets from the
    /// columns: how many processes, how many of them are only qualified, and whether each
    /// figure is a reading or a dash standing for one that could not be taken.
    private static func spoken(_ row: ProcessSnapshot.ClassBreakdown,
                               cpu: String?, memory: String?) -> String {
        var parts = ["\(row.classification.rawValue), \(row.count) processes"]
        let qualified = row.processCount.qualified.value
        if qualified > 0 { parts.append("\(qualified) on weaker evidence") }
        parts.append("CPU \(cpu ?? "not read")")
        parts.append("memory \(memory ?? "not read")")
        return parts.joined(separator: ", ")
    }

    /// One application-level number, with whatever qualifies it in the caption underneath.
    ///
    /// The caption carries two kinds of thing and only when they are true: what the processes
    /// admitted on weaker evidence add, and how many of the processes asked reported anything.
    /// An application whose processes are all established and all readable shows a bare number,
    /// which is the ordinary case and must stay uncluttered.
    ///
    /// A figure nothing was measured for is drawn as `—`, the same mark the CPU column has
    /// always used for an unread rate. Zero is a measurement and this is not one.
    private func total<Value>(_ title: String, _ value: ProcessTotal<Value>,
                              format: (Value) -> String) -> some View {
        let stated = value.stated(qualifiedAs: session.aggregate.qualifiedSummary, format: format)
        return statistic(title, stated.value ?? "—", caption: stated.qualification)
    }

    private func bytes(_ value: UInt64) -> String {
        MemorySize.string(value)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private enum ExportFormat { case json, markdown }

    /// Written only where the reader puts it. Runtime data stays local, and a save panel is
    /// what makes leaving this Mac a decision rather than a side effect.
    private func export(_ format: ExportFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(application.name) Live Session"
            + (format == .json ? ".json" : ".md")
        panel.allowedContentTypes = [format == .json ? .json : UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = format == .json ? session.exportJSON(target) : session.exportMarkdown(target)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            exportFailure = error.localizedDescription
        }
    }
}
