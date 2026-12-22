import AppKit
import SwiftUI
import QuickLook

struct AnatomyView: View {
    let report: AnatomyReport
    let componentsOnly: Bool
    @Binding var selectedNodeID: String?
    var downloaded = false
    @State private var previewURL: URL?
    /// Top-level rows start open; this records only the ones deliberately closed.
    ///
    /// `OutlineGroup` offers no way to set an initial expansion, so the first level is a
    /// `DisclosureGroup` with its own binding. Deeper levels stay collapsed by default,
    /// which is what keeps a large bundle readable.
    @State private var collapsedTopLevel: Set<String> = []
    @State private var search = ""
    /// Off by default. A bundle holds thousands of small files that answer nothing, and
    /// burying the parts that matter under `.DS_Store` and every localized string table is
    /// how a file listing stops being useful.
    @AppStorage("bundleContentsShowAllFiles") private var showAllFiles = false

    /// The tree as it is shown: filtered by the search term and, unless the reader asked for
    /// everything, without the bookkeeping files.
    ///
    /// A folder survives when it or anything inside it matches, so a hit five levels down is
    /// still reachable rather than hidden behind a parent that happens not to match.
    private var visibleTopLevel: [AnatomyNode] {
        (report.root.children ?? []).compactMap { filtered($0) }
    }

    private func filtered(_ node: AnatomyNode) -> AnatomyNode? {
        let isNoise = !showAllFiles && Self.isBookkeeping(node)
        if let children = node.children {
            let kept = children.compactMap { filtered($0) }
            if !kept.isEmpty { return AnatomyNode(id: node.id, url: node.url, kind: node.kind, bytes: node.bytes, architectures: node.architectures, children: kept) }
            guard !isNoise, matches(node) else { return nil }
            return AnatomyNode(id: node.id, url: node.url, kind: node.kind, bytes: node.bytes, architectures: node.architectures, children: [])
        }
        guard !isNoise, matches(node) else { return nil }
        return node
    }

    private func matches(_ node: AnatomyNode) -> Bool {
        guard !search.isEmpty else { return true }
        return node.url.lastPathComponent.localizedCaseInsensitiveContains(search)
            || node.id.localizedCaseInsensitiveContains(search)
            || node.kind.rawValue.localizedCaseInsensitiveContains(search)
    }

    /// Files that exist for the filesystem or the build system rather than for the app.
    private static func isBookkeeping(_ node: AnatomyNode) -> Bool {
        let name = node.url.lastPathComponent
        if name.hasPrefix(".") { return true }
        return ["CodeResources", "Icon\r"].contains(name)
    }

    private var selectedFile: AnatomyNode? {
        func find(_ node: AnatomyNode) -> AnatomyNode? {
            if node.id == selectedNodeID { return node.kind == .file ? node : nil }
            for child in node.children ?? [] {
                if let match = find(child) { return match }
            }
            return nil
        }
        return find(report.root)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(componentsOnly ? "Embedded Components" : "Bundle Contents").font(.headline)
                Spacer(minLength: 8)
                TextField("Search files", text: $search)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                Toggle("Show All Files", isOn: $showAllFiles)
                    .toggleStyle(.checkbox)
                    .help("Include hidden files and the signature's own bookkeeping.")
                if !downloaded {
                    Button("Quick Look", systemImage: "eye") { previewURL = selectedFile?.url }
                        .disabled(selectedFile == nil)
                        .keyboardShortcut("y", modifiers: .command)
                }
                Text("\(report.fileCount) files").foregroundStyle(.secondary)
            }.padding(.horizontal, 18).padding(.vertical, 12)
            if componentsOnly {
                let components = (report.root.children ?? []).flatMap(\.components).filter(matches)
                List(components, selection: $selectedNodeID) { node in row(node).tag(node.id) }
                    .overlay {
                        if components.isEmpty {
                            ContentUnavailableView("No Components Found", systemImage: "shippingbox")
                        }
                    }
            } else {
                List(selection: $selectedNodeID) {
                    ForEach(visibleTopLevel) { top in
                        if let children = top.children, !children.isEmpty {
                            DisclosureGroup(isExpanded: expansion(of: top)) {
                                OutlineGroup(children, children: \.children) { node in
                                    row(node).tag(node.id)
                                }
                            } label: {
                                row(top).tag(top.id)
                            }
                        } else {
                            row(top).tag(top.id)
                        }
                    }
                }
            }
        }
        .quickLookPreview($previewURL)
        .onChange(of: selectedNodeID) { _, _ in
            if !downloaded && previewURL != nil { previewURL = selectedFile?.url }
        }
        .onChange(of: report.inspectedAt) { _, _ in
            previewURL = nil
            // Another bundle reuses the same relative ids, so a closure must not carry over.
            collapsedTopLevel = []
        }
        .onDisappear { previewURL = nil }
    }

    private func expansion(of node: AnatomyNode) -> Binding<Bool> {
        Binding {
            !collapsedTopLevel.contains(node.id)
        } set: { isOpen in
            if isOpen { collapsedTopLevel.remove(node.id) } else { collapsedTopLevel.insert(node.id) }
        }
    }

    private func row(_ node: AnatomyNode) -> some View {
        HStack(spacing: 10) {
            Image(systemName: node.kind.symbol).foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(node.url.lastPathComponent).lineLimit(1)
                if componentsOnly { Text(node.id).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            Text(node.architectures.isEmpty ? node.kind.rawValue : node.architectures.joined(separator: ", "))
                .font(.caption).foregroundStyle(.secondary)
            Text(FileSize.string(node.bytes))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 75, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .help(node.id)
        .contextMenu {
            if !downloaded && node.kind == .file {
                Button("Quick Look", systemImage: "eye") {
                    selectedNodeID = node.id
                    previewURL = node.url
                }
            }
            if !downloaded { Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) } }
            Button("Copy Relative Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(node.id, forType: .string)
            }
        }
    }
}
