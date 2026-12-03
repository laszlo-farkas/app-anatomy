import Darwin
import Foundation

/// Puts names to the addresses a session observed, on request.
///
/// Deliberately not automatic. A reverse lookup sends the address the application connected to
/// out to a name server, which turns a purely local observation into a query somebody else can
/// see, so it happens when a reader asks for it and not before. Nothing is written to disk and
/// nothing outlives the session: the cache exists so the same address is not looked up forty
/// times in one afternoon, not to build a picture of where anybody goes.
///
/// What comes back is what the address's owner publishes about it. That is not proof of the
/// name the application asked for — a shared host answers with one name for a hundred sites —
/// so a reverse answer is `likely` and never `confirmed`. Loopback is the exception, and only
/// because it needs no query to answer.
actor NetworkHostResolver {
    /// `nil` inside the cache means "looked up, and there was no name", which is an answer.
    private var cache: [String: HostnameResolution?] = [:]
    /// Lookups are serialised in batches so a session with two hundred addresses does not open
    /// two hundred resolver queries at once.
    var batchSize = 8

    func cached(_ address: String) -> HostnameResolution? {
        cache[address] ?? nil
    }

    func clear() { cache = [:] }

    /// Resolves the addresses that have no answer yet, in batches, and returns what was found.
    func resolve(_ addresses: [String]) async -> [String: HostnameResolution] {
        var found: [String: HostnameResolution] = [:]
        let pending = addresses.filter { cache[$0] == nil }
        for batch in stride(from: 0, to: pending.count, by: batchSize) {
            let slice = Array(pending[batch..<min(batch + batchSize, pending.count)])
            let results = await withTaskGroup(of: (String, HostnameResolution?).self) { group in
                for address in slice {
                    group.addTask { (address, await Self.lookup(address)) }
                }
                var collected: [(String, HostnameResolution?)] = []
                for await result in group { collected.append(result) }
                return collected
            }
            for (address, resolution) in results {
                cache[address] = .some(resolution)
                if let resolution { found[address] = resolution }
            }
            if Task.isCancelled { break }
        }
        return found
    }

    /// One address, off the actor so a slow resolver never blocks the others.
    private static func lookup(_ address: String) async -> HostnameResolution? {
        // Loopback is loopback by definition. Asking a name server about it would be a query
        // with a known answer, which is a query not worth anybody seeing.
        if address == "127.0.0.1" || address == "::1" {
            return HostnameResolution(hostname: "localhost", confidence: .confirmed,
                                      source: .systemResolution, observedAt: Date())
        }
        let name = await Task.detached(priority: .utility) { reverse(address) }.value
        guard let name, name != address else { return nil }
        return HostnameResolution(hostname: name, confidence: .likely,
                                  source: .reverseDNS, observedAt: Date())
    }

    /// The reverse lookup itself, through the system resolver. Blocking, hence the detached task.
    private static func reverse(_ address: String) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        var v4 = in_addr()
        if address.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            var sockaddress = sockaddr_in()
            sockaddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sockaddress.sin_family = sa_family_t(AF_INET)
            sockaddress.sin_addr = v4
            let status = withUnsafePointer(to: &sockaddress) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host,
                                socklen_t(NI_MAXHOST), nil, 0, NI_NAMEREQD)
                }
            }
            return status == 0 ? String(cString: host) : nil
        }
        var v6 = in6_addr()
        guard address.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 else { return nil }
        var sockaddress = sockaddr_in6()
        sockaddress.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        sockaddress.sin6_family = sa_family_t(AF_INET6)
        sockaddress.sin6_addr = v6
        let status = withUnsafePointer(to: &sockaddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in6>.size), &host,
                            socklen_t(NI_MAXHOST), nil, 0, NI_NAMEREQD)
            }
        }
        return status == 0 ? String(cString: host) : nil
    }
}
