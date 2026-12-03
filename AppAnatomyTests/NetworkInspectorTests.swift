import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The network inspector, exercised against hand-built samples and against this test process.
///
/// The recorder has no system calls in it on purpose, which is what makes the awkward cases
/// testable here rather than only observable on a busy Mac: a connection that closes between two
/// samples, a PID the kernel handed out twice, a sample the kernel refused, a session that runs
/// long enough to need bounding.
final class NetworkInspectorTests: XCTestCase {
    // MARK: Builders

    private func endpoint(_ address: String, _ port: UInt16,
                          _ family: NetworkAddressFamily = .v4) -> NetworkEndpoint {
        NetworkEndpoint(address: address, port: port, family: family)
    }

    private func connection(pid: pid_t = 4217, started: Date = Date(timeIntervalSince1970: 1000),
                            name: String = "Fixture", component: String? = "Contents/MacOS/Fixture",
                            classification: ProcessClassification = .main,
                            transport: NetworkTransport = .tcp,
                            family: NetworkAddressFamily = .v4,
                            local: NetworkEndpoint? = nil, remote: NetworkEndpoint? = nil,
                            state: String? = "Established",
                            role: NetworkConnection.Role = .connected) -> NetworkConnection {
        NetworkConnection(
            process: ProcessIdentity(pid: pid, startedAt: started), processName: name,
            component: component, classification: classification, transport: transport,
            family: family, local: local ?? endpoint("192.168.1.42", 52384, family),
            remote: remote ?? endpoint("93.184.216.34", 443, family), state: state, role: role,
            direction: role == .listening ? .listening : .outbound)
    }

    /// A listening socket, which is a different shape: a local address and no peer at all.
    private func listener(pid: pid_t = 4217, name: String = "Fixture",
                          transport: NetworkTransport = .tcp,
                          family: NetworkAddressFamily = .v4,
                          local: NetworkEndpoint) -> NetworkConnection {
        NetworkConnection(
            process: ProcessIdentity(pid: pid, startedAt: Date(timeIntervalSince1970: 1000)),
            processName: name, component: "Contents/MacOS/Fixture", classification: .main,
            transport: transport, family: family, local: local, remote: nil,
            state: transport == .tcp ? "Listen" : nil, role: .listening, direction: .listening)
    }

    private func snapshot(_ connections: [NetworkConnection], at moment: Date,
                          restricted: [String] = []) -> NetworkSnapshot {
        NetworkSnapshot(connections: connections, capturedAt: moment,
                        issues: restricted.isEmpty ? [] : ["Open sockets could not be read."],
                        restrictedProcesses: restricted)
    }

    private func process(_ pid: pid_t, classification: ProcessClassification) -> RunningProcess {
        RunningProcess(identity: ProcessIdentity(pid: pid, startedAt: Date(timeIntervalSince1970: 1000)),
                       parentID: 1, name: "Fixture",
                       executableURL: URL(fileURLWithPath: "/Applications/Fixture.app/Contents/MacOS/Fixture"),
                       component: "Contents/MacOS/Fixture", classification: classification)
    }

    // MARK: Scope

    func testScopeIsDecidedByTheReservedRangesRatherThanByALookup() {
        XCTAssertEqual(NetworkScope.of("127.0.0.1", family: .v4), .loopback)
        XCTAssertEqual(NetworkScope.of("127.11.22.33", family: .v4), .loopback)
        XCTAssertEqual(NetworkScope.of("10.0.0.5", family: .v4), .localNetwork)
        XCTAssertEqual(NetworkScope.of("172.16.0.1", family: .v4), .localNetwork)
        XCTAssertEqual(NetworkScope.of("172.32.0.1", family: .v4), .internet,
                       "172.32 is outside the private block, which ends at 172.31.")
        XCTAssertEqual(NetworkScope.of("192.168.1.42", family: .v4), .localNetwork)
        XCTAssertEqual(NetworkScope.of("169.254.3.4", family: .v4), .localNetwork)
        XCTAssertEqual(NetworkScope.of("224.0.0.251", family: .v4), .localNetwork,
                       "Multicast on a Mac is Bonjour on the local link.")
        XCTAssertEqual(NetworkScope.of("93.184.216.34", family: .v4), .internet)
        XCTAssertEqual(NetworkScope.of("0.0.0.0", family: .v4), .unspecified)
    }

    func testIPv6ScopeIncludesTheAddressesWrittenAsIPv4() {
        XCTAssertEqual(NetworkScope.of("::1", family: .v6), .loopback)
        XCTAssertEqual(NetworkScope.of("::", family: .v6), .unspecified)
        XCTAssertEqual(NetworkScope.of("fe80::1c2b", family: .v6), .localNetwork)
        XCTAssertEqual(NetworkScope.of("fd00::1", family: .v6), .localNetwork)
        XCTAssertEqual(NetworkScope.of("ff02::fb", family: .v6), .localNetwork)
        XCTAssertEqual(NetworkScope.of("2606:2800:220:1:248:1893:25c8:1946", family: .v6), .internet)
        // An IPv4 address in IPv6 notation is scoped as the address it is.
        XCTAssertEqual(NetworkScope.of("::ffff:127.0.0.1", family: .v6), .loopback)
        XCTAssertEqual(NetworkScope.of("::ffff:93.184.216.34", family: .v6), .internet)
        XCTAssertEqual(NetworkScope.of("not an address", family: .v6), .unspecified)
    }

    func testEndpointWritesIPv6InBracketsSoThePortIsReadable() {
        XCTAssertEqual(endpoint("93.184.216.34", 443).description, "93.184.216.34:443")
        XCTAssertEqual(endpoint("2606:2800::1", 443, .v6).description, "[2606:2800::1]:443")
    }

    // MARK: Service

    func testAPortIsReportedAsALikelyServiceAndNeverAsTheProtocol() {
        XCTAssertEqual(NetworkService.likely(port: 443, transport: .tcp), "HTTPS")
        XCTAssertEqual(NetworkService.likely(port: 22, transport: .tcp), "SSH")
        XCTAssertEqual(NetworkService.likely(port: 5353, transport: .udp), "Multicast DNS")
        // UDP 443 is what HTTP/3 uses and also what anything else that chose the port uses.
        XCTAssertEqual(NetworkService.likely(port: 443, transport: .udp), "QUIC (possible)")
        XCTAssertNil(NetworkService.likely(port: 49_152, transport: .tcp))
    }

    // MARK: Identity

    func testAReusedProcessIdentifierOpensANewConnectionRatherThanContinuingTheOldOne() {
        let first = connection(pid: 501, started: Date(timeIntervalSince1970: 1000))
        let second = connection(pid: 501, started: Date(timeIntervalSince1970: 2000))
        XCTAssertNotEqual(first.id, second.id,
                          "A PID the kernel handed out twice must not inherit the earlier connection.")
    }

    func testTheSameSocketReadTwiceKeepsOneIdentity() {
        XCTAssertEqual(connection().id, connection().id)
        XCTAssertNotEqual(connection().id,
                          connection(local: endpoint("192.168.1.42", 52385)).id,
                          "Two sockets of one process on different local ports are two connections.")
    }

    // MARK: Session

    func testTheFirstSampleIsACensusAndTheSecondRecordsWhatHappened() {
        var recorder = NetworkSessionRecorder()
        let start = Date(timeIntervalSince1970: 10_000)
        recorder.ingest(snapshot([connection()], at: start))
        XCTAssertEqual(recorder.connections.count, 1)
        XCTAssertTrue(recorder.events.isEmpty,
                      "Sockets already open when watching started did not happen while watching.")

        let second = connection(local: endpoint("192.168.1.42", 52385),
                                remote: endpoint("17.57.144.10", 443))
        recorder.ingest(snapshot([connection(), second], at: start.addingTimeInterval(2)))
        XCTAssertEqual(recorder.connections.count, 2)
        XCTAssertEqual(recorder.events.count, 1)
        XCTAssertEqual(recorder.events.first?.kind, .connectionOpened)
    }

    func testAClosedConnectionStaysInTheSessionWithTheMomentItWasLastSeen() {
        var recorder = NetworkSessionRecorder()
        let start = Date(timeIntervalSince1970: 10_000)
        recorder.ingest(snapshot([connection()], at: start))
        recorder.ingest(snapshot([connection()], at: start.addingTimeInterval(2)))
        recorder.ingest(snapshot([], at: start.addingTimeInterval(4)))

        XCTAssertEqual(recorder.connections.count, 1, "A closed connection is not a deleted one.")
        let record = try? XCTUnwrap(recorder.connections.first)
        XCTAssertEqual(record?.isActive, false)
        XCTAssertEqual(record?.closedAt, start.addingTimeInterval(4))
        XCTAssertEqual(record?.lastSeen, start.addingTimeInterval(2),
                       "Last seen is the last sample that contained it, not the one that missed it.")
        XCTAssertEqual(recorder.active.count, 0)
        XCTAssertEqual(recorder.summary.sessionConnections, 1)
        XCTAssertEqual(recorder.summary.activeConnections, 0)
        XCTAssertEqual(recorder.events.last?.kind, .connectionClosed)
    }

    func testAConnectionSeenAgainAfterASampleMissedItIsActiveOnceMore() {
        var recorder = NetworkSessionRecorder()
        let start = Date(timeIntervalSince1970: 10_000)
        recorder.ingest(snapshot([connection()], at: start))
        recorder.ingest(snapshot([], at: start.addingTimeInterval(2)))
        recorder.ingest(snapshot([connection()], at: start.addingTimeInterval(4)))
        XCTAssertEqual(recorder.connections.count, 1)
        XCTAssertEqual(recorder.active.count, 1)
        XCTAssertNil(recorder.connections.first?.closedAt)
    }

    func testALongLivedConnectionReportsItsDurationFromWhenItWasFirstSeen() {
        var recorder = NetworkSessionRecorder()
        let start = Date(timeIntervalSince1970: 10_000)
        recorder.ingest(snapshot([connection()], at: start))
        recorder.ingest(snapshot([connection()], at: start.addingTimeInterval(1_920)))
        let record = recorder.connections.first
        XCTAssertEqual(record?.duration(at: start.addingTimeInterval(1_920)).seconds ?? 0, 1_920,
                       accuracy: 0.001)
    }

    func testPausingKeepsWhatWasGatheredAndStopsFoldingNewSamplesIn() {
        var recorder = NetworkSessionRecorder()
        let start = Date(timeIntervalSince1970: 10_000)
        recorder.ingest(snapshot([connection()], at: start))
        recorder.pause()
        recorder.ingest(snapshot([connection(), connection(local: endpoint("192.168.1.42", 52385))],
                                 at: start.addingTimeInterval(2)))
        XCTAssertEqual(recorder.connections.count, 1)
        recorder.resume()
        recorder.ingest(snapshot([connection(), connection(local: endpoint("192.168.1.42", 52385))],
                                 at: start.addingTimeInterval(4)))
        XCTAssertEqual(recorder.connections.count, 2)
    }

    func testClearingEmptiesTheSessionWithoutStoppingTheCapture() {
        var recorder = NetworkSessionRecorder()
        let start = Date(timeIntervalSince1970: 10_000)
        recorder.ingest(snapshot([connection()], at: start))
        recorder.clear()
        XCTAssertTrue(recorder.connections.isEmpty)
        XCTAssertFalse(recorder.isPaused)
        recorder.ingest(snapshot([connection()], at: start.addingTimeInterval(2)))
        XCTAssertEqual(recorder.connections.count, 1)
    }

    func testASessionWithThousandsOfConnectionsStaysBoundedAndKeepsTheActiveOnes() {
        var recorder = NetworkSessionRecorder()
        recorder.connectionLimit = 50
        let start = Date(timeIntervalSince1970: 10_000)
        // One connection that stays open for the whole session, and a thousand that do not.
        let persistent = connection(local: endpoint("192.168.1.42", 1))
        recorder.ingest(snapshot([persistent], at: start))
        for index in 1...1_000 {
            let moment = start.addingTimeInterval(Double(index))
            let short = connection(local: endpoint("192.168.1.42", UInt16(10_000 + index)))
            recorder.ingest(snapshot([persistent, short], at: moment))
        }
        recorder.ingest(snapshot([persistent], at: start.addingTimeInterval(2_000)))
        XCTAssertLessThanOrEqual(recorder.connections.count, 50)
        XCTAssertLessThanOrEqual(recorder.events.count, recorder.eventLimit)
        XCTAssertTrue(recorder.connections.contains { $0.isActive },
                      "An active connection is never dropped to make room for history.")
    }

    // MARK: Hosts

    func testConnectionsToOneHostAreGatheredAndCountedAsConnectionsNotRequests() {
        var recorder = NetworkSessionRecorder()
        let start = Date(timeIntervalSince1970: 10_000)
        let connections = (0..<4).map {
            connection(local: endpoint("192.168.1.42", UInt16(52_000 + $0)))
        }
        recorder.ingest(snapshot(connections, at: start))
        let host = try? XCTUnwrap(recorder.hosts.first)
        XCTAssertEqual(recorder.hosts.count, 1)
        XCTAssertEqual(host?.connectionCount, 4)
        XCTAssertEqual(host?.addresses, ["93.184.216.34"])
        XCTAssertEqual(host?.scope, .internet)
    }

    func testTheSameHostOnDifferentPortsIsOneHostWithTwoPorts() {
        var recorder = NetworkSessionRecorder()
        recorder.ingest(snapshot([
            connection(local: endpoint("192.168.1.42", 52_000), remote: endpoint("93.184.216.34", 443)),
            connection(local: endpoint("192.168.1.42", 52_001), remote: endpoint("93.184.216.34", 80)),
        ], at: Date(timeIntervalSince1970: 10_000)))
        XCTAssertEqual(recorder.hosts.count, 1)
        XCTAssertEqual(recorder.hosts.first?.ports, [80, 443])
    }

    func testSeveralAddressesBecomeOneHostOnlyOnceANameTiesThemTogether() {
        var recorder = NetworkSessionRecorder()
        let start = Date(timeIntervalSince1970: 10_000)
        recorder.ingest(snapshot([
            connection(local: endpoint("192.168.1.42", 52_000), remote: endpoint("34.120.1.10", 443)),
            connection(local: endpoint("192.168.1.42", 52_001), remote: endpoint("34.120.1.11", 443)),
        ], at: start))
        XCTAssertEqual(recorder.hosts.count, 2, "Without a name, two addresses are two hosts.")

        for address in ["34.120.1.10", "34.120.1.11"] {
            recorder.note(HostnameResolution(hostname: "api.example.com", confidence: .likely,
                                             source: .reverseDNS, observedAt: start), for: address)
        }
        XCTAssertEqual(recorder.hosts.count, 1)
        let host = try? XCTUnwrap(recorder.hosts.first)
        XCTAssertEqual(host?.displayName, "api.example.com")
        XCTAssertEqual(host?.addresses, ["34.120.1.10", "34.120.1.11"])
        XCTAssertEqual(host?.hostname?.confidence, .likely,
                       "A reverse lookup is what the address's owner publishes, never a certainty.")
    }

    func testAddressesWithoutANameAreTheOnesOfferedToAResolver() {
        var recorder = NetworkSessionRecorder()
        let start = Date(timeIntervalSince1970: 10_000)
        recorder.ingest(snapshot([
            connection(remote: endpoint("93.184.216.34", 443)),
            connection(local: endpoint("127.0.0.1", 52_002), remote: endpoint("127.0.0.1", 8_080)),
        ], at: start))
        XCTAssertEqual(recorder.unresolvedAddresses, ["93.184.216.34", "127.0.0.1"])
        recorder.note(HostnameResolution(hostname: "localhost", confidence: .confirmed,
                                         source: .systemResolution, observedAt: start),
                      for: "127.0.0.1")
        XCTAssertEqual(recorder.unresolvedAddresses, ["93.184.216.34"])
        XCTAssertEqual(recorder.events.last?.kind, .hostResolved)
    }

    // MARK: Processes

    func testOneHostReachedByTwoProcessesIsCountedUnderBoth() {
        var recorder = NetworkSessionRecorder()
        recorder.ingest(snapshot([
            connection(pid: 4_217, name: "Fixture", classification: .main),
            connection(pid: 4_221, name: "Fixture Helper", classification: .helper,
                       local: endpoint("192.168.1.42", 52_385)),
        ], at: Date(timeIntervalSince1970: 10_000)))
        let host = try? XCTUnwrap(recorder.hosts.first)
        XCTAssertEqual(host?.processes.count, 2)
        XCTAssertEqual(recorder.processGroups.count, 2)
        XCTAssertEqual(recorder.processGroups.first?.classification, .main,
                       "Components are ordered by what they are, the application first.")
        XCTAssertEqual(recorder.summary.processes, 2)
    }

    func testAListeningSocketIsCountedAsAListenerRatherThanAnActiveConnection() {
        var recorder = NetworkSessionRecorder()
        recorder.ingest(snapshot([listener(local: endpoint("127.0.0.1", 8_080))],
                                 at: Date(timeIntervalSince1970: 10_000)))
        XCTAssertEqual(recorder.summary.listeners, 1)
        XCTAssertEqual(recorder.summary.activeConnections, 0)
        XCTAssertEqual(recorder.summary.loopback, 1)
        XCTAssertTrue(recorder.hosts.isEmpty, "A listener has no remote host to attribute it to.")
    }

    // MARK: Observations

    func testABackgroundComponentHoldingAConnectionAfterTheMainProcessExitedIsReported() {
        var recorder = NetworkSessionRecorder()
        let start = Date(timeIntervalSince1970: 10_000)
        let updater = connection(pid: 6_121, name: "Fixture Updater", classification: .updater)
        recorder.ingest(snapshot([connection(), updater], at: start),
                        processes: ProcessSnapshot(processes: [process(4_217, classification: .main),
                                                               process(6_121, classification: .updater)],
                                                   capturedAt: start))
        recorder.ingest(snapshot([updater], at: start.addingTimeInterval(2)),
                        processes: ProcessSnapshot(processes: [process(6_121, classification: .updater)],
                                                   capturedAt: start.addingTimeInterval(2)))

        let observation = recorder.observations(at: start.addingTimeInterval(2))
            .first { $0.kind == .backgroundConnectionAfterMainExit }
        XCTAssertNotNil(observation, "The answer to “I closed the app — what is still talking?”")
        XCTAssertTrue(observation?.detail.contains("not a statement about why") == true,
                      "The observation states what was seen and stops there.")
    }

    func testARefusedSampleIsReportedAsRefusedRatherThanAsNoConnections() {
        var recorder = NetworkSessionRecorder()
        recorder.ingest(snapshot([], at: Date(timeIntervalSince1970: 10_000),
                                 restricted: ["Fixture Privileged Helper"]))
        let observations = recorder.observations()
        XCTAssertTrue(observations.contains { $0.kind == .restrictedAccess })
        XCTAssertEqual(recorder.restrictedProcesses, ["Fixture Privileged Helper"])
    }

    func testAnEmptySessionSaysNothingWasObservedRatherThanThatTheAppIsOffline() {
        var recorder = NetworkSessionRecorder()
        recorder.ingest(snapshot([], at: Date(timeIntervalSince1970: 10_000)))
        let observation = recorder.observations().first { $0.kind == .noActivityObserved }
        XCTAssertEqual(observation?.title,
                       "No network connections were observed during this session")
        XCTAssertTrue(observation?.detail.contains("not a statement that the application does not use the network") == true)
    }

    func testIPv6AndInternetHostsAreSummarisedAsCounts() {
        var recorder = NetworkSessionRecorder()
        recorder.ingest(snapshot([
            connection(family: .v6, local: endpoint("2606:2800::2", 52_000, .v6),
                       remote: endpoint("2606:2800::1", 443, .v6)),
        ], at: Date(timeIntervalSince1970: 10_000)))
        let kinds = recorder.observations().map(\.kind)
        XCTAssertTrue(kinds.contains(.ipv6Observed))
        XCTAssertTrue(kinds.contains(.internetHostsObserved))
    }

    // MARK: Filters and sorting

    func testFiltersSelectByActivityScopeProtocolAndText() {
        var recorder = NetworkSessionRecorder()
        let start = Date(timeIntervalSince1970: 10_000)
        let internetTCP = connection()
        let loopbackUDP = connection(transport: .udp, local: endpoint("127.0.0.1", 52_002),
                                     remote: endpoint("127.0.0.1", 8_080), state: nil)
        let listening = listener(local: endpoint("127.0.0.1", 9_000))
        recorder.ingest(snapshot([internetTCP, loopbackUDP, listening], at: start))
        recorder.ingest(snapshot([internetTCP, listening], at: start.addingTimeInterval(2)))
        let all = recorder.connections

        var filter = NetworkFilter()
        filter.activity = .active
        XCTAssertEqual(filter.apply(to: all).count, 1)
        filter.activity = .closed
        XCTAssertEqual(filter.apply(to: all).map(\.connection.transport), [.udp])
        filter.activity = .listening
        XCTAssertEqual(filter.apply(to: all).count, 1)

        filter = NetworkFilter()
        filter.scope = .loopback
        XCTAssertEqual(filter.apply(to: all).count, 2)
        filter.scope = .internet
        XCTAssertEqual(filter.apply(to: all).count, 1)

        filter = NetworkFilter()
        filter.transport = .udp
        XCTAssertEqual(filter.apply(to: all).count, 1)

        filter = NetworkFilter()
        filter.search = "443"
        XCTAssertEqual(filter.apply(to: all).count, 1)
        filter.search = "fixture"
        XCTAssertEqual(filter.apply(to: all).count, 3, "The process name matches every row.")
        filter.search = "nothing here"
        XCTAssertTrue(filter.apply(to: all).isEmpty)
    }

    func testFilteringAHostKeepsTheHostAndDropsTheConnectionsThatDoNotMatch() {
        var recorder = NetworkSessionRecorder()
        recorder.ingest(snapshot([
            connection(local: endpoint("192.168.1.42", 52_000)),
            connection(transport: .udp, local: endpoint("192.168.1.42", 52_001), state: nil),
        ], at: Date(timeIntervalSince1970: 10_000)))
        var filter = NetworkFilter()
        filter.transport = .tcp
        let hosts = filter.apply(to: recorder.hosts)
        XCTAssertEqual(hosts.count, 1)
        XCTAssertEqual(hosts.first?.connectionCount, 1)
    }

    func testSortingOrdersHostsByWhatTheColumnSays() {
        var recorder = NetworkSessionRecorder()
        let start = Date(timeIntervalSince1970: 10_000)
        recorder.ingest(snapshot([
            connection(local: endpoint("192.168.1.42", 52_000), remote: endpoint("93.184.216.34", 443)),
            connection(local: endpoint("192.168.1.42", 52_001), remote: endpoint("17.57.144.10", 443)),
            connection(local: endpoint("192.168.1.42", 52_002), remote: endpoint("17.57.144.10", 80)),
        ], at: start))
        XCTAssertEqual(NetworkSort.connectionCount.apply(to: recorder.hosts).first?.displayName,
                       "17.57.144.10")
        XCTAssertEqual(NetworkSort.host.apply(to: recorder.hosts).first?.displayName,
                       "17.57.144.10")
    }

    // MARK: Capability

    func testASandboxedApplicationsEntitlementIsReportedAsACapabilityAndNotAsActivity() {
        let signature = signature(sandboxed: true, client: true)
        let capability = NetworkCapability.read(signature)
        XCTAssertEqual(capability.clientSummary, "Declared")
        XCTAssertTrue(capability.isGovernedByEntitlements)
        XCTAssertTrue(capability.explanation.contains("Whether it opens any is a separate question"))
    }

    func testAnApplicationOutsideTheSandboxNeedsNoEntitlementAndTheAbsenceProvesNothing() {
        let capability = NetworkCapability.read(signature(sandboxed: false, client: false))
        XCTAssertEqual(capability.clientSummary, "Not required")
        XCTAssertFalse(capability.isGovernedByEntitlements)
        XCTAssertTrue(capability.explanation.contains("says nothing about whether it does"))
    }

    func testAnUnreadableSignatureClaimsNothing() {
        let capability = NetworkCapability.read(nil)
        XCTAssertEqual(capability.client, .unknown)
        XCTAssertTrue(capability.explanation.contains("nothing is claimed"))
    }

    private func signature(sandboxed: Bool, client: Bool) -> CodeSignature {
        CodeSignature(
            presence: .signed, validation: .passed, identifier: "dev.example.Fixture",
            teamID: "ABCDE12345", certificates: [], hardenedRuntime: .yes,
            sandbox: sandboxed ? .yes : .no,
            entitlements: client
                ? [Entitlement(key: EntitlementCatalog.networkClientKey, value: .boolean(true))]
                : [],
            rawEntitlements: nil, distribution: .notarized, issue: nil, inspectedAt: Date())
    }

    // MARK: Feature availability

    func testWhatCannotBeMeasuredIsReportedAsUnavailableRatherThanAsZero() {
        let report = NetworkFeatureReport.detect(snapshot: .empty, resolvesHostnames: false)
        let traffic = report.features.first { $0.name == "Traffic Volume" }
        XCTAssertEqual(traffic?.availability, .unavailable)
        XCTAssertEqual(report.features.first { $0.name == "Hostname Resolution" }?.availability,
                       .unavailable)
        XCTAssertEqual(report.features.first { $0.name == "Payload" }?.availability, .unavailable)
    }

    func testARefusedSampleDowngradesProcessAttributionToPartial() {
        let restricted = snapshot([], at: Date(), restricted: ["Fixture Helper"])
        let report = NetworkFeatureReport.detect(snapshot: restricted, resolvesHostnames: true)
        XCTAssertEqual(report.features.first { $0.name == "Process Attribution" }?.availability,
                       .partial)
        XCTAssertEqual(report.features.first { $0.name == "Hostname Resolution" }?.availability,
                       .partial)
    }

    // MARK: Export

    func testExportCarriesTheSessionAndItsLimits() throws {
        var recorder = NetworkSessionRecorder()
        recorder.ingest(snapshot([connection()], at: Date(timeIntervalSince1970: 10_000)))
        let json = NetworkExport.json(
            recorder, application: URL(fileURLWithPath: "/Applications/Fixture.app"),
            bundleIdentifier: "dev.example.Fixture", capability: .unknown,
            features: .detect(snapshot: .empty, resolvesHostnames: false), state: .monitoring)
        XCTAssertTrue(json.contains("93.184.216.34"))
        XCTAssertTrue(json.contains("appanatomy.network/1"), "The schema is written down in the document.")
        XCTAssertTrue(json.contains("Sampled, not captured"))

        let markdown = NetworkExport.markdown(
            recorder, application: URL(fileURLWithPath: "/Applications/Fixture.app"),
            bundleIdentifier: "dev.example.Fixture", capability: .unknown,
            features: .detect(snapshot: .empty, resolvesHostnames: false), state: .monitoring)
        XCTAssertTrue(markdown.contains("# Network Session — Fixture.app"))
        XCTAssertTrue(markdown.contains("## What this is not"))
    }

    func testRedactionRemovesTheAddressesWithoutRemovingTheShapeOfTheSession() {
        var recorder = NetworkSessionRecorder()
        recorder.ingest(snapshot([connection()], at: Date(timeIntervalSince1970: 10_000)))
        let json = NetworkExport.json(
            recorder, application: URL(fileURLWithPath: "/Applications/Fixture.app"),
            bundleIdentifier: nil, capability: .unknown,
            features: .detect(snapshot: .empty, resolvesHostnames: false), state: .monitoring,
            redaction: NetworkExport.Redaction(localAddresses: true, remoteAddresses: true))
        XCTAssertFalse(json.contains("93.184.216.34"))
        XCTAssertFalse(json.contains("192.168.1.42"))
        XCTAssertTrue(json.contains("[redacted]:443"), "The port survives redaction; the address does not.")
    }

    // MARK: Anatomy

    func testTheChainReachesFromTheExecutableThroughTheProcessToTheHost() throws {
        let helper = process(4_221, classification: .helper)
        let moment = Date(timeIntervalSince1970: 10_000)
        var inputs = ApplicationAnatomyEngine.Inputs()
        inputs.processes = ProcessSnapshot(processes: [helper], capturedAt: moment)
        inputs.network = snapshot([
            connection(pid: 4_221, name: "Fixture", remote: endpoint("34.120.1.10", 443)),
        ], at: moment)
        inputs.hostnames = ["34.120.1.10": HostnameResolution(
            hostname: "api.example.com", confidence: .likely, source: .reverseDNS,
            observedAt: moment)]
        let anatomy = ApplicationAnatomyEngine(url: URL(fileURLWithPath: "/Applications/Fixture.app"))
            .assemble(inputs)

        let endpoint = try XCTUnwrap(anatomy.entities(ofType: .networkEndpoint).first)
        XCTAssertEqual(endpoint.title, "34.120.1.10:443")
        let host = try XCTUnwrap(anatomy.entities(ofType: .networkHost).first)
        XCTAssertEqual(host.title, "api.example.com")

        // `addressOf` rather than `memberOf`: an address resolving to a name during a reading
        // is not the same relationship as a component naming a group in its signed entitlements,
        // and sharing a case made this one present as a timeless property of the bundle.
        let naming = try XCTUnwrap(anatomy.outgoing(from: endpoint.id).first { $0.type == .addressOf })
        XCTAssertEqual(naming.target, host.id)
        XCTAssertEqual(naming.confidence, .likely,
                       "A reverse-resolved name is strong evidence, never decisive.")
        XCTAssertNotNil(naming.observation,
                        "The resolution happened during the reading, so the edge says when.")
        XCTAssertNil(naming.observation?.heldSince,
                     "Nothing reports when the address started answering to that name.")
        XCTAssertTrue(naming.type.isRuntime)
        let executable = try XCTUnwrap(anatomy.entities(ofType: .executable).first)
        let chain = try XCTUnwrap(anatomy.path(from: executable.id, to: host.id))
        XCTAssertEqual(chain.count, 3, "Executable → process → endpoint → host.")
    }

    func testAListeningSocketBecomesAnEndpointTheProcessListensOn() throws {
        let helper = process(4_221, classification: .helper)
        let moment = Date(timeIntervalSince1970: 10_000)
        var inputs = ApplicationAnatomyEngine.Inputs()
        inputs.processes = ProcessSnapshot(processes: [helper], capturedAt: moment)
        inputs.network = snapshot([listener(pid: 4_221, local: endpoint("0.0.0.0", 8_080))],
                                  at: moment)
        let anatomy = ApplicationAnatomyEngine(url: URL(fileURLWithPath: "/Applications/Fixture.app"))
            .assemble(inputs)

        let endpoint = try XCTUnwrap(anatomy.entities(ofType: .networkEndpoint).first)
        XCTAssertEqual(endpoint.title, "*:8080",
                       "The wildcard address is written as what it means, not as a place.")
        let listens = try XCTUnwrap(anatomy.incoming(to: endpoint.id).first { $0.type == .listensOn })
        XCTAssertEqual(listens.confidence, .confirmed)
        XCTAssertTrue(anatomy.entities(ofType: .networkHost).isEmpty,
                      "A listener has no remote host.")
    }

    // MARK: Against this process

    func testAListeningSocketOfThisProcessIsFoundWithItsScopeAndDirection() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        try XCTSkipIf(descriptor < 0, "A socket could not be created in this environment.")
        defer { close(descriptor) }
        let port = try bindLoopback(descriptor)

        let snapshot = try NetworkInspector().snapshot(for: [current()])
        let listening = try XCTUnwrap(snapshot.connections.first { $0.localPort == port })
        XCTAssertEqual(listening.role, .listening)
        XCTAssertEqual(listening.local.scope, .loopback)
        XCTAssertEqual(listening.direction.value, .listening)
        XCTAssertEqual(listening.direction.confidence, .confirmed)
        XCTAssertNil(listening.remote)
        XCTAssertEqual(listening.state, "Listen")
        XCTAssertFalse(snapshot.isRestricted)
    }

    func testAnAcceptedConnectionReadsAsInboundAndTheOneThatOpenedItAsOutbound() throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        try XCTSkipIf(listener < 0, "A socket could not be created in this environment.")
        defer { close(listener) }
        let port = try bindLoopback(listener)

        let client = socket(AF_INET, SOCK_STREAM, 0)
        try XCTSkipIf(client < 0, "A socket could not be created in this environment.")
        defer { close(client) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        address.sin_port = port.bigEndian
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try XCTSkipIf(connected != 0, "A loopback connection could not be opened in this environment.")
        let accepted = Darwin.accept(listener, nil, nil)
        try XCTSkipIf(accepted < 0, "The loopback connection could not be accepted.")
        defer { close(accepted) }

        let snapshot = try NetworkInspector().snapshot(for: [current()])
        let outbound = try XCTUnwrap(snapshot.connections.first {
            $0.remotePort == port && $0.role == .connected
        })
        XCTAssertEqual(outbound.direction.value, .outbound)
        XCTAssertEqual(outbound.direction.confidence, .likely,
                       "A socket table does not record the handshake, so direction is a reading.")
        XCTAssertEqual(outbound.scope, .loopback)

        let inbound = try XCTUnwrap(snapshot.connections.first {
            $0.localPort == port && $0.role == .connected
        })
        XCTAssertEqual(inbound.direction.value, .inbound)
        XCTAssertTrue(inbound.direction.reason.contains("accepted connection inherits"))
    }

    func testAUDPSocketIsReportedWithoutATransportState() throws {
        let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        try XCTSkipIf(descriptor < 0, "A socket could not be created in this environment.")
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try XCTSkipIf(bound != 0, "The loopback address could not be bound in this environment.")
        var read = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &read) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        let port = UInt16(bigEndian: read.sin_port)

        let snapshot = try NetworkInspector().snapshot(for: [current()])
        let udp = try XCTUnwrap(snapshot.connections.first {
            $0.localPort == port && $0.transport == .udp
        })
        XCTAssertNil(udp.state, "UDP is stateless, and a state invented for it would be a fiction.")
        XCTAssertEqual(udp.family, .v4)
    }

    func testAnIPv6LoopbackSocketIsReadThroughItsOwnAddressFields() throws {
        let descriptor = socket(AF_INET6, SOCK_STREAM, 0)
        try XCTSkipIf(descriptor < 0, "IPv6 is unavailable in this environment.")
        defer { close(descriptor) }
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_addr = in6addr_loopback
        address.sin6_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        try XCTSkipIf(bound != 0, "The IPv6 loopback address could not be bound.")
        try XCTSkipIf(listen(descriptor, 1) != 0, "The socket could not be set to listen.")
        var read = sockaddr_in6()
        var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        _ = withUnsafeMutablePointer(to: &read) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        let port = UInt16(bigEndian: read.sin6_port)

        let snapshot = try NetworkInspector().snapshot(for: [current()])
        let listening = try XCTUnwrap(snapshot.connections.first {
            $0.localPort == port && $0.family == .v6
        })
        XCTAssertEqual(listening.local.address, "::1")
        XCTAssertEqual(listening.local.scope, .loopback)
        XCTAssertEqual(listening.localEndpoint, "[::1]:\(port)")
    }

    func testAProcessThatIsNoLongerThereYieldsNothingRatherThanAnError() throws {
        let departed = RunningProcess(
            identity: ProcessIdentity(pid: 999_999, startedAt: Date()), parentID: 1,
            name: "Departed", executableURL: URL(fileURLWithPath: "/nonexistent"),
            classification: .helper)
        let snapshot = try NetworkInspector().snapshot(for: [departed])
        XCTAssertTrue(snapshot.connections.isEmpty)
        XCTAssertTrue(snapshot.issues.isEmpty,
                      "A process that exited between listing and reading is not a failure.")
    }

    // MARK: Helpers

    private func current() -> RunningProcess {
        RunningProcess(identity: ProcessIdentity(pid: getpid(), startedAt: Date()),
                       parentID: getppid(), name: "tests",
                       executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0]),
                       component: "tests", classification: .main)
    }

    private func bindLoopback(_ descriptor: Int32) throws -> UInt16 {
        var reuse: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        address.sin_port = 0  // The kernel chooses a free port.
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try XCTSkipIf(bound != 0, "The loopback address could not be bound in this environment.")
        try XCTSkipIf(listen(descriptor, 4) != 0, "The socket could not be set to listen.")
        var read = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &read) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        try XCTSkipIf(named != 0, "The bound port could not be read.")
        return UInt16(bigEndian: read.sin_port)
    }

    // MARK: Listing failures
    //
    // A refused descriptor list used to arrive here as an empty one, so a process whose sockets
    // this user may not read was reported as a process with no sockets. These hold that fixed.

    func testARefusedDescriptorListIsNotAnEmptySocketTable() {
        XCTAssertEqual(NetworkInspector.listingOutcome(code: EPERM), .refused)
        XCTAssertNotEqual(NetworkInspector.listingOutcome(code: EPERM), .empty,
                          "Being refused is not the same answer as having nothing open.")
        XCTAssertEqual(NetworkInspector.listingOutcome(code: EACCES), .refused)
    }

    func testAProcessThatExitedIsNotReportedAsRefused() {
        XCTAssertEqual(NetworkInspector.listingOutcome(code: ESRCH), .gone,
                       "A process that has gone is not a permission problem.")
    }

    func testASuccessfulCallThatListedNothingStaysEmpty() {
        XCTAssertEqual(NetworkInspector.listingOutcome(code: 0), .empty)
    }

    /// Against the real kernel: `launchd` runs as root, holds sockets, and is not ours to read.
    func testARealRestrictedProcessIsNamedRatherThanCountedAsZeroConnections() throws {
        let launchd = RunningProcess(
            identity: ProcessIdentity(pid: 1, startedAt: Date(timeIntervalSince1970: 1)),
            parentID: 0, name: "launchd",
            executableURL: URL(fileURLWithPath: "/sbin/launchd"), classification: .unknown)
        let snapshot = try NetworkInspector().snapshot(for: [launchd])
        XCTAssertTrue(snapshot.connections.isEmpty)
        XCTAssertTrue(snapshot.isRestricted,
                      "The snapshot has to say it was refused, not imply launchd uses no network.")
        XCTAssertEqual(snapshot.restrictedProcesses, ["launchd"])
    }
}
