import SwiftUI

struct BundleMetadataView: View {
    let metadata: BundleMetadata?
    let issue: String?
    let modificationDate: Date?

    var body: some View {
        DisclosureGroup("Bundle Declarations") {
            VStack(alignment: .leading, spacing: 12) {
                if let modificationDate {
                    LabeledContent("Bundle Modified", value: modificationDate.formatted())
                }
                if let issue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
                if let metadata {
                    LabeledContent("Category", value: metadata.category ?? "Not declared")
                    if let copyright = metadata.copyright { Text(copyright) }
                    DisclosureGroup("URL Types (\(metadata.urlTypes.count))") {
                        if metadata.urlTypes.isEmpty { Text("No URL types declared.") }
                        ForEach(Array(metadata.urlTypes.enumerated()), id: \.offset) { _, type in
                            VStack(alignment: .leading) {
                                Text(type.name ?? "Unnamed URL Type").fontWeight(.medium)
                                Text("Role: \(type.role ?? "Not declared")")
                                Text(type.schemes.isEmpty ? "No schemes declared" : type.schemes.joined(separator: ", "))
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    DisclosureGroup("Document Types (\(metadata.documentTypes.count))") {
                        if metadata.documentTypes.isEmpty { Text("No document types declared.") }
                        ForEach(Array(metadata.documentTypes.enumerated()), id: \.offset) { _, type in
                            VStack(alignment: .leading) {
                                Text(type.name ?? "Unnamed Document Type").fontWeight(.medium)
                                Text("Role: \(type.role ?? "Not declared")")
                                if !type.contentTypes.isEmpty { Text(type.contentTypes.joined(separator: ", ")) }
                                if !type.extensions.isEmpty { Text("Extensions: \(type.extensions.joined(separator: ", "))") }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    DisclosureGroup("Privacy Declarations (\(metadata.privacyDeclarations.count))") {
                        Text("Usage descriptions explain intended access. They do not show whether permission was requested or granted. Raw Info.plist values are shown; localized overrides and nested components are not included.")
                            .foregroundStyle(.secondary)
                        if metadata.privacyDeclarations.isEmpty {
                            Text("No usage descriptions found. This does not establish that the app accesses no private data.")
                        }
                        ForEach(metadata.privacyDeclarations, id: \.key) { declaration in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(declaration.key).font(.callout.monospaced())
                                Text(declaration.explanation.isEmpty ? "Empty usage description" : declaration.explanation)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .font(.callout)
            .accessibilityElement(children: .contain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
        }
    }
}
