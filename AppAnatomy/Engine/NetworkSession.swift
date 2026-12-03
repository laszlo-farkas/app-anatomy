import Foundation

// MARK: - Hostname

/// A name for an address, with how it was arrived at and how far it can be trusted.
///
/// A hostname is never stated as a plain fact. A reverse lookup asks the address's owner what it
/// would like to be called and is answered by whoever controls the reverse zone, which makes it
/// a reading rather than proof that the application asked for that name. The confidence and the
/// source travel with the name so the interface can show both, and so an export can be argued
/// with rather than believed.
struct HostnameResolution: Sendable, Hashable, Codable {
    enum Source: String, Sendable, Codable, CaseIterable {
        /// A DNS answer the application itself was seen to receive.
        case dnsObservation = "DNS Observation"
        /// A name the system resolver states definitionally, such as loopback.
        case systemResolution = "System Resolution"
        case reverseDNS = "Reverse DNS"

        var explanation: String {
            switch self {
            case .dnsObservation: "The application was observed resolving this name to this address."
            case .systemResolution: "The system resolver states this name for this address without a query."
            case .reverseDNS: "A reverse lookup of the address returned this name. It is what the address's owner publishes, not proof of the name the application asked for."
            }
        }
    }

    let hostname: String
    let confidence: RelationshipConfidence
    let source: Source
    let observedAt: Date
}

// MARK: - Observed connection

/// One connection as the session has seen it over time.
///
/// A connection that has closed is kept. Most of what an application does on the network is done
/// by connections that live for a few hundred milliseconds, and a pane that only ever showed the
/// current socket table could not answer "what did this app talk to while I was watching".
struct ObservedConnection: Identifiable, Sendable {
    let id: String
    /// The most recent reading of the socket.
    var connection: NetworkConnection
    let firstSeen: Date
    var lastSeen: Date
    var isActive: Bool
    var closedAt: Date?
    /// The name for the remote address, when one has been resolved this session.
    var hostname: HostnameResolution?

    /// How long the connection has been, or was, open. Measured between samples, so it is a
    /// lower bound on a connection that opened between two of them.
    func duration(at moment: Date) -> Duration {
        .seconds(max(0, (closedAt ?? max(lastSeen, moment)).timeIntervalSince(firstSeen)))
    }

    /// The host as it should be displayed: the name where one is known, the address otherwise.
    var displayHost: String {
        hostname?.hostname ?? connection.remote?.address ?? connection.local.address
    }

    var title: String {
        guard let remote = connection.remote else { return connection.localEndpoint }
        guard let hostname else { return remote.description }
        return "\(hostname.hostname):\(remote.port)"
    }

    /// Simplified for a list, where the kernel's eleven TCP states are more than a reader needs.
    var status: String {
        if connection.role == .listening { return "Listening" }
        return isActive ? "Active" : "Closed"
    }
}

// MARK: - Host

/// Every connection to one host, gathered.
///
/// Grouping is by name where a name is known and by address otherwise, which is what lets the
/// several addresses one hostname resolves to read as one destination. Where no name is known
/// each address stands on its own rather than being guessed into a group.
struct NetworkHost: Identifiable, Sendable {
    let id: String
    let displayName: String
    let hostname: HostnameResolution?
    let addresses: [String]
    let ports: [UInt16]
    let scope: NetworkScope
    let connections: [ObservedConnection]
    let firstSeen: Date
    let lastSeen: Date

    var activeCount: Int { connections.count { $0.isActive } }
    var isActive: Bool { activeCount > 0 }
    /// Observed transport connections, which is not a count of requests: one connection may
    /// carry hundreds of them and a socket table cannot see any of them.
    var connectionCount: Int { connections.count }

    var processNames: [String] {
        var seen: [String] = []
        for connection in connections where !seen.contains(connection.connection.processName) {
            seen.append(connection.connection.processName)
        }
        return seen
    }

    var transports: [NetworkTransport] {
        var seen: [NetworkTransport] = []
        for connection in connections where !seen.contains(connection.connection.transport) {
            seen.append(connection.connection.transport)
        }
        return seen
    }

    /// The processes that talked to this host, each with how many connections it held.
    var processes: [Tally] {
        var totals: [ProcessIdentity: Tally] = [:]
        for observed in connections {
            let identity = observed.connection.process
            var tally = totals[identity] ?? Tally(
                process: identity, name: observed.connection.processName,
                component: observed.connection.component,
                classification: observed.connection.classification, count: 0, activeCount: 0)
            tally.count += 1
            if observed.isActive { tally.activeCount += 1 }
            totals[identity] = tally
        }
        return totals.values.sorted { ($0.count, $1.name) > ($1.count, $0.name) }
    }

    struct Tally: Identifiable, Sendable {
        let process: ProcessIdentity
        let name: String
        let component: String?
        let classification: ProcessClassification
        var count: Int
        var activeCount: Int

        var id: ProcessIdentity { process }
    }
}

// MARK: - Process grouping

/// Every connection one process held, which is the grouping that answers "which part of this
/// application is talking".
struct NetworkProcessGroup: Identifiable, Sendable {
    let process: ProcessIdentity
    let name: String
    let component: String?
    let classification: ProcessClassification
    let connections: [ObservedConnection]

    var id: ProcessIdentity { process }
    var activeCount: Int { connections.count { $0.isActive } }
    var listenerCount: Int { connections.count { $0.connection.role == .listening } }
    var hostCount: Int { Set(connections.map(\.displayHost)).count }
    var componentLabel: String { component ?? name }
}

// MARK: - Observations

/// Something worth saying about the session, stated as what was seen.
///
/// No entry here judges. "A background component held a connection after the main application
/// exited" is a fact about the sample; "this app is phoning home" is an accusation the sample
/// cannot support, and App Anatomy does not make it.
struct NetworkObservation: Identifiable, Sendable {
    enum Kind: String, Sendable, Codable, CaseIterable {
        case backgroundConnectionAfterMainExit
        case localListenerObserved
        case internetHostsObserved
        case ipv6Observed
        case listenerOnAllInterfaces
        case restrictedAccess
        case noActivityObserved

        var symbol: String {
            switch self {
            case .backgroundConnectionAfterMainExit: "clock.arrow.circlepath"
            case .localListenerObserved, .listenerOnAllInterfaces: "antenna.radiowaves.left.and.right"
            case .internetHostsObserved: "globe"
            case .ipv6Observed: "number"
            case .restrictedAccess: "lock"
            case .noActivityObserved: "circle.dashed"
            }
        }
    }

    let kind: Kind
    let title: String
    let detail: String
    var evidence: [String] = []

    var id: String { "\(kind.rawValue)\u{1}\(title)" }
}

// MARK: - Summary

/// The counts at the top of the pane, each under the name of what it counts.
struct NetworkSummary: Sendable, Equatable {
    var activeConnections = 0
    var sessionConnections = 0
    var hosts = 0
    var processes = 0
    var listeners = 0
    var tcp = 0
    var udp = 0
    var internet = 0
    var localNetwork = 0
    var loopback = 0

    static let empty = NetworkSummary()
}

// MARK: - Capture state

/// What the network capture is doing. Distinct from what the application is doing.
enum NetworkCaptureState: String, Sendable, CaseIterable {
    case monitoring = "Monitoring"
    case paused = "Paused"
    case stopped = "Stopped"
    case unavailable = "Unavailable"
    case permissionRequired = "Access Restricted"

    var symbol: String {
        switch self {
        case .monitoring: "record.circle"
        case .paused: "pause.circle"
        case .stopped: "stop.circle"
        case .unavailable: "minus.circle"
        case .permissionRequired: "lock.circle"
        }
    }
}

// MARK: - Recorder

/// Turns a series of socket samples into a session.
///
/// Like `LiveAnatomyRecorder`, this has no interface and no system calls in it, which is what
/// makes the awkward cases testable by hand: a connection that closes between two samples, a
/// process that exits with its sockets still listed, a PID the kernel handed out twice, a
/// sample the kernel refused. Three rules shape it.
///
/// - **Nothing grows without bound.** A session left open all afternoon keeps a fixed number of
///   connections and events. Active connections are never dropped to make room; the oldest
///   closed ones are.
/// - **A closed connection is not a deleted one.** It moves to the session list with the moment
///   it was last seen, because "this app connected to that host and then stopped" is the answer
///   to a real question.
/// - **Observed, not inferred.** Every count in here is of something a sample contained. Where
///   a sample could not be read that is recorded as its own fact rather than as a zero.
struct NetworkSessionRecorder: Sendable {
    /// Bounded buffers: recent history, not a recording.
    var connectionLimit = 400
    var eventLimit = 300

    private(set) var startedAt: Date?
    private(set) var lastCaptureAt: Date?
    private(set) var hasSampled = false
    private(set) var isPaused = false
    private(set) var issues: [String] = []
    private(set) var restrictedProcesses: [String] = []
    private(set) var events: [RuntimeEvent] = []
    /// Every event the session has ever appended, including the ones the buffer has since
    /// dropped, so a reader of the buffer can tell what it has not seen yet.
    private(set) var eventCount = 0
    /// Resolved names, by address, for this session only. Nothing is written to disk and no
    /// global name database is built.
    private(set) var resolutions: [String: HostnameResolution] = [:]
    /// Set once the session has seen a main application process, so its later absence can be
    /// told apart from an application that was never running.
    private(set) var sawMainProcess = false
    private(set) var mainProcessRunning = false
    private(set) var processCount = 0

    private var observed: [String: ObservedConnection] = [:]
    /// Insertion order, so a session list reads in the order things happened.
    private var order: [String] = []

    init() {}

    // MARK: Session control

    mutating func start(at moment: Date = Date()) {
        startedAt = startedAt ?? moment
        isPaused = false
    }

    /// Stops folding samples in. What has been gathered stays, per §58.
    mutating func pause() { isPaused = true }

    mutating func resume() { isPaused = false }

    /// Throws away what the session gathered without stopping the capture, per §59.
    mutating func clear() {
        observed = [:]
        order = []
        events = []
        eventCount = 0
        issues = []
        restrictedProcesses = []
        resolutions = [:]
    }

    mutating func reset() {
        clear()
        startedAt = nil
        lastCaptureAt = nil
        hasSampled = false
        isPaused = false
        sawMainProcess = false
        mainProcessRunning = false
        processCount = 0
    }

    // MARK: Ingestion

    /// Folds one sample in, recording what opened and what closed since the last one.
    ///
    /// The process snapshot is taken alongside so the session knows whether the main application
    /// is still running, which is what makes the background-connection observation possible.
    mutating func ingest(_ snapshot: NetworkSnapshot, processes: ProcessSnapshot = .empty) {
        guard !isPaused, snapshot.capturedAt != .distantPast else { return }
        let moment = snapshot.capturedAt
        startedAt = startedAt ?? moment
        issues = snapshot.issues
        restrictedProcesses = snapshot.restrictedProcesses
        if processes.capturedAt != .distantPast {
            processCount = processes.processes.count
            mainProcessRunning = processes.mainProcess != nil
            if mainProcessRunning { sawMainProcess = true }
        }

        let arriving = Set(snapshot.connections.map(\.id))
        for connection in snapshot.connections {
            if var existing = observed[connection.id] {
                existing.connection = connection
                existing.lastSeen = moment
                existing.isActive = true
                existing.closedAt = nil
                observed[connection.id] = existing
            } else {
                let record = ObservedConnection(
                    id: connection.id, connection: connection, firstSeen: moment,
                    lastSeen: moment, isActive: true, closedAt: nil,
                    hostname: connection.remote.flatMap { resolutions[$0.address] })
                observed[connection.id] = record
                order.append(connection.id)
                // The first sample of a session is a census of what was already open, not a
                // record of things that happened while somebody was watching.
                if hasSampled { append(opened: record, at: moment) }
            }
        }

        for id in order {
            guard var existing = observed[id], existing.isActive, !arriving.contains(id) else { continue }
            existing.isActive = false
            existing.closedAt = moment
            observed[id] = existing
            append(closed: existing, at: moment)
        }

        prune()
        lastCaptureAt = moment
        hasSampled = true
    }

    /// Records a name for an address and attaches it to every connection that uses it.
    mutating func note(_ resolution: HostnameResolution, for address: String) {
        guard resolutions[address]?.hostname != resolution.hostname else { return }
        resolutions[address] = resolution
        for id in order where observed[id]?.connection.remote?.address == address {
            observed[id]?.hostname = resolution
        }
        append(RuntimeEvent(
            timestamp: resolution.observedAt, kind: .hostResolved,
            title: "\(address) resolved to \(resolution.hostname)",
            detail: "\(resolution.source.rawValue) · \(resolution.confidence.rawValue). \(resolution.source.explanation)"))
    }

    /// The addresses with no name yet, which is what a resolver is asked to look at.
    var unresolvedAddresses: [String] {
        var seen: [String] = []
        for id in order {
            guard let address = observed[id]?.connection.remote?.address,
                  resolutions[address] == nil, !seen.contains(address) else { continue }
            seen.append(address)
        }
        return seen
    }

    private mutating func append(opened record: ObservedConnection, at moment: Date) {
        let isListener = record.connection.role == .listening
        append(RuntimeEvent(
            timestamp: moment, kind: isListener ? .listenerStarted : .connectionOpened,
            process: record.connection.process,
            title: isListener
                ? "\(record.connection.processName) is listening on \(record.connection.localEndpoint)"
                : "\(record.connection.processName) connected to \(record.title)",
            detail: "\(record.connection.transport.rawValue) · \(record.connection.family.rawValue) · \(record.connection.scope.rawValue)"))
    }

    private mutating func append(closed record: ObservedConnection, at moment: Date) {
        let isListener = record.connection.role == .listening
        append(RuntimeEvent(
            timestamp: moment, kind: isListener ? .listenerStopped : .connectionClosed,
            process: record.connection.process,
            title: isListener
                ? "\(record.connection.processName) stopped listening on \(record.connection.localEndpoint)"
                : "\(record.title) is no longer open",
            detail: "Open for \(LiveAnatomyRecorder.formatted(record.duration(at: moment))) or less; a connection that opened and closed between two samples is never seen."))
    }

    private mutating func append(_ event: RuntimeEvent) {
        events.append(event)
        eventCount += 1
        if events.count > eventLimit { events.removeFirst(events.count - eventLimit) }
    }

    /// Keeps the session bounded by dropping the oldest closed connections. An active
    /// connection is never dropped: the pane would then be wrong about now, not merely short
    /// of history.
    private mutating func prune() {
        guard order.count > connectionLimit else { return }
        var excess = order.count - connectionLimit
        var kept: [String] = []
        kept.reserveCapacity(order.count)
        for id in order {
            if excess > 0, let record = observed[id], !record.isActive {
                observed[id] = nil
                excess -= 1
                continue
            }
            kept.append(id)
        }
        order = kept
    }

    // MARK: Reading

    /// Every connection the session has seen, in the order it first saw them.
    var connections: [ObservedConnection] { order.compactMap { observed[$0] } }

    var active: [ObservedConnection] { connections.filter(\.isActive) }

    var listeners: [ObservedConnection] {
        connections.filter { $0.connection.role == .listening }
    }

    /// Connections gathered by host, busiest first.
    var hosts: [NetworkHost] {
        var groups: [String: [ObservedConnection]] = [:]
        var keyOrder: [String] = []
        for record in connections where record.connection.remote != nil {
            let key = record.hostname?.hostname ?? record.connection.hostKey
            if groups[key] == nil { keyOrder.append(key) }
            groups[key, default: []].append(record)
        }
        return keyOrder.compactMap { key -> NetworkHost? in
            guard let members = groups[key], let first = members.first else { return nil }
            var addresses: [String] = []
            var ports: [UInt16] = []
            for member in members {
                guard let remote = member.connection.remote else { continue }
                if !addresses.contains(remote.address) { addresses.append(remote.address) }
                if !ports.contains(remote.port) { ports.append(remote.port) }
            }
            return NetworkHost(
                id: key, displayName: key, hostname: first.hostname,
                addresses: addresses.sorted(), ports: ports.sorted(),
                scope: first.connection.scope, connections: members,
                firstSeen: members.map(\.firstSeen).min() ?? first.firstSeen,
                lastSeen: members.map(\.lastSeen).max() ?? first.lastSeen)
        }
        .sorted { left, right in
            if left.isActive != right.isActive { return left.isActive }
            if left.connectionCount != right.connectionCount {
                return left.connectionCount > right.connectionCount
            }
            return left.displayName.localizedStandardCompare(right.displayName) == .orderedAscending
        }
    }

    /// Connections gathered by the process that held them.
    var processGroups: [NetworkProcessGroup] {
        var groups: [ProcessIdentity: [ObservedConnection]] = [:]
        for record in connections { groups[record.connection.process, default: []].append(record) }
        return groups.compactMap { identity, members -> NetworkProcessGroup? in
            guard let first = members.first?.connection else { return nil }
            return NetworkProcessGroup(
                process: identity, name: first.processName, component: first.component,
                classification: first.classification, connections: members)
        }
        .sorted { left, right in
            if left.classification.rank != right.classification.rank {
                return left.classification.rank < right.classification.rank
            }
            return left.connections.count > right.connections.count
        }
    }

    var summary: NetworkSummary {
        var value = NetworkSummary()
        let all = connections
        value.sessionConnections = all.count
        value.activeConnections = all.count { $0.isActive && $0.connection.role != .listening }
        value.listeners = all.count { $0.connection.role == .listening }
        value.hosts = hosts.count
        value.processes = Set(all.map(\.connection.process)).count
        for record in all {
            switch record.connection.transport {
            case .tcp: value.tcp += 1
            case .udp: value.udp += 1
            }
            switch record.connection.scope {
            case .internet: value.internet += 1
            case .localNetwork: value.localNetwork += 1
            case .loopback: value.loopback += 1
            case .unspecified: break
            }
        }
        return value
    }

    /// Events most recent first, which is the order a timeline is read in.
    var timeline: [RuntimeEvent] { events.reversed() }

    /// What the session can say about itself, as observations rather than judgements.
    func observations(at moment: Date = Date()) -> [NetworkObservation] {
        var result: [NetworkObservation] = []
        let all = connections
        let liveRemote = all.filter { $0.isActive && $0.connection.remote != nil }

        if sawMainProcess, !mainProcessRunning, processCount > 0, !liveRemote.isEmpty {
            let names = Set(liveRemote.map(\.connection.processName)).sorted()
            result.append(NetworkObservation(
                kind: .backgroundConnectionAfterMainExit,
                title: "A background component holds a network connection while the main application is not running",
                detail: "\(names.joined(separator: ", ")) \(names.count == 1 ? "has" : "have") \(liveRemote.count) open \(liveRemote.count == 1 ? "connection" : "connections"). This is what was observed; it is not a statement about why.",
                evidence: liveRemote.prefix(5).map {
                    "\($0.connection.processName) · \($0.title) · open for \(LiveAnatomyRecorder.formatted($0.duration(at: moment)))"
                }))
        }

        let loopbackListeners = all.filter {
            $0.connection.role == .listening && $0.connection.local.scope == .loopback
        }
        if !loopbackListeners.isEmpty {
            result.append(NetworkObservation(
                kind: .localListenerObserved,
                title: "\(loopbackListeners.count) loopback \(loopbackListeners.count == 1 ? "listener was" : "listeners were") observed",
                detail: "The process accepts connections from this machine only. Traffic on a loopback address never reaches a network interface.",
                evidence: loopbackListeners.prefix(5).map {
                    "\($0.connection.processName) · \($0.connection.localEndpoint) · \($0.connection.transport.rawValue)"
                }))
        }

        let openListeners = all.filter {
            $0.connection.role == .listening && $0.connection.local.scope == .unspecified
        }
        if !openListeners.isEmpty {
            result.append(NetworkObservation(
                kind: .listenerOnAllInterfaces,
                title: "\(openListeners.count) \(openListeners.count == 1 ? "listener accepts" : "listeners accept") connections on every interface",
                detail: "The socket is bound to the wildcard address, so it can be reached from the local network as well as from this machine, subject to the firewall.",
                evidence: openListeners.prefix(5).map {
                    "\($0.connection.processName) · \($0.connection.localEndpoint) · \($0.connection.transport.rawValue)"
                }))
        }

        let internetHosts = hosts.filter { $0.scope == .internet }
        if !internetHosts.isEmpty {
            result.append(NetworkObservation(
                kind: .internetHostsObserved,
                title: "Connections to \(internetHosts.count) internet \(internetHosts.count == 1 ? "host" : "hosts") were observed",
                detail: "Counted by destination, over the life of this session. What travelled over those connections is not visible to App Anatomy.",
                evidence: internetHosts.prefix(5).map {
                    "\($0.displayName) · \($0.connectionCount) \($0.connectionCount == 1 ? "connection" : "connections")"
                }))
        }

        if all.contains(where: { $0.connection.family == .v6 }) {
            let count = all.count { $0.connection.family == .v6 }
            result.append(NetworkObservation(
                kind: .ipv6Observed,
                title: "IPv6 \(count == 1 ? "connection was" : "connections were") observed",
                detail: "\(count) of \(all.count) observed sockets used IPv6."))
        }

        if !restrictedProcesses.isEmpty {
            result.append(NetworkObservation(
                kind: .restrictedAccess,
                title: "Sockets of \(restrictedProcesses.count) \(restrictedProcesses.count == 1 ? "process" : "processes") could not be read",
                detail: "The kernel refuses descriptor lists for processes this user does not own. Their connections are absent from this session, which is not the same as their having none.",
                evidence: restrictedProcesses))
        }

        if hasSampled, all.isEmpty {
            result.append(NetworkObservation(
                kind: .noActivityObserved,
                title: "No network connections were observed during this session",
                detail: "This says what was seen while watching. It is not a statement that the application does not use the network."))
        }
        return result
    }
}

// MARK: - Filtering and sorting

/// What the pane is currently showing, kept out of the view so it can be tested.
struct NetworkFilter: Sendable, Equatable {
    enum Activity: String, Sendable, CaseIterable {
        case all = "All"
        case active = "Active"
        case closed = "Closed"
        case listening = "Listening"
    }

    enum Scope: String, Sendable, CaseIterable {
        case all = "All Scopes"
        case internet = "Internet"
        case localNetwork = "Local Network"
        case loopback = "Loopback"
    }

    enum Transport: String, Sendable, CaseIterable {
        case all = "All Protocols"
        case tcp = "TCP"
        case udp = "UDP"
    }

    var search = ""
    var activity = Activity.all
    var scope = Scope.all
    var transport = Transport.all

    var isFiltering: Bool {
        !search.isEmpty || activity != .all || scope != .all || transport != .all
    }

    func matches(_ record: ObservedConnection) -> Bool {
        let connection = record.connection
        switch activity {
        case .all: break
        case .active: if !record.isActive || connection.role == .listening { return false }
        case .closed: if record.isActive { return false }
        case .listening: if connection.role != .listening { return false }
        }
        switch scope {
        case .all: break
        case .internet: if connection.scope != .internet { return false }
        case .localNetwork: if connection.scope != .localNetwork { return false }
        case .loopback: if connection.scope != .loopback { return false }
        }
        switch transport {
        case .all: break
        case .tcp: if connection.transport != .tcp { return false }
        case .udp: if connection.transport != .udp { return false }
        }
        guard !search.isEmpty else { return true }
        let needle = search.lowercased()
        let haystack = [
            record.displayHost, record.hostname?.hostname, connection.remoteEndpoint,
            connection.localEndpoint, connection.processName, connection.component,
            connection.classification.rawValue, connection.transport.rawValue,
            connection.likelyService, connection.state, "\(connection.remotePort ?? connection.localPort)",
        ]
        return haystack.compactMap { $0?.lowercased() }.contains { $0.contains(needle) }
    }

    func apply(to connections: [ObservedConnection]) -> [ObservedConnection] {
        connections.filter(matches)
    }

    /// Hosts kept where at least one of their connections matches, with the others removed from
    /// the host rather than the host removed from the list.
    func apply(to hosts: [NetworkHost]) -> [NetworkHost] {
        hosts.compactMap { host in
            let kept = host.connections.filter(matches)
            guard !kept.isEmpty else { return nil }
            return NetworkHost(
                id: host.id, displayName: host.displayName, hostname: host.hostname,
                addresses: host.addresses, ports: host.ports, scope: host.scope,
                connections: kept, firstSeen: host.firstSeen, lastSeen: host.lastSeen)
        }
    }
}

/// The order a list is read in.
enum NetworkSort: String, Sendable, CaseIterable {
    case lastActivity = "Last Activity"
    case firstSeen = "First Seen"
    case host = "Host"
    case process = "Process"
    case connectionCount = "Connections"

    func apply(to connections: [ObservedConnection]) -> [ObservedConnection] {
        switch self {
        case .lastActivity: connections.sorted { $0.lastSeen > $1.lastSeen }
        case .firstSeen: connections.sorted { $0.firstSeen < $1.firstSeen }
        case .host: connections.sorted {
            $0.displayHost.localizedStandardCompare($1.displayHost) == .orderedAscending
        }
        case .process, .connectionCount: connections.sorted {
            $0.connection.processName.localizedStandardCompare($1.connection.processName) == .orderedAscending
        }
        }
    }

    func apply(to hosts: [NetworkHost]) -> [NetworkHost] {
        switch self {
        case .lastActivity: hosts.sorted { $0.lastSeen > $1.lastSeen }
        case .firstSeen: hosts.sorted { $0.firstSeen < $1.firstSeen }
        case .host: hosts.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        case .process: hosts.sorted {
            ($0.processNames.first ?? "").localizedStandardCompare($1.processNames.first ?? "") == .orderedAscending
        }
        case .connectionCount: hosts.sorted { $0.connectionCount > $1.connectionCount }
        }
    }
}
