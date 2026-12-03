import SwiftUI

/// The trailing inspector's companion to the selected application: what it stores on disk, and
/// what it has left outside its own bundle.
///
/// It used to summarise the signature and live activity too. Both are now the Overview's, which
/// answers the same questions in one place and with the limitation attached to each answer — and
/// two summaries of one application are two chances to word it differently. What stayed is the
/// part the Overview does not cover: the files that live outside the bundle, which is the
/// Uninstall inspector's subject rather than the application's own anatomy.
///
/// Every row here is produced by the inspection engine. Where a value is not obtainable the row
/// says so rather than showing a zero.
struct AppSummaryInspector: View {
    let report: AnatomyReport?
    let related: UninstallReport?
    let isScanningRelated: Bool
    /// Opens the Uninstall action. The related files are its subject, so the rows that list them
    /// lead to it — and it is an action now, not a section to be switched to.
    let showUninstall: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                resources
            }
            .padding(14)
        }
        .labeledContentStyle(InspectionFieldStyle(labelWidth: 130))
    }

    // MARK: Resources

    private var resources: some View {
        InspectorCard("Resources") {
            if let report {
                // Kept beside the related files on purpose: this is what the bundle holds, and
                // everything under it is what the application put elsewhere.
                countRow("Inside the bundle", "internaldrive",
                         FileSize.string(report.root.bytes))
            }
            if let related {
                if related.isIncompleteWithoutPermission {
                    Button { showUninstall() } label: {
                        Label("Incomplete without Full Disk Access", systemImage: "lock.trianglebadge.exclamationmark")
                            .font(.caption).foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                if related.files.isEmpty {
                    Text("No related files were found outside the bundle.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(related.populatedCategories, id: \.self) { category in
                        let count = related.count(in: category)
                        Button { showUninstall() } label: {
                            countRow(category.rawValue, category.symbol,
                                     "\(count) \(count == 1 ? "item" : "items")")
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if isScanningRelated {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else {
                Text("Related files have not been scanned.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Rows

    private func countRow(_ title: String, _ symbol: String, _ value: String) -> some View {
        LabeledContent {
            Text(value).foregroundStyle(.primary)
        } label: {
            Label(title, systemImage: symbol)
        }
        .font(.callout)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value)")
    }

}

/// A titled inspector card.
///
/// The surface is set explicitly rather than taken from `GroupBox`, whose default fill does
/// not follow the colour scheme inside an inspector column and renders light on dark there.
struct InspectorCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
        }
    }
}
