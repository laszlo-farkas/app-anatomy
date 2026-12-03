import AppKit
import SwiftUI

struct SettingsView: View {
    private static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return [short, build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
    }

    @Environment(ApplicationStore.self) private var store
    var body: some View {
        @Bindable var store = store
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $store.appearance) {
                    Text("System").tag("System")
                    Text("Light").tag("Light")
                    Text("Dark").tag("Dark")
                }
            }
            Section("Library") {
                Toggle("Include system applications", isOn: $store.includeSystem)
                LabeledContent("Discovery", value: "/Applications, /System/Applications, ~/Applications")
                Text("Import applications from other locations with File → Inspect Application or drag them from Finder.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Inspection") {
                Text("Bundle snapshots are cached for up to two minutes, with a limit of three apps. Inspect Again always reads fresh data. Security checks run each time.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Clear Inspection Cache") { Task { await InspectionCache.shared.clear() } }
                Button("Clear Recent Inspections") { store.clearHistory() }
            }
            Section("Privacy") {
                Text("Inspection is read-only, and nothing leaves this Mac. Only Safe Uninstall changes anything, on items you tick yourself, and it moves them to the Trash rather than deleting them.")
                    .font(.callout)
                Text("Looking for the files an application leaves behind means reading well-known library locations. Apple's own private stores are skipped by name — contacts, call history, browsing history, home and family data, FaceTime, and the system's learned behaviour. They hold no other application's files, so they stay closed even when Full Disk Access has been granted.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent("Skipped stores", value: "\(RelatedFileScanner.privateAppleStores.count) folders")
                Button("Open Privacy Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            Section {
                // Read from the bundle so this cannot drift from the shipped version.
                Text("App Anatomy \(Self.version) · Static and live inspection\nInspections are read-only and delete nothing. No analytics, accounts or cloud services.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 620)
        .navigationTitle("Settings")
        .preferredColorScheme(store.appearance == "System" ? nil : (store.appearance == "Dark" ? .dark : .light))
    }
}
