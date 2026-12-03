import Foundation

/// Something that happened to an application while it was being watched.
///
/// The live view answers "what is running now"; the events answer "what happened since I
/// started looking", which is the question that catches the helper that started, did its work
/// and left before anybody refreshed. An event is a record of an observation, so it carries the
/// moment it was made rather than a moment it was inferred.
struct RuntimeEvent: Identifiable, Sendable {
    enum Kind: String, Sendable, Codable, CaseIterable {
        case sessionStarted = "Inspection Started"
        case sessionEnded = "Inspection Ended"
        case applicationLaunched = "Application Launched"
        case applicationExited = "Application Exited"
        case processStarted = "Process Started"
        case processExited = "Process Exited"
        case relationshipDiscovered = "Component Discovered"
        case accessRestricted = "Access Restricted"
        case connectionOpened = "Connection Opened"
        case connectionClosed = "Connection Closed"
        case listenerStarted = "Started Listening"
        case listenerStopped = "Stopped Listening"
        case hostResolved = "Host Resolved"

        var symbol: String {
            switch self {
            case .sessionStarted: "record.circle"
            case .sessionEnded: "stop.circle"
            case .applicationLaunched: "play.circle"
            case .applicationExited: "stop.circle"
            case .processStarted: "plus.circle"
            case .processExited: "minus.circle"
            case .relationshipDiscovered: "link.circle"
            case .accessRestricted: "lock.circle"
            case .connectionOpened: "arrow.up.right.circle"
            case .connectionClosed: "arrow.down.left.circle"
            case .listenerStarted, .listenerStopped: "antenna.radiowaves.left.and.right.circle"
            case .hostResolved: "globe"
            }
        }

        /// Whether the event is about the network, which is what the timeline filter offers.
        var isNetwork: Bool {
            switch self {
            case .connectionOpened, .connectionClosed, .listenerStarted, .listenerStopped,
                 .hostResolved:
                true
            default: false
            }
        }
    }

    let id: UUID
    let timestamp: Date
    let kind: Kind
    let process: ProcessIdentity?
    let title: String
    let detail: String?

    init(id: UUID = UUID(), timestamp: Date, kind: Kind, process: ProcessIdentity? = nil,
         title: String, detail: String? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.process = process
        self.title = title
        self.detail = detail
    }
}

/// One reading of what an application was consuming, for the bounded recent history.
///
/// `cpuPercentage` is optional because a rate needs two samples and the first one has no
/// predecessor. A zero would read as "measured, and idle", which is a different claim from
/// "not measured yet", and the charts would open on a floor that was never observed.
///
/// The memory and thread readings are optional for exactly the same reason, arrived at later.
/// macOS refuses the metrics of a process running as another user, so a privileged helper
/// reports no footprint at all — and a chart that plotted that as zero drew a flat line along
/// the floor, which is a measurement, for a process nothing was ever measured on.
struct ResourceSample: Identifiable, Sendable {
    let id: UUID
    let timestamp: Date
    let cpuPercentage: Double?
    let residentBytes: UInt64?
    let footprintBytes: UInt64?
    let threadCount: Int?
    let processCount: Int

    init(id: UUID = UUID(), timestamp: Date, cpuPercentage: Double?, residentBytes: UInt64?,
         footprintBytes: UInt64?, threadCount: Int?, processCount: Int) {
        self.id = id
        self.timestamp = timestamp
        self.cpuPercentage = cpuPercentage
        self.residentBytes = residentBytes
        self.footprintBytes = footprintBytes
        self.threadCount = threadCount
        self.processCount = processCount
    }
}

/// A process seen during the session, whether or not it is still running.
///
/// Kept because most of what an application does at runtime is done by processes that do not
/// survive until somebody looks. An XPC service that ran for four seconds is the answer to a
/// real question, and a monitor that only ever shows the current table cannot answer it.
struct ObservedProcess: Identifiable, Sendable {
    enum Lifecycle: String, Sendable {
        case running = "Running"
        case exited = "Exited"
        /// Seen once and then not seen again for a reason other than exiting — a sample that
        /// could not read the process, most often.
        case unknown = "Unknown"
    }

    let identity: ProcessIdentity
    let name: String
    let classification: ProcessClassification
    let executableURL: URL
    let component: String?
    let firstSeen: Date
    var lastSeen: Date
    var lifecycle: Lifecycle

    var id: ProcessIdentity { identity }

    /// How long the process lived, measured from the kernel's start time where it is known and
    /// from the first sample that saw it otherwise. The second is a lower bound, not a lifetime.
    var lifetime: Duration? {
        let start = identity.startedAt ?? firstSeen
        guard lastSeen > start else { return nil }
        return .seconds(lastSeen.timeIntervalSince(start))
    }

    /// Whether the lifetime is only as long as the watching, which makes it a floor.
    var isLifetimeBounded: Bool { identity.startedAt == nil }

    init(_ process: RunningProcess, firstSeen: Date, lastSeen: Date,
         lifecycle: Lifecycle = .running) {
        self.identity = process.identity
        self.name = process.name
        self.classification = process.classification
        self.executableURL = process.executableURL
        self.component = process.component
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.lifecycle = lifecycle
    }
}
