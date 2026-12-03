import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Two bundles, and what moved between them.
///
/// Built for the question a release actually raises: not "are these different" — every rebuild
/// is — but "what did this version add, drop or change". Both sides go through the same engine,
/// so a difference shown here is a difference between the bundles and not between two ways of
/// looking at one.
struct BundleComparisonView: View {
    let anatomy: BundleAnatomy
    var dismiss: (() -> Void)?

    @State private var other: BundleAnatomy?
    @State private var comparison: BundleComparison?
    @State private var isLoading = false
    @State private var failure: String?
    @State private var showsUnchanged = false
    @State private var isExporting = false
    @State private var isHashing = false
    @State private var hashProgress = ""

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .fileExporter(isPresented: $isExporting,
                      document: TextDocument(text: comparison?.markdown() ?? ""),
                      contentType: .plainText,
                      defaultFilename: "\(anatomy.identity.name) comparison") { _ in }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Compare Bundles").font(.headline)
                Text(anatomy.url.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if comparison != nil {
                Toggle("Show Unchanged", isOn: $showsUnchanged).toggleStyle(.checkbox)
                if isHashing {
                    ProgressView().controlSize(.small)
                    Text(hashProgress).font(.caption).foregroundStyle(.secondary)
                } else if comparison?.hasContentDigests != true {
                    Button("Compare Contents", systemImage: "number") { compareContents() }
                        .help("Hashes the components both bundles share, to tell a rebuild from something that actually changed. This is the only part of the comparison that reads every byte.")
                }
                Button("Export…", systemImage: "square.and.arrow.up") { isExporting = true }
            }
            Button(other == nil ? "Choose Bundle…" : "Choose Another…", systemImage: "folder") { choose() }
                .buttonStyle(.borderedProminent)
            if let dismiss { Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView("Inspecting the other bundle…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let comparison {
            if !comparison.hasDifferences && !showsUnchanged {
                ContentUnavailableView {
                    Label("No Differences", systemImage: "equal.circle")
                } description: {
                    Text("Nothing moved in the fields this comparison covers. Two builds can still differ byte for byte — a rebuild changes every file — without any of these answers changing.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list(comparison)
            }
        } else if let failure {
            ContentUnavailableView("Could Not Read That Bundle", systemImage: "exclamationmark.triangle",
                                   description: Text(failure))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("Choose a Bundle to Compare", systemImage: "arrow.left.arrow.right")
            } description: {
                Text("Pick another copy of this application — an older release, a build from a different branch — and this shows what changed: version, size, frameworks added or dropped, services, privacy manifests and signing.")
            } actions: {
                Button("Choose Bundle…") { choose() }.buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func list(_ comparison: BundleComparison) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                summary(comparison)
                ForEach(BundleComparison.Change.Group.allCases, id: \.self) { group in
                    let entries = showsUnchanged
                        ? comparison.changes.filter { $0.group == group }
                        : comparison.differences(in: group)
                    if !entries.isEmpty {
                        GroupBox(group.rawValue) {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(entries) { change in row(change) }
                            }
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .font(.callout).padding(20)
        }
    }

    private func summary(_ comparison: BundleComparison) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Before", value: comparison.leftName)
                LabeledContent("After", value: comparison.rightName)
                LabeledContent("Bundle Size") {
                    let delta = comparison.sizeDelta
                    HStack(spacing: 6) {
                        Text(FileSize.string(comparison.leftBytes))
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                        Text(FileSize.string(comparison.rightBytes))
                        if delta != 0 {
                            Text("(\(delta > 0 ? "+" : "−")\(FileSize.string(abs(delta))))")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                LabeledContent("Differences", value: "\(comparison.differences.count)")
                LabeledContent("Contents") {
                    Text(comparison.hasContentDigests
                         ? "Compared by digest: a component whose bytes are identical is reported as unchanged even if it was rebuilt."
                         : "Compared by version and size. Two builds can differ byte for byte with neither changing — use Compare Contents to settle it.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .labeledContentStyle(InspectionFieldStyle(labelWidth: 110))
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Summary")
        }
    }

    private func row(_ change: BundleComparison.Change) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: change.kind.symbol)
                .foregroundStyle(change.kind == .unchanged ? Color.secondary : Color.primary)
                .frame(width: 16).accessibilityHidden(true)
            Text(change.field).frame(minWidth: 160, alignment: .leading)
            Spacer(minLength: 8)
            switch change.kind {
            case .added:
                Text(change.after ?? "").fontWeight(.medium)
            case .removed:
                Text(change.before ?? "").strikethrough().foregroundStyle(.secondary)
            case .changed, .unchanged:
                HStack(spacing: 6) {
                    Text(change.before ?? "none").foregroundStyle(.secondary)
                    Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                    Text(change.after ?? "none")
                }
            }
        }
        .textSelection(.enabled)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(change.field), \(change.kind.rawValue), \(change.before ?? "none") to \(change.after ?? "none")")
    }

    private var footer: some View {
        HStack {
            Text("Both bundles are read by the same engine, so a difference here is a difference between them.")
            Spacer()
            Text("Read-only")
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 18).padding(.vertical, 8).background(.bar)
    }

    /// Hashes the components both sides share, so "rebuilt" can be told from "untouched".
    ///
    /// Version and size already answer most of it, and they cost nothing. This is the part that
    /// reads every byte, so it is a button rather than something the comparison does on arrival:
    /// a reader comparing two 573 MB applications should choose to pay for it.
    private func compareContents() {
        guard let other else { return }
        isHashing = true
        let shared = Set(anatomy.components.map(\.name)).intersection(other.components.map(\.name))
        let left = anatomy.components.filter { shared.contains($0.name) }
        let right = other.components.filter { shared.contains($0.name) }
        let total = left.count + right.count
        Task {
            var digests = BundleComparison.Digests()
            var done = 0
            for (component, isLeft) in left.map({ ($0, true) }) + right.map({ ($0, false) }) {
                guard isHashing else { return }
                let url = component.url
                let worker = Task.detached(priority: .userInitiated) {
                    try? BundleContentHash.component(at: url)
                }
                let digest = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                done += 1
                hashProgress = "\(done) of \(total)"
                guard let digest else { continue }
                if isLeft { digests.left[component.id] = digest } else { digests.right[component.id] = digest }
            }
            comparison = BundleComparison.compare(anatomy, other, digests: digests)
            isHashing = false
            hashProgress = ""
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Compare With"
        panel.prompt = "Compare"
        panel.allowedContentTypes = [.applicationBundle, .framework, .bundle, .pluginBundle, .package, .directory]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { await load(url) }
        }
    }

    private func load(_ url: URL) async {
        isLoading = true
        failure = nil
        defer { isLoading = false }
        let worker = Task.detached(priority: .userInitiated) { () -> Result<BundleAnatomy, Error> in
            do {
                let report = try AnatomyEngine().inspect(at: url)
                let signature = try? SecurityInspector().inspect(at: url)
                return .success(await BundleAnalyzer().analyze(report: report, signature: signature))
            } catch {
                return .failure(error)
            }
        }
        let outcome = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        switch outcome {
        case let .success(analysed):
            other = analysed
            comparison = BundleComparison.compare(anatomy, analysed)
        case let .failure(error):
            failure = error.localizedDescription
            comparison = nil
        }
    }
}

/// Plain text for the export panel, shared by the bundle report and the comparison.
struct TextDocument: FileDocument {
    static let readableContentTypes = [UTType.plainText]
    let text: String

    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(data: configuration.file.regularFileContents ?? Data(), encoding: .utf8) ?? ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
