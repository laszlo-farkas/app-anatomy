import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Where this application connects, and which part of it made the connection.
///
/// Not a socket list with the app's name filtered into it. The question this pane answers is not
/// "what connections exist" — `netstat` answers that — but "which of them belong to *this*
/// application, which process opened each one, which component is that process running, and what
/// exactly do we know about the destination". Every row leads back through the same chain:
///
///     Application → Component → Executable → Process → Connection → Endpoint → Host
///
/// Three separations run through it. A *capability* is not an *activity*: an entitlement says
/// what the sandbox permits, never what happened. An *observation* is not an *inference*: the
/// process holding a socket is decided by the kernel, the hostname behind an address is not, and
/// the two are labelled differently everywhere they appear. And "nothing was observed" is not
/// "the application does not use the network", which is a claim a sampling monitor cannot make
/// and this pane never makes.
///
/// What it deliberately is not: no payload is read, no certificate is installed, no proxy is
/// configured, no traffic is decrypted, nothing is blocked and no packet is ever sent on the
/// application's behalf. The pane observes.
struct NetworkView: View {
    @Environment(\.controlActiveState) private var activeState

    let application: InstalledApplication
    let executableName: String?
    /// For the declared capability. The signature is where an entitlement is stated, and the
    /// entitlement is the only static half of this pane.
    let signature: CodeSignature?
    let show: (InspectionSection) -> Void

    @State private var session = LiveSession()
    @State private var mode = Mode.hosts
    @State private var filter = NetworkFilter()
    @State private var sort = NetworkSort.lastActivity
    @State private var selection: Selection?
    @State private var sampledApplication: URL?
    @State private var isAutoRefreshing = true
    @State private var redaction = NetworkExport.Redaction.none
    @State private var exportFailure: String?

    private enum Mode: String, CaseIterable {
        case hosts = "Hosts"
        case connections = "Connections"
        case processes = "Processes"
        case timeline = "Timeline"
    }

    /// What the detail inspector below the list is describing.
    private enum Selection: Hashable {
        case host(String)
        case connection(String)
        case process(ProcessIdentity)
    }

    private var target: LiveTarget {
        LiveTarget(application, executableName: executableName, teamIdentifier: signature?.teamID)
    }

    private var capability: NetworkCapability { .read(signature) }

    /// Two seconds while the window is in front, ten when it is not.
    ///
    /// Sampling is the whole method and its whole limit. A connection that opens and closes
    /// between two samples is never seen, so the pace is as quick as is reasonable in front and
    /// slows behind, because a tool that watches the network should not be what drains a battery.
    private var interval: Duration {
        activeState == .inactive ? .seconds(10) : .seconds(2)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if session.networkRecorder.hasSampled && mode != .timeline { filterBar; Divider() }
            content
        }
        .onChange(of: mode) {
            // The detail follows the list it was opened from. Leaving a connection's inspector
            // open under the host list would describe something the reader is no longer looking at.
            selection = nil
        }
        .task(id: SamplingKey(application: application.id, continuous: isAutoRefreshing,
                              interval: interval)) {
            // Only a change of application starts over. Pausing and resuming keeps the session,
            // which is the point of a session.
            if sampledApplication != application.id {
                session.reset()
                selection = nil
                sampledApplication = application.id
            }
            repeat {
                await session.sampleProcessesAndNetwork(target)
                guard isAutoRefreshing else { break }
                try? await Task.sleep(for: interval)
            } while !Task.isCancelled && isAutoRefreshing
        }
        .alert("Export Failed", isPresented: .init(get: { exportFailure != nil },
                                                   set: { if !$0 { exportFailure = nil } })) {
            Button("OK", role: .cancel) { exportFailure = nil }
        } message: {
            Text(exportFailure ?? "")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            statusLabel
            if !isAutoRefreshing {
                ProgressView().controlSize(.small).opacity(session.isSampling ? 1 : 0)
            }
            Spacer(minLength: 8)
            Picker("View", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            captureButton
            actionsMenu
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private var statusLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: session.networkCaptureState.symbol)
                .foregroundStyle(session.networkCaptureState == .monitoring ? Color.green : Color.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Network").font(.headline)
                Text(statusDetail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var statusDetail: String {
        if let failure = session.failure { return failure }
        guard session.hasSampled else { return "Sampling…" }
        guard session.isRunning else { return "Application not running" }
        var parts = [session.networkCaptureState.rawValue]
        let summary = session.networkRecorder.summary
        parts.append("\(summary.activeConnections) active · \(summary.sessionConnections) this session")
        if session.isResolvingHostnames { parts.append("resolving hostnames…") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var captureButton: some View {
        if session.networkRecorder.isPaused {
            Button("Resume Capture", systemImage: "play.fill") { session.resumeNetworkCapture() }
                .help("Starts folding samples into the session again.")
        } else {
            Button("Pause Capture", systemImage: "pause.fill") { session.pauseNetworkCapture() }
                .help("Stops recording new samples. What has been gathered stays.")
                .disabled(!session.networkRecorder.hasSampled)
        }
    }

    private var actionsMenu: some View {
        Menu {
            Toggle("Refresh Continuously", isOn: $isAutoRefreshing)
            Button("Sample Now", systemImage: "arrow.clockwise") {
                Task { await session.sampleProcessesAndNetwork(target) }
            }
            .disabled(isAutoRefreshing || session.isSampling)
            Divider()
            Toggle("Resolve Hostnames", isOn: Binding(
                get: { session.resolvesHostnames },
                set: { value in
                    session.resolvesHostnames = value
                    if value { Task { await session.resolveHostnames() } }
                }))
            .help("Asks the system resolver what name each observed address publishes. Off by default, because it sends those addresses to a name server.")
            Divider()
            Button("Clear Session Data", systemImage: "eraser") { session.clearNetworkSession() }
                .help("Throws away what has been gathered. The capture keeps running.")
            Divider()
            Toggle("Redact Local Addresses in Export", isOn: $redaction.localAddresses)
            Toggle("Redact Remote Addresses in Export", isOn: $redaction.remoteAddresses)
            Button("Export Network Session as JSON…", systemImage: "curlybraces") { export(.json) }
            Button("Export Network Session as Markdown…", systemImage: "doc.text") { export(.markdown) }
        } label: {
            Label("Network Actions", systemImage: "ellipsis")
        }
        .menuStyle(.button).fixedSize().labelStyle(.iconOnly)
        .help("Sampling, hostname resolution, clearing and export")
    }

    // MARK: Filters

    private var filterBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Host, address, port, process or component", text: $filter.search)
                    .textFieldStyle(.plain)
                if !filter.search.isEmpty {
                    Button("Clear Search", systemImage: "xmark.circle.fill") { filter.search = "" }
                        .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 7))
            .frame(maxWidth: 320)

            Picker("Activity", selection: $filter.activity) {
                ForEach(NetworkFilter.Activity.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize()
            Picker("Scope", selection: $filter.scope) {
                ForEach(NetworkFilter.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize()
            Picker("Protocol", selection: $filter.transport) {
                ForEach(NetworkFilter.Transport.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize()
            Spacer(minLength: 0)
            Menu {
                Picker("Sort By", selection: $sort) {
                    ForEach(NetworkSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Sort by \(sort.rawValue)", systemImage: "arrow.up.arrow.down")
            }
            .menuStyle(.button).fixedSize().labelStyle(.titleAndIcon).font(.callout)
        }
        .font(.callout)
        .padding(.horizontal, 18).padding(.vertical, 8)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let failure = session.failure {
            ContentUnavailableView {
                Label("Sockets Unavailable", systemImage: "lock")
            } description: {
                Text(failure)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !session.hasSampled {
            ProgressView("Reading the socket table…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if mode == .timeline {
            timeline
        } else if !session.isRunning && session.networkRecorder.connections.isEmpty {
            notRunning
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    capabilitySection
                    summarySection
                    observationsSection
                    switch mode {
                    case .hosts: hostList
                    case .connections: connectionList
                    case .processes: processList
                    case .timeline: EmptyView()
                    }
                    detailSection
                    availabilitySection
                    footnotes
                }
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var notRunning: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                capabilitySection
                ContentUnavailableView {
                    Label("Application Not Running", systemImage: "moon.zzz")
                } description: {
                    Text("Sockets can only be read from running processes. No connection was observed, which is not the same as this application not using the network.")
                } actions: {
                    Button("Launch & Watch") { session.launchAndInspect(target) }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity)
                footnotes
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Capability

    /// What the signature permits, kept visibly apart from what was seen.
    private var capabilitySection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 28) {
                    declared("App Sandbox", capability.sandbox.rawValue)
                    declared("Outgoing Connections", capability.clientSummary)
                    declared("Incoming Connections", capability.serverSummary)
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 3) {
                        Text("Observed This Session").font(.caption).foregroundStyle(.secondary)
                        Text("\(session.networkRecorder.summary.sessionConnections) connections")
                            .font(.title3.bold()).monospacedDigit()
                    }
                }
                Text(capability.explanation)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Show Entitlements") { show(.entitlements) }
                    .buttonStyle(.link).font(.caption)
            }
            .padding(8)
        } label: {
            Label("Declared Capability", systemImage: "key")
        }
    }

    private func declared(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold())
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Summary

    private var summarySection: some View {
        let summary = session.networkRecorder.summary
        return GroupBox {
            HStack(alignment: .top, spacing: 26) {
                statistic("Active", "\(summary.activeConnections)", caption: "open now")
                statistic("This Session", "\(summary.sessionConnections)", caption: "seen while watching")
                statistic("Hosts", "\(summary.hosts)")
                statistic("Processes", "\(summary.processes)")
                statistic("Listening", "\(summary.listeners)")
                Divider().frame(height: 34)
                statistic("TCP", "\(summary.tcp)")
                statistic("UDP", "\(summary.udp)")
                Divider().frame(height: 34)
                statistic("Internet", "\(summary.internet)")
                statistic("Local", "\(summary.localNetwork)")
                statistic("Loopback", "\(summary.loopback)")
                Spacer(minLength: 0)
            }
            .padding(8)
        } label: {
            Label("Observed Activity", systemImage: "network")
        }
    }

    @ViewBuilder
    private var observationsSection: some View {
        let observations = session.networkRecorder.observations()
        if !observations.isEmpty {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(observations) { observation in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: observation.kind.symbol).foregroundStyle(.secondary)
                                .frame(width: 18).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(observation.title).font(.callout.weight(.medium))
                                Text(observation.detail).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                ForEach(observation.evidence, id: \.self) { evidence in
                                    Text("• \(evidence)").font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(8)
            } label: {
                Label("Observations", systemImage: "text.magnifyingglass")
            }
        }
    }

    // MARK: Hosts

    private var hosts: [NetworkHost] {
        sort.apply(to: filter.apply(to: session.networkRecorder.hosts))
    }

    @ViewBuilder
    private var hostList: some View {
        let list = hosts
        GroupBox {
            VStack(alignment: .leading, spacing: 0) {
                if list.isEmpty {
                    emptyList("No host matches the current filter.")
                } else {
                    ForEach(list) { host in
                        hostRow(host)
                        if host.id != list.last?.id { Divider() }
                    }
                }
            }
            .padding(8)
        } label: {
            Label("Hosts", systemImage: "globe")
        }
    }

    private func hostRow(_ host: NetworkHost) -> some View {
        Button {
            selection = selection == .host(host.id) ? nil : .host(host.id)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: host.scope.symbol).foregroundStyle(.secondary)
                    .frame(width: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(host.displayName).font(.headline.monospaced())
                        .lineLimit(1).truncationMode(.middle)
                    Text("\(host.connectionCount) \(host.connectionCount == 1 ? "connection" : "connections") · \(host.processNames.joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if host.hostname == nil {
                    Text("Hostname Unknown").font(.caption).foregroundStyle(.tertiary)
                } else if let resolution = host.hostname {
                    Text(resolution.confidence.rawValue).font(.caption).foregroundStyle(.secondary)
                }
                Text(host.scope.rawValue).font(.caption).foregroundStyle(.secondary)
                statusBadge(active: host.isActive, lastSeen: host.lastSeen)
            }
            .contentShape(.rect)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .background(selection == .host(host.id) ? Color.accentColor.opacity(0.08) : .clear)
        .contextMenu { hostMenu(host) }
    }

    @ViewBuilder
    private func hostMenu(_ host: NetworkHost) -> some View {
        if let hostname = host.hostname?.hostname {
            Button("Copy Hostname") { copy(hostname) }
        }
        Button("Copy Address\(host.addresses.count == 1 ? "" : "es")") {
            copy(host.addresses.joined(separator: "\n"))
        }
        Button("Show in Anatomy") { show(.anatomy) }
    }

    // MARK: Connections

    private var connections: [ObservedConnection] {
        sort.apply(to: filter.apply(to: session.networkRecorder.connections))
    }

    @ViewBuilder
    private var connectionList: some View {
        let list = connections
        GroupBox {
            VStack(alignment: .leading, spacing: 0) {
                if list.isEmpty {
                    emptyList(session.networkRecorder.connections.isEmpty
                              ? "No socket of this application was open in any sample taken so far."
                              : "No connection matches the current filter.")
                } else {
                    ForEach(list) { record in
                        connectionRow(record)
                        if record.id != list.last?.id { Divider() }
                    }
                }
            }
            .padding(8)
        } label: {
            Label("Connections", systemImage: "arrow.left.arrow.right")
        }
    }

    private func connectionRow(_ record: ObservedConnection) -> some View {
        let connection = record.connection
        return Button {
            selection = selection == .connection(record.id) ? nil : .connection(record.id)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: connection.role.symbol).foregroundStyle(.secondary)
                    .frame(width: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.title).font(.headline.monospaced())
                        .lineLimit(1).truncationMode(.middle)
                    Text("\(connection.processName) · PID \(connection.processID, format: .number.grouping(.never)) · \(connection.componentLabel)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let service = connection.likelyService {
                    Text(service).font(.caption).foregroundStyle(.secondary)
                }
                Text("\(connection.transport.rawValue) · \(connection.family.rawValue)")
                    .font(.caption).foregroundStyle(.secondary)
                statusBadge(active: record.isActive, lastSeen: record.lastSeen,
                            listening: connection.role == .listening)
            }
            .contentShape(.rect)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .background(selection == .connection(record.id) ? Color.accentColor.opacity(0.08) : .clear)
        .contextMenu {
            if let hostname = record.hostname?.hostname { Button("Copy Hostname") { copy(hostname) } }
            if let remote = connection.remoteEndpoint { Button("Copy Remote Address") { copy(remote) } }
            Button("Copy Local Address") { copy(connection.localEndpoint) }
            Button("Show Process") { show(.live) }
        }
    }

    // MARK: Processes

    @ViewBuilder
    private var processList: some View {
        let groups = session.networkRecorder.processGroups.compactMap { group -> NetworkProcessGroup? in
            let kept = filter.apply(to: group.connections)
            guard !kept.isEmpty else { return nil }
            return NetworkProcessGroup(process: group.process, name: group.name,
                                       component: group.component,
                                       classification: group.classification, connections: kept)
        }
        GroupBox {
            VStack(alignment: .leading, spacing: 0) {
                if groups.isEmpty {
                    emptyList("No process of this application holds a socket that matches the filter.")
                } else {
                    ForEach(groups) { group in
                        processRow(group)
                        if group.id != groups.last?.id { Divider() }
                    }
                }
            }
            .padding(8)
        } label: {
            Label("Processes and Components", systemImage: "bolt")
        }
    }

    private func processRow(_ group: NetworkProcessGroup) -> some View {
        Button {
            selection = selection == .process(group.process) ? nil : .process(group.process)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: group.classification.symbol).foregroundStyle(.secondary)
                    .frame(width: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(group.name).font(.headline)
                    Text("\(group.classification.rawValue) · PID \(group.process.pid, format: .number.grouping(.never)) · \(group.componentLabel)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text("\(group.hostCount) \(group.hostCount == 1 ? "host" : "hosts")")
                    .font(.caption).foregroundStyle(.secondary)
                if group.listenerCount > 0 {
                    Text("\(group.listenerCount) listening").font(.caption).foregroundStyle(.secondary)
                }
                Text("\(group.connections.count) \(group.connections.count == 1 ? "connection" : "connections")")
                    .font(.caption).foregroundStyle(.secondary)
                statusBadge(active: group.activeCount > 0,
                            lastSeen: group.connections.map(\.lastSeen).max() ?? Date())
            }
            .contentShape(.rect)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .background(selection == .process(group.process) ? Color.accentColor.opacity(0.08) : .clear)
    }

    // MARK: Timeline

    private var timeline: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if session.networkRecorder.events.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing Recorded Yet", systemImage: "clock")
                    } description: {
                        Text("Connections that open and close while this pane is watching are recorded here. The sockets already open when it started are a census rather than an event.")
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    ForEach(session.networkRecorder.timeline) { event in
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

    // MARK: Detail

    @ViewBuilder
    private var detailSection: some View {
        switch selection {
        case .host(let id):
            if let host = session.networkRecorder.hosts.first(where: { $0.id == id }) {
                hostDetail(host)
            }
        case .connection(let id):
            if let record = session.networkRecorder.connections.first(where: { $0.id == id }) {
                connectionDetail(record)
            }
        case .process(let identity):
            if let group = session.networkRecorder.processGroups.first(where: { $0.process == identity }) {
                processDetail(group)
            }
        case nil:
            EmptyView()
        }
    }

    private func hostDetail(_ host: NetworkHost) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Status", value: host.isActive ? "Active" : "Closed")
                LabeledContent("Scope", value: host.scope.rawValue)
                LabeledContent("Connections", value: "\(host.connectionCount)")
                LabeledContent("Active", value: "\(host.activeCount)")
                LabeledContent("First Seen", value: host.firstSeen.formatted(date: .omitted, time: .standard))
                LabeledContent("Last Seen", value: host.lastSeen.formatted(date: .omitted, time: .standard))
                LabeledContent("Hostname", value: host.hostname?.hostname ?? "Unknown")
                if let resolution = host.hostname {
                    Text("\(resolution.confidence.rawValue) · \(resolution.source.rawValue). \(resolution.source.explanation)")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                detailGroup("Addresses") {
                    ForEach(host.addresses, id: \.self) { address in
                        Text(address).font(.callout.monospaced())
                    }
                }
                detailGroup("Ports") {
                    Text(host.ports.map { "\($0)" }.joined(separator: ", "))
                        .font(.callout.monospaced())
                }
                detailGroup("Processes") {
                    ForEach(host.processes) { tally in
                        Text("\(tally.name) · PID \(tally.process.pid, format: .number.grouping(.never)) · \(tally.count) \(tally.count == 1 ? "connection" : "connections") · \(tally.classification.rawValue)")
                            .font(.callout)
                    }
                }
                relationshipChain(host)
                Text("Connection counts are of transport connections, not of requests. One connection may carry hundreds of them, and none of them are visible to App Anatomy.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
        } label: {
            HStack {
                Label(host.displayName, systemImage: host.scope.symbol)
                Spacer()
                Button("Dismiss", systemImage: "xmark") { selection = nil }
                    .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
            }
        }
    }

    /// The chain the pane exists to draw, written out for one host.
    private func relationshipChain(_ host: NetworkHost) -> some View {
        detailGroup("Relationship") {
            ForEach(host.processes) { tally in
                VStack(alignment: .leading, spacing: 2) {
                    Text(application.name).font(.callout)
                    chainStep(tally.component == nil ? "related component" : "contains",
                              tally.component ?? tally.name)
                    chainStep("running as", "PID \(tally.process.pid)")
                    chainStep("connects to", host.displayName)
                }
                .padding(.bottom, 4)
            }
        }
    }

    private func chainStep(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("↓ \(label)").font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.monospaced())
        }
        .padding(.leading, 8)
    }

    private func connectionDetail(_ record: ObservedConnection) -> some View {
        let connection = record.connection
        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Status", value: record.status)
                LabeledContent("Transport State", value: connection.state ?? "UDP is stateless")
                LabeledContent("Direction", value: "\(connection.direction.value.rawValue) · \(connection.direction.confidence.rawValue)")
                Text(connection.direction.reason)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                detailGroup("Remote") {
                    LabeledContent("Hostname", value: record.hostname?.hostname ?? "Unknown")
                    LabeledContent("Address", value: connection.remote?.address ?? "None")
                    LabeledContent("Port", value: connection.remote.map { "\($0.port)" } ?? "None")
                    LabeledContent("Scope", value: connection.scope.rawValue)
                    LabeledContent("Likely Service", value: connection.likelyService ?? "Unknown")
                    LabeledContent("Application Protocol", value: "Unknown")
                }
                detailGroup("Local") {
                    LabeledContent("Address", value: connection.local.address)
                    LabeledContent("Port", value: "\(connection.local.port)")
                    LabeledContent("Address Family", value: connection.family.rawValue)
                    LabeledContent("Transport", value: connection.transport.rawValue)
                }
                detailGroup("Process") {
                    LabeledContent("Process", value: connection.processName)
                    LabeledContent("PID", value: "\(connection.processID)")
                    LabeledContent("Classification", value: connection.classification.rawValue)
                    LabeledContent("Component", value: connection.componentLabel)
                }
                detailGroup("Observed") {
                    LabeledContent("First Seen", value: record.firstSeen.formatted(date: .omitted, time: .standard))
                    LabeledContent("Last Seen", value: record.lastSeen.formatted(date: .omitted, time: .standard))
                    LabeledContent("Duration", value: LiveAnatomyRecorder.formatted(record.duration(at: Date())))
                }
                evidenceTable(record)
                whySection(record)
                HStack {
                    Button("Show Process") { show(.live) }
                    Button("Show in Anatomy") { show(.anatomy) }
                    if let remote = connection.remoteEndpoint {
                        Button("Copy Remote") { copy(remote) }
                    }
                    Button("Copy Local") { copy(connection.localEndpoint) }
                }
                .buttonStyle(.link).font(.callout)
            }
            .padding(10)
        } label: {
            HStack {
                Label(record.title, systemImage: connection.role.symbol)
                Spacer()
                Button("Dismiss", systemImage: "xmark") { selection = nil }
                    .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
            }
        }
    }

    /// Confidence per attribute, because one figure for a whole row would be wrong about most
    /// of it. The kernel names the process; nothing names the protocol.
    private func evidenceTable(_ record: ObservedConnection) -> some View {
        let connection = record.connection
        let rows: [(String, String, String)] = [
            ("Process Attribution", "Confirmed",
             "The kernel lists this socket among the descriptors of PID \(connection.processID)."),
            ("Component", connection.component == nil ? "Likely" : "Confirmed",
             connection.component == nil
                ? "The process runs from outside the bundle, so it is tied to the application by its ownership evidence rather than by its location."
                : "The executable of PID \(connection.processID) is \(connection.componentLabel), inside this bundle."),
            ("Remote Address", connection.remote == nil ? "Unknown" : "Confirmed",
             connection.remote.map { "The socket names \($0.address) as its peer." }
                ?? "The socket has no peer."),
            ("Remote Port", connection.remote == nil ? "Unknown" : "Confirmed",
             connection.remote.map { "The socket names port \($0.port)." } ?? "The socket has no peer."),
            ("Hostname", record.hostname?.confidence.rawValue ?? "Unknown",
             record.hostname.map { $0.source.explanation }
                ?? "No name has been resolved for this address in this session."),
            ("Direction", connection.direction.confidence.rawValue, connection.direction.reason),
            ("Application Protocol", "Unknown",
             "Nothing above the transport is observed. A port is a convention, not a protocol."),
            ("Traffic Volume", "Unavailable",
             "macOS publishes no per-connection byte counts through a supported interface."),
        ]
        return detailGroup("Evidence") {
            ForEach(rows, id: \.0) { row in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(row.0).font(.callout)
                        Spacer(minLength: 8)
                        Text(row.1).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    }
                    Text(row.2).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// The question every row in this pane should be able to answer out loud.
    private func whySection(_ record: ObservedConnection) -> some View {
        let connection = record.connection
        return detailGroup("Why is this connection shown?") {
            VStack(alignment: .leading, spacing: 4) {
                Text("This network connection is held by PID \(connection.processID, format: .number.grouping(.never)).")
                Text("PID \(connection.processID, format: .number.grouping(.never)) is running the executable:")
                    .foregroundStyle(.secondary)
                Text(connection.componentLabel).font(.callout.monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text("That executable is part of \(application.name), so the connection is shown as this application's. Which framework inside the process opened it is not observable from a socket table and is not claimed.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
        }
    }

    private func processDetail(_ group: NetworkProcessGroup) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Classification", value: group.classification.rawValue)
                LabeledContent("PID", value: "\(group.process.pid)")
                LabeledContent("Component", value: group.componentLabel)
                LabeledContent("Connections", value: "\(group.connections.count)")
                LabeledContent("Active", value: "\(group.activeCount)")
                LabeledContent("Listening Sockets", value: "\(group.listenerCount)")
                detailGroup("Hosts") {
                    ForEach(Array(Set(group.connections.map(\.displayHost))).sorted(), id: \.self) {
                        Text($0).font(.callout.monospaced())
                    }
                }
                Button("Show Process") { show(.live) }
                    .buttonStyle(.link).font(.callout)
            }
            .padding(10)
        } label: {
            HStack {
                Label(group.name, systemImage: group.classification.symbol)
                Spacer()
                Button("Dismiss", systemImage: "xmark") { selection = nil }
                    .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Availability and footnotes

    private var availabilitySection: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(session.networkFeatures.features) { feature in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: feature.availability.symbol).foregroundStyle(.secondary)
                            .frame(width: 16).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(feature.name).font(.callout)
                                Spacer(minLength: 8)
                                Text(feature.availability.rawValue).font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            Text(feature.detail).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.top, 8)
        } label: {
            Label("What This Pane Can and Cannot See", systemImage: "info.circle")
                .font(.callout)
        }
    }

    private var footnotes: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(session.networkRecorder.issues, id: \.self) { issue in
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(NetworkExport.limits, id: \.self) { limit in
                Text("• \(limit)").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let captured = session.networkRecorder.lastCaptureAt {
                Text("Last sample \(captured.formatted(date: .omitted, time: .standard)). Nothing is injected into the application, nothing is blocked, and nothing leaves this Mac except through an export you ask for.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Helpers

    private func statusBadge(active: Bool, lastSeen: Date, listening: Bool = false) -> some View {
        let title = listening ? "Listening" : (active ? "Active" : "Closed")
        return HStack(spacing: 4) {
            Circle().fill(active ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 6, height: 6)
            VStack(alignment: .trailing, spacing: 1) {
                Text(title).font(.caption)
                if !active {
                    Text(lastSeen.formatted(date: .omitted, time: .standard))
                        .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .foregroundStyle(active ? .primary : .secondary)
        .accessibilityElement(children: .combine)
    }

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

    @ViewBuilder
    private func detailGroup<Content: View>(_ title: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func emptyList(_ message: String) -> some View {
        Text(message).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private enum ExportFormat { case json, markdown }

    /// Written only where the reader puts it. A list of the hosts an application reached is a
    /// record of what somebody was doing at a particular minute, so leaving this Mac is a
    /// decision rather than a side effect — and the redaction switches are in the same menu.
    private func export(_ format: ExportFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(application.name) Network Session"
            + (format == .json ? ".json" : ".md")
        panel.allowedContentTypes = [format == .json ? .json : UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = format == .json
            ? session.exportNetworkJSON(target, capability: capability, redaction: redaction)
            : session.exportNetworkMarkdown(target, capability: capability, redaction: redaction)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            exportFailure = error.localizedDescription
        }
    }
}
