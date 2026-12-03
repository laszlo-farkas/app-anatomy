import Foundation

// MARK: - Declared capability

/// What the application's signature says it may do on the network.
///
/// This is a capability, never an activity. A sandboxed application carrying
/// `com.apple.security.network.client` *may* open outgoing connections; it says nothing about
/// whether it has. The reverse matters just as much and is the part most tools get wrong: an
/// application that is not sandboxed needs no entitlement at all, so the absence of one is not
/// evidence that it stays off the network. Both readings are stated here in full rather than
/// collapsed into a yes or a no.
struct NetworkCapability: Sendable, Equatable {
    let sandbox: EvidenceState
    let client: EvidenceState
    let server: EvidenceState

    static let unknown = NetworkCapability(sandbox: .unknown, client: .unknown, server: .unknown)

    static func read(_ signature: CodeSignature?) -> NetworkCapability {
        guard let signature else { return .unknown }
        func declared(_ key: String) -> EvidenceState {
            guard let entitlement = signature.entitlements.first(where: { $0.key == key }) else {
                // Read from a signature that was parsed: the key is absent, which is a fact.
                return .no
            }
            return CodeSignature.booleanEvidence(entitlement.value)
        }
        return NetworkCapability(
            sandbox: signature.sandbox,
            client: declared(EntitlementCatalog.networkClientKey),
            server: declared(EntitlementCatalog.networkServerKey))
    }

    /// Whether the entitlement is the thing that governs network access here at all.
    var isGovernedByEntitlements: Bool { sandbox == .yes }

    var clientSummary: String {
        switch (sandbox, client) {
        case (.yes, .yes): "Declared"
        case (.yes, _): "Not declared"
        case (_, .yes): "Declared"
        default: "Not required"
        }
    }

    var serverSummary: String {
        switch (sandbox, server) {
        case (.yes, .yes): "Declared"
        case (.yes, _): "Not declared"
        case (_, .yes): "Declared"
        default: "Not required"
        }
    }

    /// The sentence that keeps a capability from being read as an activity.
    var explanation: String {
        switch (sandbox, client) {
        case (.yes, .yes):
            "The application is sandboxed and carries com.apple.security.network.client, so it is permitted to open outgoing connections. Whether it opens any is a separate question, answered below by what was observed."
        case (.yes, _):
            "The application is sandboxed and does not carry com.apple.security.network.client, so the sandbox denies it outgoing connections of its own. Components with their own signatures may differ, and system services acting on its behalf are not covered by this entitlement."
        case (_, .yes):
            "The application is not sandboxed, so no entitlement governs its network access. It also declares com.apple.security.network.client."
        case (_, .unknown):
            "The signature could not be read, so nothing is claimed about what this application is permitted to do."
        default:
            "The application is not sandboxed, so no entitlement is required to open a network connection and the absence of one says nothing about whether it does."
        }
    }
}

// MARK: - Feature availability

/// What the network inspector can and cannot find out on this machine.
///
/// Published rather than kept to itself, because a reader deserves to know which blanks are
/// "nothing was there" and which are "this cannot be measured". Traffic volume is the standing
/// example: macOS reports no per-connection byte counts through any interface App Anatomy is
/// willing to use, so the figure is absent and labelled unavailable instead of shown as zero.
struct NetworkFeatureReport: Sendable, Equatable {
    enum Availability: String, Sendable, CaseIterable {
        case available = "Available"
        case partial = "Partial"
        case unavailable = "Unavailable"
        case restricted = "Access Restricted"

        var symbol: String {
            switch self {
            case .available: "checkmark.circle"
            case .partial: "circle.lefthalf.filled"
            case .unavailable: "minus.circle"
            case .restricted: "lock.circle"
            }
        }
    }

    struct Feature: Identifiable, Sendable, Equatable {
        let name: String
        let availability: Availability
        let detail: String

        var id: String { name }
    }

    let features: [Feature]

    var isFullyAvailable: Bool { features.allSatisfy { $0.availability == .available } }

    /// Read from what the last sample actually managed, rather than declared up front.
    static func detect(snapshot: NetworkSnapshot, resolvesHostnames: Bool) -> NetworkFeatureReport {
        NetworkFeatureReport(features: [
            Feature(name: "Process Attribution",
                    availability: snapshot.isRestricted ? .partial : .available,
                    detail: snapshot.isRestricted
                        ? "Sockets are listed per process, but the descriptor lists of \(snapshot.restrictedProcesses.count) process(es) were refused."
                        : "Sockets are read per process, so every connection listed belongs to a named process of this application."),
            Feature(name: "TCP Connections", availability: .available,
                    detail: "Including the kernel's own TCP state for each socket."),
            Feature(name: "UDP Connections", availability: .available,
                    detail: "UDP is stateless, so a UDP socket is reported as bound or connected rather than with a state."),
            Feature(name: "IPv4 and IPv6", availability: .available,
                    detail: "Both address families are read, including IPv4-mapped IPv6 addresses."),
            Feature(name: "Listening Sockets", availability: .available,
                    detail: "Sockets in the kernel's listen state are reported with the address they accept on."),
            Feature(name: "Connection Direction", availability: .partial,
                    detail: "A socket table does not record which side opened a connection. Direction is read from the listening sockets of the same process and is marked as the inference it is."),
            Feature(name: "Hostname Resolution",
                    availability: resolvesHostnames ? .partial : .unavailable,
                    detail: resolvesHostnames
                        ? "Addresses are resolved through the system resolver. A reverse lookup returns what the address's owner publishes, which is a likely name rather than a confirmed one."
                        : "Off. Addresses are shown as addresses. Resolution is an explicit action because it sends the observed addresses to a name server."),
            Feature(name: "Short-lived Connections", availability: .partial,
                    detail: "Connections are read by sampling, so one that opens and closes between two samples is never seen. What is listed was open at a moment that was looked at."),
            Feature(name: "Traffic Volume", availability: .unavailable,
                    detail: "macOS publishes no per-connection byte counts through a supported interface, so no sent or received figure is shown rather than a figure that would be made up."),
            Feature(name: "Payload", availability: .unavailable,
                    detail: "By design. App Anatomy reads no packet contents, installs no certificate and decrypts nothing."),
        ])
    }
}
