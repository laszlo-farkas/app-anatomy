import AppKit
import SwiftUI

/// Why App Anatomy believes two things are related.
///
/// This pane is the point of the whole feature. Anything can draw a line between two boxes; what
/// makes the line worth looking at is that selecting it produces the reasons, the analyzer that
/// found each of them, and how much each one can carry on its own. A reader who disagrees with
/// the conclusion can see precisely which observation to go and check.
///
/// The confidence word is never shown without them. It is derived from the reasons below it, so
/// showing one without the other would be showing a claim with its justification removed.
struct AnatomyRelationshipInspector: View {
    let anatomy: ApplicationAnatomy
    let relationship: AnatomyRelationship
    /// Follows either end of the edge, which is how a reader walks a chain.
    let select: (AnatomyEntity.ID) -> Void

    private var source: AnatomyEntity? { anatomy.entity(relationship.source) }
    private var target: AnatomyEntity? { anatomy.entity(relationship.target) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                heading
                Divider()
                verdict
                Divider()
                evidence
                if let observation = relationship.observation {
                    Divider()
                    self.observation(observation)
                }
            }
            .font(.callout)
            .labeledContentStyle(InspectionFieldStyle(labelWidth: 96))
            .textSelection(.enabled)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Heading

    private var heading: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Relationship").font(.headline)
            endpoint(source, label: "From")
            HStack(spacing: 8) {
                Image(systemName: "arrow.down").foregroundStyle(.tertiary)
                    .frame(width: 22).accessibilityHidden(true)
                Text(relationship.type.rawValue).font(.callout.weight(.medium))
                Text("· read the other way: \(relationship.type.inverseLabel.lowercased())")
                    .font(.caption).foregroundStyle(.secondary)
            }
            endpoint(target, label: "To")
        }
    }

    @ViewBuilder
    private func endpoint(_ entity: AnatomyEntity?, label: String) -> some View {
        if let entity {
            Button {
                select(entity.id)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: entity.type.symbol).foregroundStyle(.secondary)
                        .frame(width: 22).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entity.title).lineLimit(1)
                        Text(entity.type.rawValue).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label): \(entity.title), \(entity.type.rawValue)")
        }
    }

    // MARK: Verdict

    private var verdict: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Confidence") {
                VStack(alignment: .leading, spacing: 2) {
                    Label(relationship.confidence.rawValue, systemImage: relationship.confidence.symbol)
                        .labelStyle(.titleAndIcon)
                    Text(relationship.confidence.explanation)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            LabeledContent("Reasons") {
                Text("\(relationship.evidenceCount) \(relationship.evidenceCount == 1 ? "reason" : "reasons"), from \(relationship.provenance.count) \(relationship.provenance.count == 1 ? "analyzer" : "analyzers")")
            }
            LabeledContent("Established by") {
                Text(relationship.provenance.map(\.rawValue).joined(separator: ", "))
                    .fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent("Kind") {
                Text(relationship.isDirect
                     ? "Direct — the relationship itself was observed."
                     : "Inferred — something consistent with it was observed.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Evidence

    private var evidence: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Why these are related").font(.headline)
            ForEach(relationship.orderedEvidence) { piece in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: piece.polarity.symbol)
                        .foregroundStyle(piece.isAffirmative ? Color.secondary : Color.orange)
                        .frame(width: 14).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(piece.detail).fixedSize(horizontal: false, vertical: true)
                        if let value = piece.value, value != piece.detail {
                            Text(value).font(.caption.monospaced()).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text("\(piece.kind.rawValue) · \(piece.strength.rawValue) · \(piece.source.rawValue)")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                }
                // Combining alone leaves this row with no name at all, and the symbol that
                // carries polarity is decorative. The record speaks itself instead.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(piece.spokenDescription)
                // Ignoring the children leaves an element with no role at all. A reason is a
                // piece of text and should arrive announced as one.
                .accessibilityAddTraits(.isStaticText)
            }
        }
    }

    // MARK: Observation

    /// When the reading was taken, and separately what the system says it has held since.
    ///
    /// Two rows rather than the "first seen"/"last seen" pair this used to show. That pair was
    /// one timestamp with two meanings — the moment of the reading on some edges, the process's
    /// start time on others — and side by side they read as a watch that had been running, when
    /// what happened was a single sample.
    private func observation(_ observation: RelationshipObservation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Observed").font(.headline)
            LabeledContent("Read at") {
                Text(observation.observedAt.formatted(date: .omitted, time: .standard))
            }
            if let heldSince = observation.heldSince {
                LabeledContent("Held since") {
                    Text(heldSince.formatted(date: .omitted, time: .standard))
                }
            }
            Text("This is a live observation, not a property of the bundle. It was true when the sample was taken and may not be true now.\(observation.heldSince == nil ? "" : " \"Held since\" is what the system reports, not a second reading.")")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
