import SwiftUI

/// The selected installed bundle only. Observations are stored locally only
/// after an explicit Save Observation action and a fresh signed identity check.
struct InstalledBundleProvenanceView: View {
    struct SelectionID: Hashable {
        let subject: BundleDownloadProvenance.Subject
        let declaredID: String?
        let signatureDate: Date?
        let scope: BundleProvenanceHistory.Scope?
    }

    let subject: BundleDownloadProvenance.Subject
    let declaredID: String?
    let signature: CodeSignature?
    private let historyStore: BundleProvenanceHistoryStore?

    init(subject: BundleDownloadProvenance.Subject, declaredID: String?, signature: CodeSignature?) {
        self.init(subject: subject, declaredID: declaredID, signature: signature, historyStore: Self.localStore())
    }

    /// The same native view can be exercised against an isolated store without
    /// writing the user's history. An explicitly nil store stays unavailable.
    init(subject: BundleDownloadProvenance.Subject, declaredID: String?, signature: CodeSignature?,
         historyStore: BundleProvenanceHistoryStore?) {
        self.subject = subject
        self.declaredID = declaredID
        self.signature = signature
        self.historyStore = historyStore
    }

    var scope: BundleProvenanceHistory.Scope? {
        .installed(subject: subject, declaredID: declaredID, signature: signature)
    }
    var selectionID: SelectionID {
        .init(subject: subject, declaredID: declaredID,
              signatureDate: signature?.inspectedAt, scope: scope)
    }
    @State private var observation: BundleDownloadProvenance?
    @State private var receipt: BundleProvenanceCapture.Receipt?
    @State private var entries: [BundleProvenanceHistory.Entry] = []
    @State private var loading = true
    @State private var busy = false
    @State private var historyError = false
    @State private var status: String?
    @State private var showForget = false
    @State private var action: Task<Void, Never>?

    nonisolated private static func localStore() -> BundleProvenanceHistoryStore? {
        guard let parent = FileManager.default.urls(for: .applicationSupportDirectory,
                                                     in: .userDomainMask).first else { return nil }
        return .init(directory: parent.appendingPathComponent(
            "com.laszlo-farkas.appanatomy.provenance-history", isDirectory: true))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            BundleProvenanceCard(observation: observation)
            GroupBox("Local Observation History") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Save a snapshot of the displayed source hosts and quarantine metadata on this Mac. Nothing is collected automatically or uploaded. This is not browser download history.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if scope == nil {
                        Text("History requires verified local signing identity for this selected app.")
                            .foregroundStyle(.secondary)
                    } else if loading || busy {
                        ProgressView(busy ? "Checking and saving local evidence…" : "Loading local observations…")
                    } else if historyError {
                        Label("The local history could not be read safely.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    } else if entries.isEmpty {
                        Text("No saved observations.").foregroundStyle(.secondary)
                    } else {
                        DisclosureGroup("Saved observations (\(entries.count))") {
                            ForEach(entries.reversed()) { entry in
                                VStack(alignment: .leading, spacing: 4) {
                                    LabeledContent("First observed", value: entry.firstObserved.formatted())
                                    LabeledContent("Last observed", value: entry.lastObserved.formatted())
                                    LabeledContent("Source metadata", value: entry.observation.sourceStatus.rawValue)
                                    if !entry.observation.hosts.isEmpty {
                                        Text(verbatim: entry.observation.hosts.joined(separator: ", "))
                                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                    }
                                    LabeledContent("Quarantine metadata", value: entry.observation.quarantineStatus.rawValue)
                                    if let date = entry.observation.recordedQuarantineDate {
                                        LabeledContent("Recorded quarantine date", value: date.formatted())
                                    }
                                }.padding(.vertical, 5)
                                Divider()
                            }
                        }
                    }
                    if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
                    HStack {
                        Button("Save Observation", systemImage: "square.and.arrow.down") { save() }
                            .disabled(loading || busy || historyError || scope == nil || receipt == nil ||
                                      observation?.sourceStatus == .unavailable ||
                                      observation?.quarantineStatus == .unavailable)
                        Spacer()
                        Button("Clear This History", systemImage: "trash", role: .destructive) { showForget = true }
                            .disabled(loading || busy || historyError || entries.isEmpty || scope == nil)
                    }
                }
                .font(.callout).padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: selectionID) { await reload() }
        .onDisappear { action?.cancel(); action = nil }
        .confirmationDialog("Clear this app's local observations?", isPresented: $showForget) {
            Button("Clear This History", role: .destructive) { forget() }
        } message: {
            Text("Only the history for this app's inspected location and signing identity will be removed.")
        }
    }

    private struct Snapshot: Sendable {
        let receipt: BundleProvenanceCapture.Receipt?
        let entries: [BundleProvenanceHistory.Entry]?
    }

    @MainActor private func reload() async {
        action?.cancel(); action = nil
        loading = true; busy = false; status = nil
        observation = nil; receipt = nil; entries = []; historyError = false
        let selected = subject, selectedScope = scope, selectedStore = historyStore
        let worker = Task.detached(priority: .utility) {
            let receipt = BundleProvenanceCapture.read(subject: selected)
            guard let selectedScope else { return Snapshot(receipt: receipt, entries: []) }
            guard let store = selectedStore else { return Snapshot(receipt: receipt, entries: nil) }
            let entries = try? store.load().history(for: selectedScope)
            return Snapshot(receipt: receipt, entries: entries)
        }
        let snapshot = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled else { return }
        receipt = snapshot.receipt; observation = snapshot.receipt?.observation ?? .unavailable
        entries = snapshot.entries ?? []; historyError = snapshot.entries == nil
        loading = false
    }

    private struct Outcome: Sendable {
        let entries: [BundleProvenanceHistory.Entry]?
        let status: String
    }

    @MainActor private func save() {
        guard !busy, !loading, !historyError, let selectedReceipt = receipt,
              let selectedScope = scope, let store = historyStore else { return }
        busy = true; status = nil
        let selected = subject, id = declaredID, signed = signature
        action = Task { @MainActor in
            let worker = Task.detached(priority: .utility) {
                guard !Task.isCancelled else { return Outcome(entries: nil, status: "Cancelled.") }
                do {
                    let result = try BundleProvenanceCapture.save(selectedReceipt, currentSubject: selected,
                        declaredID: id, inspectedSignature: signed, explicitlyApproved: true, store: store)
                    let message: String
                    switch result {
                    case .recorded: message = "Observation saved locally."
                    case .unchanged: message = "Unchanged evidence; last observed time updated."
                    case .stale: message = "Evidence changed or signing identity could not be verified. Reinspect before saving."
                    case .notApproved, .unavailable: message = "Observation was not saved."
                    }
                    return Outcome(entries: try store.load().history(for: selectedScope), status: message)
                } catch {
                    return Outcome(entries: nil, status: "Could not safely update local history.")
                }
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            entries = result.entries ?? []; historyError = result.entries == nil
            busy = false; status = result.status
        }
    }

    @MainActor private func forget() {
        guard !busy, !loading, !historyError, let selectedScope = scope,
              let store = historyStore else { return }
        busy = true; status = nil
        action = Task { @MainActor in
            let worker = Task.detached(priority: .utility) {
                guard !Task.isCancelled else { return Outcome(entries: nil, status: "Cancelled.") }
                do {
                    try store.forget(selectedScope, explicitlyApproved: true)
                    return Outcome(entries: try store.load().history(for: selectedScope), status: "This app's local history cleared.")
                } catch {
                    return Outcome(entries: nil, status: "Could not safely clear local history.")
                }
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            entries = result.entries ?? []; historyError = result.entries == nil
            busy = false; status = result.status
        }
    }
}

/// Presentation only. Also rendered in an independent native component
/// regression with actual local evidence; no launch or acceptance is needed.
struct BundleProvenanceCard: View {
    let observation: BundleDownloadProvenance?
    var body: some View {
        GroupBox("Download Provenance") {
            VStack(alignment: .leading, spacing: 10) {
                if let observation {
                    LabeledContent("Source metadata", value: observation.sourceStatus.rawValue)
                    if !observation.hosts.isEmpty {
                        LabeledContent("Recorded source hosts") {
                            VStack(alignment: .trailing, spacing: 3) {
                                ForEach(observation.hosts, id: \.self) { host in
                                    Text(verbatim: host)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    } else if observation.sourceStatus == .recorded {
                        Text("No displayable HTTP(S) host in the recorded metadata.")
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("Quarantine metadata", value: observation.quarantineStatus.rawValue)
                    if let date = observation.recordedQuarantineDate {
                        LabeledContent("Recorded quarantine date", value: date.formatted())
                    }
                } else {
                    ProgressView("Reading local bundle metadata…")
                }
                Label("Local metadata is an unverified hint, not proof of the download source, installation date or safety. Missing metadata does not establish that the item was never downloaded.",
                      systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
