import SwiftUI

/// A single established fact about the selected application.
///
/// A badge carries a tri-state result rather than a colour alone, so "unknown" reads as
/// unknown instead of as a quiet failure. Colour is never the only carrier of meaning:
/// the title and the symbol say the same thing for anyone who cannot distinguish them.
struct HeroBadge: View {
    let title: String
    let symbol: String
    /// `nil` for a plain factual badge such as an architecture, which has no yes/no sense.
    let state: EvidenceState?
    var help: String?

    private var tint: Color {
        switch state {
        case .yes: .green
        case .no: .secondary
        case .unknown, .none: .secondary
        }
    }

    private var stateSymbol: String? {
        switch state {
        case .yes: "checkmark.circle.fill"
        case .no: "xmark.circle"
        case .unknown: "questionmark.circle"
        case .none: nil
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(title).lineLimit(1)
            if let stateSymbol {
                Image(systemName: stateSymbol).foregroundStyle(tint)
            }
        }
        .font(.caption)
        // The chip keeps its natural width; the enclosing flow moves it to the next line
        // rather than squeezing it until the label breaks across two.
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .glassEffect(.regular, in: .capsule)
        .help(help ?? accessibleDescription)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibleDescription)
    }

    private var accessibleDescription: String {
        guard let state else { return title }
        return "\(title): \(state.rawValue)"
    }
}
