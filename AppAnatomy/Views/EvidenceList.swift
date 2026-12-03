import SwiftUI

/// The reasoning behind one finding, shown wherever that finding is acted on.
///
/// Deliberately the same view in the analysis and in the removal preview. A person deciding
/// whether to move something to the Trash should see exactly what a person merely reading
/// about it sees — including the observations that argue against the conclusion.
struct EvidenceList: View {
    let file: RelatedFile

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(file.orderedEvidence) { piece in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: piece.polarity.symbol)
                        .foregroundStyle(piece.isAffirmative ? Color.secondary : Color.orange)
                        .frame(width: 14)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(piece.description).fixedSize(horizontal: false, vertical: true)
                        // How the observation was made, not who made it. The analyzer is the
                        // uninstall scan for every row here, which says nothing a reader needs.
                        Text(piece.origin.map { "\(piece.kind.rawValue) · \(piece.strength.rawValue) · from \($0.rawValue.lowercased())" }
                             ?? "\(piece.kind.rawValue) · \(piece.strength.rawValue)")
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                }
                // The same reason spoken the same way as everywhere else it is shown.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(piece.spokenDescription)
                // Ignoring the children leaves an element with no role at all. A reason is a
                // piece of text and should arrive announced as one.
                .accessibilityAddTraits(.isStaticText)
            }
            Divider()
            LabeledContent("Confidence") {
                Label(file.confidence.rawValue, systemImage: file.confidence.symbol)
                    .labelStyle(.titleAndIcon)
            }
            if let component = file.componentIdentifier {
                LabeledContent("Component", value: component)
            }
            LabeledContent("If you removed it") {
                VStack(alignment: .leading, spacing: 2) {
                    Label(file.deletionSafety.rawValue, systemImage: file.deletionSafety.symbol)
                        .labelStyle(.titleAndIcon)
                    Text(file.deletionSafety.explanation)
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.caption)
        .padding(.top, 8)
        .padding(.leading, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
