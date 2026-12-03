import SwiftUI

/// Two builds' signatures, side by side.
///
/// The entitlements are given their own list because that is where the interesting differences
/// usually are: an application that quietly gained network-server access between two releases
/// looks identical in every other field. Nothing here is graded — a change is shown as a change,
/// and what it means is the reader's to decide.
struct SignatureComparisonView: View {
    let comparison: SignatureComparison
    let dismiss: () -> Void

    @State private var showsUnchanged = false

    private var rows: [SignatureComparison.Change] {
        showsUnchanged ? comparison.changes : comparison.differences
    }

    private var entitlementRows: [SignatureComparison.Change] {
        showsUnchanged ? comparison.entitlementChanges : comparison.entitlementDifferences
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Signature Comparison").font(.headline)
                Text("\(comparison.leftName) → \(comparison.rightName)")
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Toggle("Show unchanged", isOn: $showsUnchanged).toggleStyle(.switch).font(.caption)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !comparison.observations.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(comparison.observations) { observation in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Image(systemName: observation.symbol).frame(width: 14)
                                        .foregroundStyle(.secondary).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(observation.title)
                                        Text(observation.evidence).font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                        .font(.callout)
                        .padding(.horizontal, 20).padding(.vertical, 12)
                        Divider()
                    }
                    section("Signature", rows: rows, empty: "Nothing compared here differs between the two.")
                    section("Entitlements", rows: entitlementRows,
                            empty: "The same entitlements, with the same values, in both.")
                }
                .textSelection(.enabled)
                .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Text("\(comparison.differences.count + comparison.entitlementDifferences.count) difference\(comparison.differences.count + comparison.entitlementDifferences.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 760, height: 600)
    }

    @ViewBuilder
    private func section(_ title: String, rows: [SignatureComparison.Change], empty: String) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 4)
        if rows.isEmpty {
            Text(empty).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.bottom, 8)
        }
        ForEach(rows) { change in
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(change.field).frame(width: 210, alignment: .leading)
                    .font(title == "Entitlements" ? .callout.monospaced() : .callout)
                Text(change.before ?? "—").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: symbol(change.kind)).foregroundStyle(.secondary).font(.caption)
                    .accessibilityHidden(true)
                Text(change.after ?? "—")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.callout)
            .padding(.horizontal, 20).padding(.vertical, 6)
            .background(change.kind == .unchanged ? Color.clear : Color.primary.opacity(0.03))
            .accessibilityElement(children: .combine)
        }
    }

    private func symbol(_ kind: SignatureComparison.Change.Kind) -> String {
        switch kind {
        case .added: "plus.circle"
        case .removed: "minus.circle"
        case .changed: "arrow.right"
        case .unchanged: "equal.circle"
        }
    }
}
