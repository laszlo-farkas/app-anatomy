import Darwin
import Foundation

/// Lists the IPv4/IPv6 sockets held by a bundle's running processes, using `libproc` only.
///
/// This is a point-in-time snapshot of open sockets, not a traffic capture: connections that
/// opened and closed between samples are never observed, and no payload is read. Nothing is
/// injected, intercepted or decrypted, and no packet is ever generated on the application's
/// behalf — the inspector observes, and observing is all it does.
///
/// `libproc` is a supported interface that reports the socket table per process, which is
/// exactly what process attribution needs and is why nothing here shells out to `netstat` or
/// `lsof`. Sockets of processes owned by another user are not readable without rights App
/// Anatomy does not ask for, and those processes are named rather than silently dropped.
struct NetworkInspector: Sendable {
    /// A process may legitimately hold many descriptors; the cap keeps one sample bounded.
    var maximumDescriptorsPerProcess = 16_384

    func snapshot(for processes: [RunningProcess]) throws -> NetworkSnapshot {
        var connections: [NetworkConnection] = []
        var unreadable: [String] = []

        for process in processes {
            try Task.checkCancellation()
            do {
                connections += try sockets(of: process)
            } catch {
                unreadable.append(process.name)
            }
        }

        var issues: [String] = []
        let restricted = Set(unreadable).sorted()
        if !restricted.isEmpty {
            issues.append("Open sockets could not be read for: \(restricted.joined(separator: ", ")). The kernel refuses descriptor lists for processes this user does not own.")
        }
        return NetworkSnapshot(
            connections: Self.resolvingDirections(connections).sorted(by: Self.ordered),
            capturedAt: Date(),
            issues: issues,
            restrictedProcesses: restricted
        )
    }

    private func sockets(of process: RunningProcess) throws -> [NetworkConnection] {
        errno = 0
        let size = proc_pidinfo(process.pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else {
            switch Self.listingOutcome(code: errno) {
            case .empty, .gone: return []
            case .refused: throw NetworkInspectorError.descriptorsUnavailable
            }
        }
        let capacity = min(Int(size) / MemoryLayout<proc_fdinfo>.size, maximumDescriptorsPerProcess)
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
        errno = 0
        let written = proc_pidinfo(process.pid, PROC_PIDLISTFDS, 0, &descriptors,
                                   Int32(capacity * MemoryLayout<proc_fdinfo>.size))
        guard written > 0 else {
            switch Self.listingOutcome(code: errno) {
            case .empty, .gone: return []
            case .refused: throw NetworkInspectorError.descriptorsUnavailable
            }
        }

        var connections: [NetworkConnection] = []
        for descriptor in descriptors.prefix(Int(written) / MemoryLayout<proc_fdinfo>.size)
        where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let expected = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(process.pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, expected) == expected,
                  let connection = Self.connection(info, process: process)
            else { continue }
            connections.append(connection)
        }
        return connections
    }

    private static func connection(_ info: socket_fdinfo, process: RunningProcess) -> NetworkConnection? {
        let family: NetworkAddressFamily
        switch info.psi.soi_family {
        case AF_INET: family = .v4
        case AF_INET6: family = .v6
        default: return nil
        }
        let transport: NetworkTransport
        let socketInfo: in_sockinfo
        let tcpState: Int32?
        switch Int(info.psi.soi_kind) {
        case SOCKINFO_TCP:
            transport = .tcp
            socketInfo = info.psi.soi_proto.pri_tcp.tcpsi_ini
            tcpState = info.psi.soi_proto.pri_tcp.tcpsi_state
        case SOCKINFO_IN:
            transport = .udp
            socketInfo = info.psi.soi_proto.pri_in
            tcpState = nil
        default:
            return nil
        }

        // Ports are stored in network byte order inside the kernel structure.
        let localPort = UInt16(bigEndian: UInt16(truncatingIfNeeded: socketInfo.insi_lport))
        let remotePort = UInt16(bigEndian: UInt16(truncatingIfNeeded: socketInfo.insi_fport))
        // An IPv4 address lives behind 12 bytes of padding in the in4in6_addr union,
        // so the v4 and v6 members must be read through their own fields.
        let localAddress = family == .v4
            ? ipv4(socketInfo.insi_laddr.ina_46.i46a_addr4)
            : ipv6(socketInfo.insi_laddr.ina_6)
        let remoteAddress = family == .v4
            ? ipv4(socketInfo.insi_faddr.ina_46.i46a_addr4)
            : ipv6(socketInfo.insi_faddr.ina_6)
        let isConnected = remotePort != 0 && remoteAddress.map { !Self.unspecified.contains($0) } == true

        let role: NetworkConnection.Role
        if let tcpState {
            role = tcpState == TSI_S_LISTEN ? .listening : (isConnected && tcpState == TSI_S_ESTABLISHED ? .connected : .idle)
        } else {
            role = isConnected ? .connected : .listening
        }

        let local = NetworkEndpoint(address: localAddress ?? "Unknown", port: localPort, family: family)
        let remote = isConnected && remoteAddress != nil
            ? NetworkEndpoint(address: remoteAddress!, port: remotePort, family: family) : nil

        return NetworkConnection(
            process: process.identity,
            processName: process.name,
            component: process.component,
            classification: process.classification,
            transport: transport,
            family: family,
            local: local,
            remote: remote,
            state: tcpState.map(stateName),
            role: role,
            direction: role == .listening ? .listening : .unknown
        )
    }

    /// Reads the direction of each connection from the listeners of the same process.
    ///
    /// An accepted connection keeps the local port of the socket that accepted it, so a
    /// connection on a port this process is listening on came *in*. One on an ephemeral port
    /// the process is not listening on was opened from here. Neither is an observation of the
    /// handshake, and `NetworkDirection` carries the reason with the reading so the interface
    /// can present it as the inference it is.
    private static func resolvingDirections(_ connections: [NetworkConnection]) -> [NetworkConnection] {
        var listening: [pid_t: Set<ListeningPort>] = [:]
        for connection in connections where connection.role == .listening {
            listening[connection.processID, default: []]
                .insert(ListeningPort(port: connection.localPort, transport: connection.transport))
        }
        return connections.map { connection in
            guard connection.remote != nil, connection.role != .listening else { return connection }
            let port = ListeningPort(port: connection.localPort, transport: connection.transport)
            let direction = listening[connection.processID]?.contains(port) == true
                ? NetworkDirection.inbound(localPort: connection.localPort)
                : NetworkDirection.outbound
            return NetworkConnection(
                id: connection.id, process: connection.process, processName: connection.processName,
                component: connection.component, classification: connection.classification,
                transport: connection.transport, family: connection.family, local: connection.local,
                remote: connection.remote, state: connection.state, role: connection.role,
                direction: direction)
        }
    }

    private struct ListeningPort: Hashable {
        let port: UInt16
        let transport: NetworkTransport
    }

    /// What a `PROC_PIDLISTFDS` call that returned nothing actually means.
    ///
    /// A correctness fix, and a narrow one. Until it was made, every one of these came back as
    /// an empty list: a process whose sockets this user may not read was reported as a process
    /// with no sockets, which is a claim the call never established and the exact shape of
    /// mistake the rest of this engine exists to prevent. Only `errno` separates them, so only
    /// `errno` is read here — the refusal then travels the path the inspector already had for
    /// a process it could not examine, and nothing else about the model changes.
    enum ListingOutcome: Sendable, Equatable {
        /// The call succeeded and there was nothing to list.
        case empty
        /// The process exited. Not a permission problem, and not about the application.
        case gone
        /// macOS declined. The process's sockets exist and are not ours to see.
        case refused
    }

    static func listingOutcome(code: Int32) -> ListingOutcome {
        switch code {
        case 0: .empty
        case ESRCH: .gone
        default: .refused
        }
    }

    private static let unspecified: Set<String> = ["0.0.0.0", "::"]

    private static func ipv4(_ value: in_addr) -> String? {
        var storage = value
        return presentation { inet_ntop(AF_INET, &storage, $0, socklen_t(INET6_ADDRSTRLEN)) }
    }

    private static func ipv6(_ value: in6_addr) -> String? {
        var storage = value
        return presentation { inet_ntop(AF_INET6, &storage, $0, socklen_t(INET6_ADDRSTRLEN)) }
    }

    private static func presentation(_ convert: (UnsafeMutablePointer<CChar>) -> UnsafePointer<CChar>?) -> String? {
        var output = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard convert(&output) != nil else { return nil }
        return String(decoding: output.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The kernel's TCP state names, reported verbatim rather than reinterpreted.
    private static func stateName(_ state: Int32) -> String {
        switch state {
        case TSI_S_CLOSED: "Closed"
        case TSI_S_LISTEN: "Listen"
        case TSI_S_SYN_SENT: "SYN Sent"
        case TSI_S_SYN_RECEIVED: "SYN Received"
        case TSI_S_ESTABLISHED: "Established"
        case TSI_S__CLOSE_WAIT: "Close Wait"
        case TSI_S_FIN_WAIT_1: "FIN Wait 1"
        case TSI_S_CLOSING: "Closing"
        case TSI_S_LAST_ACK: "Last ACK"
        case TSI_S_FIN_WAIT_2: "FIN Wait 2"
        case TSI_S_TIME_WAIT: "Time Wait"
        default: "Unknown"
        }
    }

    private static func ordered(_ lhs: NetworkConnection, _ rhs: NetworkConnection) -> Bool {
        if lhs.processName != rhs.processName {
            return lhs.processName.localizedStandardCompare(rhs.processName) == .orderedAscending
        }
        if lhs.role != rhs.role { return lhs.role == .listening }
        if lhs.transport != rhs.transport { return lhs.transport == .tcp }
        return (lhs.remoteAddress ?? lhs.localAddress, lhs.remotePort ?? lhs.localPort)
            < (rhs.remoteAddress ?? rhs.localAddress, rhs.remotePort ?? rhs.localPort)
    }
}

enum NetworkInspectorError: LocalizedError {
    case descriptorsUnavailable
    var errorDescription: String? { "The open descriptors of this process could not be read." }
}
