import SwiftUI

/// File evidence is computed only on request. The external report button
/// shares this exact digest only after confirmation and fresh local identity
/// validation. The view never uploads file bytes or sends paths.
struct ExactFileFingerprintCard: View {
    let subject: ExactFileFingerprint.Subject
    @Environment(\.openURL) private var openURL
    @State private var task: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var receipt: ExactFileFingerprint.Receipt?
    @State private var consent = ExactFileFingerprint.LookupConsent()
    @State private var pending: ExactFileFingerprint.LookupConsent.Review?
    @State private var confirming = false
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Exact File Fingerprint").font(.headline)
            if let receipt {
                Text(receipt.sha256).font(.caption.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(FileSize.string(receipt.bytes)) · SHA-256 of this file's bytes")
                    .font(.caption).foregroundStyle(.secondary)
                if task == nil {
                    Button("Look up hash on VirusTotal…", systemImage: "arrow.up.right.square") {
                        pending = consent.prepare(receipt, currentSubject: subject)
                        confirming = pending != nil
                    }
                    .disabled(receipt.virusTotalURL == nil)
                }
            } else {
                Text("Compute the SHA-256 of this selected regular file, not an app or folder fingerprint.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if task != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { invalidate(clearReceipt: false) }
                }
            } else {
                Button(receipt == nil ? "Compute SHA-256" : "Recompute SHA-256", systemImage: "number") { compute() }
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(.secondary) }
            Text("No automatic lookup. Only the reviewed hash is shared if you confirm; the file is never uploaded.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onDisappear { invalidate(clearReceipt: true) }
        .confirmationDialog("Share the SHA-256 hash with VirusTotal?", isPresented: $confirming,
                            presenting: pending) { reviewed in
            Button("Open VirusTotal") { lookup(reviewed) }
        } message: { reviewed in
            Text("Open an external report for the reviewed SHA-256: \(reviewed.receipt.sha256). The file is never uploaded.")
        }
    }

    private func invalidate(clearReceipt: Bool) {
        generation = UUID(); task?.cancel(); task = nil
        consent.invalidate(); pending = nil; confirming = false
        if clearReceipt { receipt = nil }
    }

    private func compute() {
        invalidate(clearReceipt: true)
        issue = nil
        let request = generation, selected = subject
        task = Task { @MainActor in
            let worker = Task.detached(priority: .utility) { try ExactFileFingerprint.compute(selected) }
            do {
                let value = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, generation == request else { return }
                receipt = value; task = nil
            } catch {
                guard !Task.isCancelled, generation == request else { return }
                issue = error.localizedDescription; task = nil
            }
        }
    }

    private func lookup(_ review: ExactFileFingerprint.LookupConsent.Review) {
        guard task == nil, let receipt,
              let url = consent.consume(review, currentReceipt: receipt, currentSubject: subject) else { return }
        pending = nil
        let request = generation, selected = subject
        task = Task { @MainActor in
            let worker = Task.detached(priority: .utility) { ExactFileFingerprint.isCurrent(receipt, subject: selected) }
            let current = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, generation == request else { return }
            task = nil
            if current {
                openURL(url)
            } else {
                self.receipt = nil
                issue = "The file changed or is unavailable. Recompute the fingerprint before lookup."
            }
        }
    }
}
