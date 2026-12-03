import Foundation

/// A network session as text, for a bug report, a diff or a script.
///
/// Export is an explicit act, and for this pane more so than for any other. A list of the hosts
/// an application reached is a list of what somebody was doing at a particular minute, and the
/// hostnames themselves can be as revealing as the contents App Anatomy never reads. Hence the
/// redaction options: a session can be handed to a developer with the local addresses removed,
/// or with every address removed and only the shape of the activity left.
///
/// Everything written is what was observed, with the reasons attached. A hostname carries the
/// source it came from and how far it can be trusted, so a document that ends up in an issue
/// tracker can be argued with rather than believed.
enum NetworkExport {
    /// What to leave out. Nothing is redacted unless asked for, because a document that quietly
    /// dropped things would be a document nobody could rely on.
    struct Redaction: Sendable, Equatable {
        var localAddresses = false
        var remoteAddresses = false

        static let none = Redaction()

        func local(_ endpoint: NetworkEndpoint) -> String {
            localAddresses ? "[redacted]:\(endpoint.port)" : endpoint.description
        }

        func remote(_ endpoint: NetworkEndpoint?) -> String? {
            guard let endpoint else { return nil }
            return remoteAddresses ? "[redacted]:\(endpoint.port)" : endpoint.description
        }

        func address(_ value: String, isLocal: Bool) -> String {
            (isLocal ? localAddresses : remoteAddresses) ? "[redacted]" : value
        }

        var isRedacting: Bool { localAddresses || remoteAddresses }

        /// Takes the addresses out of a written sentence.
        ///
        /// Event titles and observations are prose, and prose quotes addresses. A redaction
        /// that only cleaned the structured fields would hand somebody a document they
        /// believed was redacted and was not, which is worse than not offering it.
        func scrub(_ text: String, addresses: Set<String>) -> String {
            guard isRedacting, !addresses.isEmpty else { return text }
            // Longest first, so 10.0.0.1 inside 10.0.0.12 cannot leave a fragment behind.
            return addresses.sorted { $0.count > $1.count }
                .reduce(text) { $0.replacingOccurrences(of: $1, with: "[redacted]") }
        }
    }

    // MARK: JSON

    /// A flat shape rather than the model's, so the model can change and documents already
    /// written can still be read.
    struct Document: Codable, Sendable {
        struct Session: Codable, Sendable {
            let application: String
            let path: String
            let bundleIdentifier: String?
            let startedAt: Date?
            let lastCaptureAt: Date?
            let state: String
            let redactedLocalAddresses: Bool
            let redactedRemoteAddresses: Bool
        }

        struct Capability: Codable, Sendable {
            let sandboxed: String
            let networkClient: String
            let networkServer: String
            let explanation: String
        }

        struct Hostname: Codable, Sendable {
            let hostname: String
            let confidence: String
            let source: String
            let observedAt: Date
        }

        struct Connection: Codable, Sendable {
            let pid: Int32
            let processStartedAt: Date?
            let process: String
            let component: String?
            let classification: String
            let transport: String
            let addressFamily: String
            let localEndpoint: String
            let remoteEndpoint: String?
            let hostname: Hostname?
            let scope: String
            let likelyService: String?
            let transportState: String?
            let role: String
            let direction: String
            let directionConfidence: String
            let directionReason: String
            let firstSeen: Date
            let lastSeen: Date
            let active: Bool
            let durationSeconds: Double
        }

        struct Host: Codable, Sendable {
            let name: String
            let hostname: Hostname?
            let addresses: [String]
            let ports: [UInt16]
            let scope: String
            let connectionCount: Int
            let activeCount: Int
            let processes: [String]
            let firstSeen: Date
            let lastSeen: Date
        }

        struct Event: Codable, Sendable {
            let timestamp: Date
            let kind: String
            let title: String
            let detail: String?
            let pid: Int32?
        }

        struct Observation: Codable, Sendable {
            let kind: String
            let title: String
            let detail: String
            let evidence: [String]
        }

        struct Feature: Codable, Sendable {
            let name: String
            let availability: String
            let detail: String
        }

        /// What was sent and received. Neither is knowable, and the document says so in the
        /// place the numbers would otherwise sit.
        struct Traffic: Codable, Sendable {
            let bytesSent: Determination<UInt64>
            let bytesReceived: Determination<UInt64>

            static let unmeasurable = Traffic(
                bytesSent: .absent(.unavailable(
                    because: "No per-connection byte counter is offered to a process reading the socket table, and App Anatomy will not reach for a private interface to invent one.")),
                bytesReceived: .absent(.unavailable(
                    because: "No per-connection byte counter is offered to a process reading the socket table, and App Anatomy will not reach for a private interface to invent one.")))
        }

        /// The written-down schema, so a document already parsed keeps parsing.
        let schema = "appanatomy.network/1"
        let generatedAt: Date
        let session: Session
        /// Carried as determinations rather than omitted, so a reader of the document is told
        /// that the figure is unmeasurable rather than left to assume it is zero or that
        /// nobody thought about it.
        let traffic: Traffic
        let capability: Capability
        let summary: [String: Int]
        let hosts: [Host]
        let connections: [Connection]
        let events: [Event]
        let observations: [Observation]
        let features: [Feature]
        let issues: [String]
        /// What this document is not, stated inside the document.
        let limits: [String]
    }

    static func document(_ recorder: NetworkSessionRecorder, application: URL,
                         bundleIdentifier: String?, capability: NetworkCapability,
                         features: NetworkFeatureReport, state: NetworkCaptureState,
                         redaction: Redaction = .none, now: Date = Date()) -> Document {
        // What has to disappear from the prose as well as from the fields.
        var secrets: Set<String> = []
        for record in recorder.connections {
            if redaction.remoteAddresses, let remote = record.connection.remote {
                secrets.insert(remote.address)
            }
            if redaction.localAddresses { secrets.insert(record.connection.local.address) }
        }
        func hostname(_ value: HostnameResolution?) -> Document.Hostname? {
            value.map { Document.Hostname(hostname: $0.hostname, confidence: $0.confidence.rawValue,
                                          source: $0.source.rawValue, observedAt: $0.observedAt) }
        }
        let summary = recorder.summary
        return Document(
            generatedAt: now,
            session: Document.Session(
                application: application.lastPathComponent, path: application.path,
                bundleIdentifier: bundleIdentifier, startedAt: recorder.startedAt,
                lastCaptureAt: recorder.lastCaptureAt, state: state.rawValue,
                redactedLocalAddresses: redaction.localAddresses,
                redactedRemoteAddresses: redaction.remoteAddresses),
            traffic: .unmeasurable,
            capability: Document.Capability(
                sandboxed: capability.sandbox.rawValue, networkClient: capability.client.rawValue,
                networkServer: capability.server.rawValue, explanation: capability.explanation),
            summary: [
                "activeConnections": summary.activeConnections,
                "sessionConnections": summary.sessionConnections,
                "hosts": summary.hosts, "processes": summary.processes,
                "listeners": summary.listeners, "tcp": summary.tcp, "udp": summary.udp,
                "internet": summary.internet, "localNetwork": summary.localNetwork,
                "loopback": summary.loopback,
            ],
            hosts: recorder.hosts.map { host in
                Document.Host(
                    name: redaction.remoteAddresses && host.hostname == nil
                        ? "[redacted]" : host.displayName,
                    hostname: hostname(host.hostname),
                    addresses: host.addresses.map { redaction.address($0, isLocal: false) },
                    ports: host.ports, scope: host.scope.rawValue,
                    connectionCount: host.connectionCount, activeCount: host.activeCount,
                    processes: host.processNames, firstSeen: host.firstSeen, lastSeen: host.lastSeen)
            },
            connections: recorder.connections.map { record in
                let connection = record.connection
                return Document.Connection(
                    pid: connection.processID, processStartedAt: connection.process.startedAt,
                    process: connection.processName, component: connection.component,
                    classification: connection.classification.rawValue,
                    transport: connection.transport.rawValue,
                    addressFamily: connection.family.rawValue,
                    localEndpoint: redaction.local(connection.local),
                    remoteEndpoint: redaction.remote(connection.remote),
                    hostname: hostname(record.hostname), scope: connection.scope.rawValue,
                    likelyService: connection.likelyService, transportState: connection.state,
                    role: connection.role.rawValue, direction: connection.direction.value.rawValue,
                    directionConfidence: connection.direction.confidence.rawValue,
                    directionReason: connection.direction.reason,
                    firstSeen: record.firstSeen, lastSeen: record.lastSeen,
                    active: record.isActive, durationSeconds: record.duration(at: now).seconds)
            },
            events: recorder.events.map {
                Document.Event(timestamp: $0.timestamp, kind: $0.kind.rawValue,
                               title: redaction.scrub($0.title, addresses: secrets),
                               detail: $0.detail.map { redaction.scrub($0, addresses: secrets) },
                               pid: $0.process?.pid)
            },
            observations: recorder.observations(at: now).map {
                Document.Observation(kind: $0.kind.rawValue,
                                     title: redaction.scrub($0.title, addresses: secrets),
                                     detail: redaction.scrub($0.detail, addresses: secrets),
                                     evidence: $0.evidence.map { redaction.scrub($0, addresses: secrets) })
            },
            features: features.features.map {
                Document.Feature(name: $0.name, availability: $0.availability.rawValue,
                                 detail: $0.detail)
            },
            issues: recorder.issues,
            limits: Self.limits)
    }

    static func json(_ recorder: NetworkSessionRecorder, application: URL,
                     bundleIdentifier: String?, capability: NetworkCapability,
                     features: NetworkFeatureReport, state: NetworkCaptureState,
                     redaction: Redaction = .none, now: Date = Date()) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let value = document(recorder, application: application, bundleIdentifier: bundleIdentifier,
                             capability: capability, features: features, state: state,
                             redaction: redaction, now: now)
        guard let data = try? encoder.encode(value),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    // MARK: Markdown

    static func markdown(_ recorder: NetworkSessionRecorder, application: URL,
                         bundleIdentifier: String?, capability: NetworkCapability,
                         features: NetworkFeatureReport, state: NetworkCaptureState,
                         redaction: Redaction = .none, now: Date = Date()) -> String {
        var lines: [String] = []
        let time = Date.FormatStyle(date: .omitted, time: .standard)
        let summary = recorder.summary
        lines.append("# Network Session — \(application.lastPathComponent)")
        lines.append("")
        lines.append("- Path: `\(application.path)`")
        if let bundleIdentifier { lines.append("- Bundle identifier: `\(bundleIdentifier)`") }
        lines.append("- Capture: **\(state.rawValue)**")
        if let started = recorder.startedAt {
            lines.append("- Session started: \(started.formatted(time))")
        }
        if let captured = recorder.lastCaptureAt {
            lines.append("- Last sample: \(captured.formatted(time))")
        }
        if redaction.localAddresses { lines.append("- Local addresses redacted") }
        if redaction.remoteAddresses { lines.append("- Remote addresses redacted") }
        lines.append("")

        lines.append("## Capability")
        lines.append("")
        lines.append("| Declared | State |")
        lines.append("| --- | --- |")
        lines.append("| App Sandbox | \(capability.sandbox.rawValue) |")
        lines.append("| Outgoing connections | \(capability.clientSummary) |")
        lines.append("| Incoming connections | \(capability.serverSummary) |")
        lines.append("")
        lines.append(capability.explanation)
        lines.append("")

        lines.append("## Observed activity")
        lines.append("")
        lines.append("- Active connections: \(summary.activeConnections)")
        lines.append("- Connections this session: \(summary.sessionConnections)")
        lines.append("- Hosts: \(summary.hosts)")
        lines.append("- Processes with sockets: \(summary.processes)")
        lines.append("- Listening sockets: \(summary.listeners)")
        lines.append("- TCP: \(summary.tcp) · UDP: \(summary.udp)")
        lines.append("- Internet: \(summary.internet) · Local network: \(summary.localNetwork) · Loopback: \(summary.loopback)")
        lines.append("")

        let hosts = recorder.hosts
        if !hosts.isEmpty {
            lines.append("## Hosts")
            lines.append("")
            lines.append("| Host | Scope | Connections | Active | Processes | Hostname |")
            lines.append("| --- | --- | ---: | ---: | --- | --- |")
            for host in hosts {
                let name = redaction.remoteAddresses && host.hostname == nil
                    ? "[redacted]" : host.displayName
                let resolved = host.hostname.map { "\($0.hostname) (\($0.confidence.rawValue), \($0.source.rawValue))" } ?? "Unknown"
                lines.append("| `\(name)` | \(host.scope.rawValue) | \(host.connectionCount) | \(host.activeCount) | \(host.processNames.joined(separator: ", ")) | \(resolved) |")
            }
            lines.append("")
            lines.append("Connection counts are of transport connections, not of requests: one connection may carry many, and none of them are visible to App Anatomy.")
            lines.append("")
        }

        let connections = recorder.connections
        if !connections.isEmpty {
            lines.append("## Connections")
            lines.append("")
            lines.append("| Remote | Local | Transport | State | Process | PID | Direction | First seen | Last seen |")
            lines.append("| --- | --- | --- | --- | --- | ---: | --- | --- | --- |")
            for record in connections {
                let connection = record.connection
                lines.append("| `\(redaction.remote(connection.remote) ?? "—")` | `\(redaction.local(connection.local))` | \(connection.transport.rawValue) · \(connection.family.rawValue) | \(connection.state ?? record.status) | \(connection.processName) | \(connection.processID) | \(connection.direction.value.rawValue) (\(connection.direction.confidence.rawValue)) | \(record.firstSeen.formatted(time)) | \(record.lastSeen.formatted(time)) |")
            }
            lines.append("")
        }

        let observations = recorder.observations(at: now)
        if !observations.isEmpty {
            var secrets: Set<String> = []
            for record in recorder.connections {
                if redaction.remoteAddresses, let remote = record.connection.remote {
                    secrets.insert(remote.address)
                }
                if redaction.localAddresses { secrets.insert(record.connection.local.address) }
            }
            lines.append("## Observations")
            lines.append("")
            for observation in observations {
                lines.append("- **\(redaction.scrub(observation.title, addresses: secrets)).** \(redaction.scrub(observation.detail, addresses: secrets))")
                for evidence in observation.evidence {
                    lines.append("  - \(redaction.scrub(evidence, addresses: secrets))")
                }
            }
            lines.append("")
        }

        if !recorder.issues.isEmpty {
            lines.append("## Issues")
            lines.append("")
            for issue in recorder.issues { lines.append("- \(issue)") }
            lines.append("")
        }

        lines.append("## What this is not")
        lines.append("")
        for limit in Self.limits { lines.append("- \(limit)") }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// The limits of the method, carried in every document so they cannot be lost in the retell.
    static let limits = [
        "Sampled, not captured. A connection that opened and closed between two samples was never seen.",
        "Metadata only. No payload, header or packet content is read, no certificate is installed and nothing is decrypted.",
        "No traffic volume. macOS publishes no per-connection byte counts through a supported interface.",
        "A port is not a protocol. A likely service is what the port is registered for, never what was spoken over it.",
        "A reverse-resolved hostname is what the address's owner publishes, not proof of the name the application asked for.",
        "A connection is attributed to the process holding the socket. Which framework inside that process opened it is not observable and is not claimed.",
        "Traffic that a system service carries on an application's behalf belongs to that service's process and is not attributed here.",
    ]
}
