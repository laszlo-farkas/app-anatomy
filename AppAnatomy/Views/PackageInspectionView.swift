import SwiftUI

struct PackageInspectionView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var report: PackageInspection?
    @State private var error: String?
    @State private var confirmLookup = false
    @State private var search = ""
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Pre-install Inspection", systemImage: "shippingbox")
                    .font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(url.lastPathComponent).font(.headline).textSelection(.enabled)
            if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        GroupBox("Download") {
                            VStack(alignment: .leading, spacing: 8) {
                                LabeledContent("Format", value: report.kind.rawValue)
                                LabeledContent("Size", value: FileSize.string(report.size))
                                if let modified = report.modified {
                                    LabeledContent("Modified", value: modified.formatted())
                                }
                                Text("Download provenance").font(.headline)
                                if report.downloadSources.isEmpty {
                                    Text("No recorded download source available.").foregroundStyle(.secondary)
                                } else {
                                    ForEach(Array(report.downloadSources.enumerated()), id: \.offset) { _, source in
                                        Text(source).textSelection(.enabled)
                                    }
                                }
                                LabeledContent("Quarantine metadata", value: report.quarantine == nil ? "Not recorded" : "Recorded")
                                if let quarantine = report.quarantine {
                                    Text(quarantine).font(.caption.monospaced()).textSelection(.enabled)
                                }
                                Text("Provenance is local metadata, not proof of origin or safety.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        GroupBox("File fingerprint") {
                            VStack(alignment: .leading, spacing: 8) {
                                if let hash = report.sha256 {
                                    Text(hash).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                                    Button("Look up hash on VirusTotal…", systemImage: "arrow.up.right.square") {
                                        confirmLookup = true
                                    }.disabled(report.virusTotalURL == nil)
                                    Text("Only the SHA-256 hash is shared when you choose to open the external report. The file is never uploaded.")
                                        .font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text(report.hashError ?? "Hash unavailable.").foregroundStyle(.secondary)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        GroupBox(report.kind.detailsTitle) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(report.kind.coverage).foregroundStyle(.secondary)
                                if let detailsError = report.detailsError {
                                    Label(detailsError, systemImage: "exclamationmark.triangle")
                                        .foregroundStyle(.orange)
                                }
                                TextField("Filter output", text: $search)
                                    .textFieldStyle(.roundedBorder)
                                    .disabled(report.details.isEmpty)
                                Text(filteredDetails(report.details))
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("This is an inventory of the container, not a malware scan or a recommendation to install it.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let error {
                ContentUnavailableView("Could Not Inspect File", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else {
                Spacer()
                ProgressView("Reading file without installing…").frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(24)
        .frame(width: 720, height: 650)
        .task(id: url) {
            let input = url
            let worker = Task.detached(priority: .userInitiated) { try PackageInspection.inspect(input) }
            do {
                report = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
        .confirmationDialog("Share the SHA-256 hash with VirusTotal?", isPresented: $confirmLookup) {
            Button("Open VirusTotal") {
                if let link = report?.virusTotalURL { openURL(link) }
            }
        } message: {
            Text("This opens your browser and sends the file fingerprint to VirusTotal, not the file itself.")
        }
    }

    private func filteredDetails(_ details: String) -> String {
        if details.isEmpty { return "No output available." }
        guard !search.isEmpty else { return details }
        let lines = details.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { $0.localizedCaseInsensitiveContains(search) }
        return lines.isEmpty ? "No matching entries." : lines.joined(separator: "\n")
    }
}
