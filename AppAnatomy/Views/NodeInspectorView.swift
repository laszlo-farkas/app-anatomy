import AppKit
import SwiftUI

/// The selected component, answered in the order the reader asks.
///
/// What the bundle scan already knows — kind, size, architectures — is on screen the moment a
/// component is selected. The Mach-O analysis follows, and the signing check, which costs the
/// most, arrives last. Nothing waits for the slowest answer, and each field says plainly when it
/// is still being worked out.
struct NodeInspectorView: View {
    let node: AnatomyNode
    /// The bundle's other Mach-O components, so relationships can be answered across the app.
    var components: [AnatomyNode] = []
    var fileFingerprintSubject: ExactFileFingerprint.Subject?
    /// Takes the reader to the application's Security section, when there is one to go to.
    var showApplicationSecurity: (() -> Void)?

    @Environment(ApplicationStore.self) private var store

    @State private var binary: MachOBinary?
    @State private var metadata: BundleMetadata?
    @State private var signature: CodeSignature?
    @State private var isReadingBinary = false
    @State private var isCheckingSignature = false
    @State private var issue: String?
    @State private var isShowingAnatomy = false
    @State private var isShowingSignature = false

    private var isInspectableBundle: Bool {
        [.application, .xpcService, .plugin, .bundle, .framework].contains(node.kind)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Label(node.url.lastPathComponent, systemImage: node.kind.symbol).font(.headline)
                Text(node.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                LabeledContent("Type", value: node.kind.rawValue)
                LabeledContent("Logical Size", value: FileSize.string(node.bytes))
                if node.kind == .staticLibrary {
                    LabeledContent("Architectures", value: node.architectures.isEmpty ? "Not inspected" : node.architectures.joined(separator: ", "))
                    Text("Static archive. Available architecture names come from the universal archive table; individual members are not inspected.").font(.caption).foregroundStyle(.secondary)
                }
                if node.kind == .symbolicLink {
                    Text("Symbolic links are shown but not traversed.").font(.caption).foregroundStyle(.secondary)
                }
                if let metadata {
                    Divider()
                    Text("Component Bundle").font(.headline)
                    LabeledContent("Identifier", value: metadata.identifier ?? "Not declared")
                    LabeledContent("Version", value: metadata.version ?? "Not declared")
                    LabeledContent("Executable", value: metadata.executable ?? "Not declared")
                }
                if isReadingBinary { ProgressView("Reading the binary…") }
                if node.kind == .executable && node.architectures.isEmpty {
                    Text("Executable file; no supported Mach-O header was found.").font(.caption).foregroundStyle(.secondary)
                }
                if let binary, let slice = binary.primarySlice { machO(binary, slice: slice) }
                if let issue { Text(issue).font(.caption).foregroundStyle(.secondary) }
                if let fileFingerprintSubject {
                    Divider()
                    ExactFileFingerprintCard(subject: fileFingerprintSubject).id(fileFingerprintSubject)
                }
                if node.kind != .symbolicLink, node.kind != .staticLibrary {
                    Button("Code Signature…", systemImage: "signature") { isShowingSignature = true }
                }
                // The same component, seen as part of the application rather than as a file:
                // what it links to, who signed it, what it shares, what it leaves behind.
                Button("Show in Anatomy", systemImage: "point.3.connected.trianglepath.dotted") {
                    store.showInAnatomy(.component(node.id))
                }
                Button("Reveal in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
            }
            .font(.callout).labeledContentStyle(InspectionFieldStyle(labelWidth: 88)).textSelection(.enabled).padding(18)
        }
        .sheet(isPresented: $isShowingAnatomy) {
            if let binary {
                BinaryAnatomyView(
                    name: node.url.lastPathComponent, binary: binary, signature: signature,
                    isCheckingSignature: isCheckingSignature, components: components,
                    showApplicationSecurity: showApplicationSecurity.map { action in
                        { isShowingAnatomy = false; action() }
                    },
                    dismiss: { isShowingAnatomy = false })
            }
        }
        .sheet(isPresented: $isShowingSignature) {
            // The component's own signature, not the application's: a framework has its own
            // identity, its own team and its own verdict.
            CodeSignatureView(url: node.url, name: node.url.lastPathComponent,
                              dismiss: { isShowingSignature = false })
                .frame(width: 860, height: 700)
        }
        .task(id: node.id) { await load() }
    }

    /// The summary that fits an inspector column; the full analysis is one click away.
    @ViewBuilder
    private func machO(_ binary: MachOBinary, slice: MachOBinary.Slice) -> some View {
        Divider()
        Text("Binary Anatomy").font(.headline)
        LabeledContent("Mach-O", value: slice.header.fileType.title)
        LabeledContent("Architecture", value: binary.support.title)
        if binary.slices.count > 1 {
            LabeledContent("Slices", value: binary.architectures.joined(separator: ", "))
        }
        LabeledContent("Minimum \(slice.platform ?? "OS")", value: slice.minimumOS ?? "Not declared")
        LabeledContent("SDK", value: slice.sdk ?? "Not declared")
        LabeledContent("Signature", value: signature?.presence.rawValue
            ?? (isCheckingSignature ? "Checking…" : (slice.security.hasCodeSignature ? "Present in binary" : "Not present")))
        LabeledContent("Hardened Runtime", value: signature?.hardenedRuntime.rawValue
            ?? (isCheckingSignature ? "Checking…" : "Unknown"))
        LabeledContent("Linked", value: "\(slice.dependencies.count) librar\(slice.dependencies.count == 1 ? "y" : "ies")")
        ForEach(MachOBinary.Dependency.Classification.ordered, id: \.self) { classification in
            let count = slice.dependencies.filter { $0.classification == classification }.count
            if count > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(classification.group).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text("\(count)").foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
        Button("Binary Anatomy…", systemImage: "cube.transparent") { isShowingAnatomy = true }
    }

    /// Three phases, so a slow answer never holds up one that is already known.
    private func load() async {
        binary = nil
        metadata = nil
        signature = nil
        issue = nil
        let selected = node
        guard selected.kind != .symbolicLink, selected.kind != .staticLibrary else { return }

        if !selected.architectures.isEmpty {
            isReadingBinary = true
            do {
                let analysed = try await MachOCache.shared.details(at: selected.url)
                try Task.checkCancellation()
                binary = analysed
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
            isReadingBinary = false
        } else if isInspectableBundle {
            let worker = Task.detached(priority: .userInitiated) { try BundleMetadata.read(at: selected.url) }
            do {
                let read = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                metadata = read
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }

        guard !Task.isCancelled, binary != nil else { return }
        isCheckingSignature = true
        let signing = Task.detached(priority: .utility) { try SecurityInspector().inspect(at: selected.url) }
        do {
            let checked = try await withTaskCancellationHandler { try await signing.value } onCancel: { signing.cancel() }
            try Task.checkCancellation()
            signature = checked
        } catch {}
        isCheckingSignature = false
    }
}
