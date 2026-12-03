import SwiftUI

/// Two builds of the same binary, side by side.
///
/// The question is never "do these differ" — a rebuild changes every byte. It is which of the
/// things a developer cares about moved: the architectures shipped, the minimum system, the
/// frameworks added or dropped, and where the size went.
struct BinaryComparisonView: View {
    let comparison: MachOComparison
    let dismiss: () -> Void

    @State private var showsUnchanged = false

    private var rows: [MachOComparison.Change] {
        showsUnchanged ? comparison.changes : comparison.differences
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Comparison").font(.headline)
                Text("\(comparison.leftName) → \(comparison.rightName)")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Toggle("Show unchanged", isOn: $showsUnchanged).toggleStyle(.switch).font(.caption)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if rows.isEmpty {
                        Text("Nothing compared here differs between the two files.")
                            .foregroundStyle(.secondary).padding(20)
                    }
                    ForEach(rows) { change in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(change.field).frame(width: 190, alignment: .leading)
                            Text(change.before ?? "—").foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: symbol(change.kind)).foregroundStyle(.secondary).font(.caption)
                            Text(change.after ?? "—")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.callout)
                        .padding(.horizontal, 20).padding(.vertical, 6)
                        .background(change.kind == .unchanged ? Color.clear : Color.primary.opacity(0.03))
                    }
                }
                .textSelection(.enabled)
                .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Text("\(comparison.differences.count) difference\(comparison.differences.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 720, height: 560)
    }

    private func symbol(_ kind: MachOComparison.Change.Kind) -> String {
        switch kind {
        case .added: "plus.circle"
        case .removed: "minus.circle"
        case .changed: "arrow.right"
        case .unchanged: "equal.circle"
        }
    }
}
