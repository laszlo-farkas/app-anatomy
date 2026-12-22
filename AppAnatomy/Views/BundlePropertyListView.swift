import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Info.plist exactly as the bundle ships it.
///
/// Everything else in the bundle inspection is an interpretation, and every interpretation
/// leaves something out. This leaves nothing out: every key, in the order they sort, with the
/// catalog's description where there is one and without apology where there is not. An unknown
/// key is the interesting one — it is what the inspector has not been taught about yet — so it
/// is shown at the same weight as the rest rather than hidden behind an "advanced" switch.
struct BundlePropertyListView: View {
    let url: URL
    let name: String
    let session: BundleSession
    var dismiss: (() -> Void)?
    var downloadedList: BundlePropertyList? = nil
    var downloaded = false
    private var displayedList: BundlePropertyList? { downloaded ? downloadedList : session.propertyList }

    @State private var search = ""
    @State private var selection: String?
    @State private var isExporting = false

    private var nodes: [BundlePropertyList.Node] {
        let all = displayedList?.nodes ?? []
        guard !search.isEmpty else { return all }
        return all.filter { $0.matches(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let list = displayedList {
                if nodes.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    List(selection: $selection) {
                        OutlineGroup(nodes, children: \.children) { node in
                            row(node).tag(node.id)
                        }
                    }
                    .listStyle(.inset)
                    .accessibilityLabel("Info.plist keys")
                    footer(list)
                }
            } else if session.isReadingPropertyList {
                ProgressView("Reading Info.plist…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Info.plist Unavailable", systemImage: "doc.questionmark",
                                       description: Text(session.propertyListIssue ?? "This bundle has no readable Info.plist. Its structure can still be inspected."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { if !downloaded { await session.readPropertyList(at: url) } }
        .fileExporter(isPresented: $isExporting,
                      document: TextDocument(text: displayedList?.text() ?? ""),
                      contentType: .plainText, defaultFilename: "\(name) Info") { _ in }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Raw Info.plist").font(.headline)
                Text(displayedList?.url?.path ?? (downloaded ? name + "/Info.plist (archive snapshot)" : url.path))
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            TextField("Search keys and values", text: $search)
                .textFieldStyle(.roundedBorder).frame(width: 220)
            Button("Copy", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(displayedList?.text() ?? "", forType: .string)
            }
            .disabled(displayedList == nil)
            Button("Export…", systemImage: "square.and.arrow.up") { isExporting = true }
                .disabled(displayedList == nil)
            if let dismiss { Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private func footer(_ list: BundlePropertyList) -> some View {
        HStack {
            Text("\(list.keyCount) keys")
            if !list.undefinedKeys.isEmpty {
                Text("· \(list.undefinedKeys.count) without a description in this build")
            }
            Spacer()
            Text("Read-only")
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 18).padding(.vertical, 8).background(.bar)
    }

    private func row(_ node: BundlePropertyList.Node) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(node.key).font(.callout.monospaced()).lineLimit(1)
                if let definition = node.definition {
                    Text(definition.displayName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(minWidth: 180, alignment: .leading)
            Text(node.value.display)
                .font(.callout)
                .foregroundStyle(node.value.isContainer ? .secondary : .primary)
                .lineLimit(2).textSelection(.enabled)
            Spacer(minLength: 8)
            Text(node.value.typeName).font(.caption).foregroundStyle(.tertiary)
                .frame(width: 80, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .help(node.definition?.describedAs ?? node.id)
        .contextMenu {
            Button("Copy Key") { copy(node.key) }
            Button("Copy Value") { copy(node.value.display) }
            Button("Copy Path") { copy(node.id) }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
