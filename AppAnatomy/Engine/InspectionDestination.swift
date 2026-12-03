import Foundation

/// A place in App Anatomy that owns an answer.
///
/// This exists so one inspector can point at another without copying it. The Privacy pane has no
/// business growing half a network monitor to say what an application connected to; it says that
/// the Network Inspector answers that, names it as a value rather than as a sentence, and the
/// interface turns the value into a button. A string would have to be parsed to navigate, which
/// is how a pointer quietly becomes prose that nobody can follow.
///
/// Declared in the engine rather than in the interface on purpose: the *domain* knows which
/// inspector owns a question, and the view layer decides what a button looks like.
enum InspectionDestination: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case bundle, contents, components, anatomy
    case security, privacy, entitlements
    case network, live, files, uninstall

    /// What the destination is called where a reader is sent to it.
    var title: String {
        switch self {
        case .bundle: "Bundle Inspector"
        case .contents: "Bundle Contents"
        case .components: "Component Explorer"
        case .anatomy: "Application Anatomy"
        case .security: "Code Signature Inspector"
        case .privacy: "Privacy Inspector"
        case .entitlements: "Entitlements Inspector"
        case .network: "Network Inspector"
        case .live: "Live Anatomy"
        case .files: "Open Files"
        case .uninstall: "Uninstall Anatomy"
        }
    }

    var actionTitle: String { "Open \(title)" }

    var symbol: String {
        switch self {
        case .bundle, .contents, .components: "shippingbox"
        case .anatomy: "point.3.filled.connected.trianglepath.dotted"
        case .security: "signature"
        case .privacy: "hand.raised"
        case .entitlements: "key"
        case .network: "network"
        case .live: "bolt"
        case .files: "doc"
        case .uninstall: "trash.slash"
        }
    }
}

/// Which application-level comparison a reader asked for.
///
/// Two, because there are two: the bundle's contents and the signature's identity. Comparing one
/// binary with another belongs to the binary, and comparing bytes belongs to the file — neither
/// is an application-level question, and this does not pretend otherwise.
enum ComparisonRequest: String, Sendable, Equatable, Hashable, CaseIterable {
    case bundles, signatures

    /// The pane that runs it. The request is routed rather than performed: the comparison lives
    /// where its subject lives, and this only says which subject was asked about.
    var section: InspectionSection {
        switch self {
        case .bundles: .overview
        case .signatures: .security
        }
    }
}
