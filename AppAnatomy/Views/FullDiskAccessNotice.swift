import AppKit
import SwiftUI

/// Explains a permission gap and offers the one action that closes it.
///
/// macOS gives no way to ask for Full Disk Access from inside an application: there is no
/// prompt to raise, only System Settings. So rather than failing quietly, the scan reports
/// which locations were refused and this states plainly what is missing, what it costs, and
/// where to grant it. It stays until access is granted, and the scan re-runs on return.
struct FullDiskAccessNotice: View {
    let deniedLocations: [URL]
    let retry: () -> Void

    @State private var isExplaining = false

    private var summary: String {
        let names = deniedLocations.map(\.lastPathComponent)
        return switch names.count {
        case 0: ""
        case 1: names[0]
        case 2: "\(names[0]) and \(names[1])"
        default: "\(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }

    var body: some View {
        GroupBox {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "lock.trianglebadge.exclamationmark")
                    .font(.title2).foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("These results are incomplete").font(.headline)
                    Text("The system refused \(summary). Files this application leaves there cannot be listed until App Anatomy is allowed to read them. Granting it usually asks you to quit and reopen App Anatomy.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button("Open Privacy Settings…") { openFullDiskAccessSettings() }
                            .buttonStyle(.borderedProminent)
                        Button("What is this for?") { isExplaining = true }
                        Button("Scan Again", action: retry)
                    }
                    .padding(.top, 2)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
        }
        .sheet(isPresented: $isExplaining) { explanation }
        // Returning from System Settings is the moment the answer may have changed.
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification)) { _ in retry() }
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Full Disk Access", systemImage: "externaldrive.badge.person.crop")
                .font(.title2.bold())
            Text("The Uninstall inspector lists the files an application leaves behind: its preferences, caches, logs, containers and launch agents. Several of those locations are protected by macOS, and an application can only read them once you allow it.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                Label("Scanning only reads. Nothing moves unless you choose it in Safe Uninstall, and then it goes to the Trash.",
                      systemImage: "eye")
                Label("Nothing is sent anywhere. There is no account, no network use and no telemetry.",
                      systemImage: "wifi.slash")
                Label("Apple's own private stores — contacts, call history, browsing history — are skipped even with access granted. They hold no other application's files.",
                      systemImage: "hand.raised")
                Label("Without access the inspector still works; its results are simply incomplete, and it says so.",
                      systemImage: "checkmark.circle")
            }
            .font(.callout)
            .labelStyle(.titleAndIcon)

            if !deniedLocations.isEmpty {
                Text("Currently refused:").font(.callout.weight(.medium))
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(deniedLocations, id: \.self) { location in
                        Text(location.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
            }

            Text("Grant it in System Settings under Privacy & Security, then Full Disk Access.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Close") { isExplaining = false }
                Button("Open Privacy Settings…") {
                    openFullDiskAccessSettings()
                    isExplaining = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 520)
        .textSelection(.enabled)
    }

    private func openFullDiskAccessSettings() {
        let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        guard let url = URL(string: pane) else { return }
        NSWorkspace.shared.open(url)
    }
}
