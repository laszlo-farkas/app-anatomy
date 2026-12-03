import Darwin
import Foundation

// MARK: - Transport and family

/// The transport a socket speaks, as the kernel names it.
///
/// This is the transport and nothing above it. Port 443 is a port, not HTTPS; what travels over
/// a TCP connection is not visible from a socket table and is never claimed here.
enum NetworkTransport: String, Sendable, Codable, CaseIterable {
    case tcp = "TCP"
    case udp = "UDP"

    var symbol: String {
        switch self {
        case .tcp: "arrow.left.arrow.right"
        case .udp: "paperplane"
        }
    }
}

enum NetworkAddressFamily: String, Sendable, Codable, CaseIterable {
    case v4 = "IPv4"
    case v6 = "IPv6"
}

// MARK: - Scope

/// Where the other end of a socket is, judged from the address and nothing else.
///
/// An app talking to `127.0.0.1` is not talking to the internet, and a pane that counted the two
/// together would answer the question "does this app phone home" with a number that includes its
/// own developer tools. The judgement is arithmetic on the address — reserved ranges are defined,
/// not guessed — so it carries no uncertainty of its own.
enum NetworkScope: String, Sendable, Codable, CaseIterable {
    case loopback = "Loopback"
    case localNetwork = "Local Network"
    case internet = "Internet"
    /// The wildcard address a socket is bound to before it has a peer: `0.0.0.0` or `::`.
    case unspecified = "Unspecified"

    var symbol: String {
        switch self {
        case .loopback: "arrow.triangle.turn.up.right.circle"
        case .localNetwork: "house"
        case .internet: "globe"
        case .unspecified: "circle.dashed"
        }
    }

    var explanation: String {
        switch self {
        case .loopback: "This machine talking to itself. The traffic never reaches a network interface."
        case .localNetwork: "An address reserved for private networks, so the other end is on this network rather than on the internet."
        case .internet: "A publicly routable address, so the other end is reached over the internet."
        case .unspecified: "The wildcard address. A socket bound to it has no peer of its own."
        }
    }

    /// Which scope an address belongs to, from the reserved ranges rather than from a lookup.
    static func of(_ address: String, family: NetworkAddressFamily) -> NetworkScope {
        switch family {
        case .v4:
            guard let bytes = Self.octets(address, family: AF_INET) else { return .unspecified }
            return Self.ofIPv4(bytes)
        case .v6:
            guard let bytes = Self.octets(address, family: AF_INET6) else { return .unspecified }
            // An IPv4-mapped address is an IPv4 address written in IPv6 notation, and the
            // scope of ::ffff:127.0.0.1 is loopback whatever the notation says.
            if bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
                return Self.ofIPv4(Array(bytes[12...]))
            }
            if bytes.allSatisfy({ $0 == 0 }) { return .unspecified }
            if bytes.prefix(15).allSatisfy({ $0 == 0 }), bytes[15] == 1 { return .loopback }
            // fe80::/10 link-local, fc00::/7 unique local, ff00::/8 multicast.
            if bytes[0] == 0xFE, bytes[1] & 0xC0 == 0x80 { return .localNetwork }
            if bytes[0] & 0xFE == 0xFC { return .localNetwork }
            if bytes[0] == 0xFF { return .localNetwork }
            return .internet
        }
    }

    private static func ofIPv4(_ bytes: [UInt8]) -> NetworkScope {
        guard bytes.count == 4 else { return .unspecified }
        if bytes == [0, 0, 0, 0] { return .unspecified }
        if bytes[0] == 127 { return .loopback }
        if bytes[0] == 10 { return .localNetwork }
        if bytes[0] == 172, (16...31).contains(bytes[1]) { return .localNetwork }
        if bytes[0] == 192, bytes[1] == 168 { return .localNetwork }
        // Link-local, including the address a Mac gives itself when DHCP fails.
        if bytes[0] == 169, bytes[1] == 254 { return .localNetwork }
        // Multicast, which on a Mac is overwhelmingly Bonjour on the local link, and the
        // limited broadcast address.
        if (224...239).contains(bytes[0]) { return .localNetwork }
        if bytes == [255, 255, 255, 255] { return .localNetwork }
        return .internet
    }

    /// The address as bytes, or `nil` when it is not an address at all.
    private static func octets(_ address: String, family: Int32) -> [UInt8]? {
        var storage = [UInt8](repeating: 0, count: 16)
        let parsed = address.withCString { text in
            storage.withUnsafeMutableBytes { inet_pton(family, text, $0.baseAddress) }
        }
        guard parsed == 1 else { return nil }
        return family == AF_INET ? Array(storage.prefix(4)) : storage
    }
}

// MARK: - Service

/// What a port is *usually* for.
///
/// Registered port numbers are a convention, not an observation: anything may listen on 443 and
/// an application protocol is not visible from a socket table. Everything this type returns is
/// therefore presented as a likely service and never as the protocol in use.
enum NetworkService {
    private static let registered: [UInt16: String] = [
        20: "FTP Data", 21: "FTP", 22: "SSH", 23: "Telnet", 25: "SMTP", 53: "DNS",
        67: "DHCP", 68: "DHCP", 80: "HTTP", 88: "Kerberos", 110: "POP3", 123: "NTP",
        137: "NetBIOS", 143: "IMAP", 389: "LDAP", 443: "HTTPS", 445: "SMB", 465: "SMTPS",
        548: "AFP", 587: "SMTP Submission", 631: "IPP", 636: "LDAPS", 853: "DNS over TLS",
        993: "IMAPS", 995: "POP3S", 1900: "SSDP", 3306: "MySQL", 3478: "STUN",
        5060: "SIP", 5223: "Apple Push Notifications", 5228: "Google Services",
        5353: "Multicast DNS", 5432: "PostgreSQL", 5672: "AMQP", 6379: "Redis",
        8080: "HTTP (alternate)", 8443: "HTTPS (alternate)", 27017: "MongoDB",
    ]

    /// The service registered for a port, when there is one worth naming.
    static func likely(port: UInt16, transport: NetworkTransport) -> String? {
        // UDP on 443 is what HTTP/3 uses, but so is anything else that chose the port. §112:
        // the port is evidence of a possibility, not of a protocol.
        if transport == .udp, port == 443 { return "QUIC (possible)" }
        return registered[port]
    }
}

// MARK: - Endpoint

/// One end of a socket: an address, a port, and where that address is.
struct NetworkEndpoint: Sendable, Hashable, Codable {
    let address: String
    let port: UInt16
    let family: NetworkAddressFamily
    let scope: NetworkScope

    init(address: String, port: UInt16, family: NetworkAddressFamily) {
        self.address = address
        self.port = port
        self.family = family
        self.scope = NetworkScope.of(address, family: family)
    }

    /// The conventional written form, with IPv6 in brackets so the port is readable.
    var description: String {
        family == .v6 ? "[\(address)]:\(port)" : "\(address):\(port)"
    }

    func likelyService(_ transport: NetworkTransport) -> String? {
        NetworkService.likely(port: port, transport: transport)
    }
}

// MARK: - Direction

/// Which side opened a connection, and how firmly that can be said.
///
/// A socket snapshot does not record who called `connect`. What it does record is every socket
/// the process holds, and an accepted connection keeps the local port of the listener that
/// accepted it — so a connection whose local port is one this process is listening on was
/// accepted, and one on an ephemeral port was almost certainly opened from here. Both are
/// readings of the table rather than observations of the event, and both say so.
struct NetworkDirection: Sendable, Hashable, Codable {
    enum Value: String, Sendable, Codable, CaseIterable {
        case outbound = "Outbound"
        case inbound = "Inbound"
        case listening = "Listening"
        case unknown = "Unknown"

        var symbol: String {
            switch self {
            case .outbound: "arrow.up.right"
            case .inbound: "arrow.down.left"
            case .listening: "antenna.radiowaves.left.and.right"
            case .unknown: "questionmark"
            }
        }
    }

    let value: Value
    let confidence: RelationshipConfidence
    let reason: String

    static let unknown = NetworkDirection(
        value: .unknown, confidence: .unknown,
        reason: "A socket table does not record which side opened the connection.")

    static let listening = NetworkDirection(
        value: .listening, confidence: .confirmed,
        reason: "The socket is in the kernel's listen state, so it accepts connections rather than making them.")

    static func inbound(localPort: UInt16) -> NetworkDirection {
        NetworkDirection(
            value: .inbound, confidence: .likely,
            reason: "The local port \(localPort) is one this process is listening on, which is the port an accepted connection inherits.")
    }

    static let outbound = NetworkDirection(
        value: .outbound, confidence: .likely,
        reason: "The local port is ephemeral and the process is not listening on it, which is what a connection opened from this machine looks like.")
}

// MARK: - Connection

/// One IPv4/IPv6 socket held by a process belonging to an inspected bundle.
///
/// The identity is the process *and* both endpoints, never the descriptor number: a file
/// descriptor is reused within seconds of being closed, and keying on it would report one
/// connection's lifetime as another's. `role` separates a socket that accepts connections from
/// one that has a peer; `state` is the kernel's own TCP state name, repeated rather than
/// reinterpreted.
struct NetworkConnection: Identifiable, Sendable {
    typealias Transport = NetworkTransport
    typealias Family = NetworkAddressFamily

    enum Role: String, Sendable, Codable, CaseIterable {
        case listening = "Listening"
        case connected = "Connected"
        /// A socket with no peer that is not listening either: bound, closing, or waiting.
        case idle = "Idle"

        var symbol: String {
            switch self {
            case .listening: "antenna.radiowaves.left.and.right"
            case .connected: "arrow.left.arrow.right"
            case .idle: "circle.dashed"
            }
        }
    }

    let id: String
    /// PID *and* start time, so a number the kernel hands out twice reads as a new process.
    let process: ProcessIdentity
    let processName: String
    /// The bundle-relative component the process was launched from, when it is inside the bundle.
    let component: String?
    let classification: ProcessClassification
    let transport: Transport
    let family: Family
    let local: NetworkEndpoint
    let remote: NetworkEndpoint?
    /// The kernel's TCP state name, or `nil` for UDP, which is stateless.
    let state: String?
    let role: Role
    let direction: NetworkDirection

    init(id: String? = nil, process: ProcessIdentity, processName: String,
         component: String? = nil, classification: ProcessClassification = .unknown,
         transport: Transport, family: Family, local: NetworkEndpoint,
         remote: NetworkEndpoint? = nil, state: String? = nil, role: Role,
         direction: NetworkDirection = .unknown) {
        self.process = process
        self.processName = processName
        self.component = component
        self.classification = classification
        self.transport = transport
        self.family = family
        self.local = local
        self.remote = remote
        self.state = state
        self.role = role
        self.direction = direction
        self.id = id ?? Self.identifier(process: process, transport: transport,
                                        local: local, remote: remote)
    }

    /// The identity used to recognise the same connection in a later sample.
    ///
    /// The process start time is part of it, so a reused PID opens a new connection rather than
    /// continuing an old one, and both endpoints are, so two sockets of one process to the same
    /// host on different local ports stay two connections.
    static func identifier(process: ProcessIdentity, transport: NetworkTransport,
                           local: NetworkEndpoint, remote: NetworkEndpoint?) -> String {
        let started = process.startedAt.map { "\($0.timeIntervalSince1970)" } ?? "?"
        return "\(process.pid)@\(started)\u{1}\(transport.rawValue)\u{1}\(local.description)\u{1}\(remote?.description ?? "-")"
    }

    var processID: pid_t { process.pid }
    var localAddress: String { local.address }
    var localPort: UInt16 { local.port }
    var remoteAddress: String? { remote?.address }
    var remotePort: UInt16? { remote?.port }
    var localEndpoint: String { local.description }
    var remoteEndpoint: String? { remote?.description }

    /// Where the other end is. A listening socket is described by where it can be reached from,
    /// which is its own local address.
    var scope: NetworkScope { (remote ?? local).scope }

    /// The service the port is registered for, which is a fact about the port only.
    var likelyService: String? { (remote ?? local).likelyService(transport) }

    /// The executable's component path, or the process name when it runs from outside the bundle.
    var componentLabel: String { component ?? processName }

    /// What to call this connection in a list: the remote end where there is one, the local end
    /// for a listener, because that is the address it can be reached at.
    var title: String { remoteEndpoint ?? localEndpoint }

    /// The key a host aggregation groups by before any hostname is known.
    var hostKey: String { remote?.address ?? local.address }
}

extension NetworkConnection {
    /// The shape the earlier revision was built with, kept because it reads well in tests and
    /// in fixtures where the endpoints are the point and the identity is not.
    init(id: String, processID: pid_t, processName: String, transport: Transport, family: Family,
         localAddress: String, localPort: UInt16, remoteAddress: String? = nil,
         remotePort: UInt16? = nil, state: String? = nil, role: Role,
         component: String? = nil, classification: ProcessClassification = .unknown,
         direction: NetworkDirection = .unknown, startedAt: Date? = nil) {
        let remote = remoteAddress.map {
            NetworkEndpoint(address: $0, port: remotePort ?? 0, family: family)
        }
        self.init(id: id, process: ProcessIdentity(pid: processID, startedAt: startedAt),
                  processName: processName, component: component, classification: classification,
                  transport: transport, family: family,
                  local: NetworkEndpoint(address: localAddress, port: localPort, family: family),
                  remote: remote, state: state, role: role, direction: direction)
    }
}

// MARK: - Snapshot

/// One sampling of a bundle's sockets. `issues` records what could not be read.
///
/// A snapshot that could not read a process is not a snapshot with nothing in it, which is why
/// the processes the kernel refused are carried by name rather than folded into a count of zero.
struct NetworkSnapshot: Sendable {
    let connections: [NetworkConnection]
    let capturedAt: Date
    let issues: [String]
    /// Processes whose descriptor lists this user may not read.
    let restrictedProcesses: [String]

    init(connections: [NetworkConnection], capturedAt: Date, issues: [String] = [],
         restrictedProcesses: [String] = []) {
        self.connections = connections
        self.capturedAt = capturedAt
        self.issues = issues
        self.restrictedProcesses = restrictedProcesses
    }

    static let empty = NetworkSnapshot(connections: [], capturedAt: .distantPast)

    /// Whether any part of this sample was refused, which is a different answer from "none".
    var isRestricted: Bool { !restrictedProcesses.isEmpty }
}
