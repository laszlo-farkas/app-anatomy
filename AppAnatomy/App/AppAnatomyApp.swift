import AppKit
import SwiftUI

@main
struct AppAnatomyApp: App {
    @State private var store = ApplicationStore()
    @State private var updates = AnatomyUpdates()
    @State private var updateMonitor = UpdateMonitorLifecycle.local()
    @AppStorage("checkForUpdatesAutomatically") private var checksForUpdatesAutomatically = true
    @AppStorage(TermsAcceptance.key) private var acceptedTermsRevision = 0

    private var mayUseApp: Bool {
        TermsAcceptance.permitsUse(acceptedRevision: acceptedTermsRevision)
    }

    var body: some Scene {
        WindowGroup {
            if mayUseApp {
                ContentView()
                    .environment(store)
                    .environment(\.updateMonitorLifecycle, updateMonitor)
                    .frame(minWidth: 1180, minHeight: 760)
                    .task(id: acceptedTermsRevision) {
                        await updateMonitor?.runWindow(acceptedRevision: acceptedTermsRevision)
                    }
                    .task {
                        if checksForUpdatesAutomatically { await updates.checkIfDue() }
                    }
            } else {
                TermsOfUseView(onAccept: { acceptedTermsRevision = TermsAcceptance.revision })
            }
        }
        .defaultSize(width: 1440, height: 900)
        // Keep window resizing independent of changing detail/inspector content.
        // The root frame supplies the minimum size without content-driven window resizing.
        .windowResizability(.automatic)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Inspect Application…") { store.chooseApplications() }
                    .keyboardShortcut("o")
                    .disabled(!mayUseApp || store.isImporting)
                Button("Inspect Download…") { store.choosePackage() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(!mayUseApp || store.isImporting)
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    Task {
                        await updates.check()
                        let alert = NSAlert()
                        alert.messageText = updates.status
                        if let offer = updates.offer {
                            alert.informativeText = offer.notes
                            alert.addButton(withTitle: "Install Update")
                            alert.addButton(withTitle: "Later")
                            if alert.runModal() == .alertFirstButtonReturn { await updates.install() }
                        } else {
                            alert.runModal()
                        }
                    }
                }
                .disabled(!mayUseApp || updates.busy)
            }
            SectionCommands()
        }

        Settings {
            if mayUseApp {
                TabView {
                    Tab("General", systemImage: "gearshape") {
                        SettingsView().environment(store)
                    }
                    Tab("Updates", systemImage: "arrow.trianglehead.clockwise") {
                        AnatomyUpdatesView(updates: updates)
                    }
                    Tab("Support", systemImage: "heart") {
                        SupportTipsView()
                    }
                    Tab("Terms of Use", systemImage: "doc.text") {
                        TermsOfUseView()
                    }
                }
            } else {
                TermsOfUseView(onAccept: { acceptedTermsRevision = TermsAcceptance.revision })
            }
        }
    }
}

/// The Go menu: every section of the selected application, with the shortcut that reaches it.
///
/// The menu is where the keyboard model becomes discoverable. Nine of the eleven destinations
/// carry a number; the other two are reached from here and by ⌥⌘↓, because inventing a tenth and
/// eleventh digit shortcut would be worse than admitting there are only nine.
struct SectionCommands: Commands {
    @FocusedValue(\.sectionNavigator) private var navigator

    var body: some Commands {
        CommandMenu("Go") {
            ForEach(InspectionSection.wholeApplication, id: \.self) { item in
                button(item)
            }
            Divider()
            ForEach(SectionGroup.allCases, id: \.self) { group in
                Section(group.rawValue) {
                    ForEach(group.sections, id: \.self) { button($0) }
                }
            }
            Divider()
            Button("Next Section") { move(1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(navigator?.stepped(by: 1) == nil)
            Button("Previous Section") { move(-1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(navigator?.stepped(by: -1) == nil)
        }
    }

    @ViewBuilder
    private func button(_ item: InspectionSection) -> some View {
        let action = Button(item.rawValue) { navigator?.select(item) }
            .disabled(navigator == nil)
        if let shortcut = item.shortcut {
            action.keyboardShortcut(KeyEquivalent(shortcut), modifiers: .command)
        } else {
            action
        }
    }

    private func move(_ delta: Int) {
        guard let navigator, let next = navigator.stepped(by: delta) else { return }
        navigator.select(next)
    }
}
