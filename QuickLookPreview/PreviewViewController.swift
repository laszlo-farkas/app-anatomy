import AppKit
@preconcurrency import QuickLookUI
import SwiftUI

@MainActor
final class PreviewViewController: NSViewController, @preconcurrency QLPreviewingController {
    private var worker: Task<QuickLookDownloadSummary, Error>?
    private var epoch = QuickLookRequestEpoch()
    private var host: NSHostingController<QuickLookDownloadView>?

    override func loadView() {
        let local = NSView(frame: NSRect(x: 0, y: 0, width: 590, height: 450))
        view = local
        preferredContentSize = local.frame.size
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        worker?.cancel()
        // Never keep a prior selected file’s evidence visible while the next
        // file loads or fails, even when Finder reuses the same controller.
        clearHost()
        let requestID = epoch.begin()
        let task = Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            return try QuickLookDownloadSummary.inspect(url)
        }
        worker = task
        Task { @MainActor in
            do {
                let report = try await task.value
                try Task.checkCancellation()
                guard epoch.finish(requestID) else { throw CancellationError() }
                worker = nil
                let controller = NSHostingController(rootView: QuickLookDownloadView(summary: report))
                host = controller
                addChild(controller)
                controller.view.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(controller.view)
                NSLayoutConstraint.activate([
                    controller.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    controller.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    controller.view.topAnchor.constraint(equalTo: view.topAnchor),
                    controller.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
                ])
                handler(nil)
            } catch {
                if epoch.finish(requestID) {
                    worker = nil
                    clearHost()
                }
                handler(error)
            }
        }
    }

    private func clearHost() {
        host?.view.removeFromSuperview()
        host?.removeFromParent()
        host = nil
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        epoch.invalidate()
        worker?.cancel()
        worker = nil
        clearHost()
    }
}

struct QuickLookDownloadView: View {
    let summary: QuickLookDownloadSummary
    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(Color.accentColor)
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 3) {
                    Text("App Anatomy").font(.caption).foregroundStyle(.secondary)
                    Text(summary.displayName).font(.title2.bold()).lineLimit(2)
                    Text(summary.kind.rawValue).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
            }
            GroupBox("Download") {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: summary.byteCount, countStyle: .file))
                    LabeledContent("Modified", value: summary.modified.formatted())
                    LabeledContent("Container marker", value: summary.recognizedHeader ? "Recognized" : "Unrecognized")
                    LabeledContent("Source metadata", value: summary.provenance.sourceStatus.rawValue)
                    if !summary.provenance.hosts.isEmpty {
                        LabeledContent("Recorded source hosts") {
                            VStack(alignment: .trailing, spacing: 3) {
                                ForEach(Array(summary.provenance.hosts.prefix(3)), id: \.self) { host in
                                    Text(verbatim: host).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                }
                                if summary.provenance.hosts.count > 3 {
                                    Text("Open App Anatomy for the remaining hosts.").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else if summary.provenance.sourceStatus == .recorded {
                        Text("No displayable HTTP(S) host in the recorded metadata.").font(.caption2).foregroundStyle(.secondary)
                    }
                    LabeledContent("Quarantine metadata", value: summary.provenance.quarantineStatus.rawValue)
                    if let date = summary.provenance.recordedQuarantineDate {
                        LabeledContent("Recorded quarantine date", value: date.formatted())
                    }
                    Text("Local provenance hints are not proof of origin, installation date or safety.")
                        .font(.caption2).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("SHA-256 file fingerprint") {
                if let hash = summary.sha256 {
                    Text(hash).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("Open App Anatomy for a complete fingerprint of this larger file.")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Label("Preview only. Nothing is mounted, extracted or executed. This is not a signature or malware check.",
                  systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
