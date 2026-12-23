import AppIntents
import Foundation
import Observation

@MainActor
private func navigate(_ destination: ShortcutNavigation.Destination, name: String? = nil) -> IntentDialog {
    guard let request = ShortcutNavigation(destination: destination, applicationName: name) else {
        return "Choose an application by name, not a file path."
    }
    guard AnatomyShortcutInbox.shared.submit(request,
        acceptedRevision: UserDefaults.standard.integer(forKey: TermsAcceptance.key)) else {
        return "Open App Anatomy and review its Terms of Use first."
    }
    switch destination {
    case .inspection: return "Continue in App Anatomy to inspect your application."
    case .privacy: return "Continue in App Anatomy to review privacy declarations."
    case .updateMonitor: return "Continue in App Anatomy to review the selected application's Update Monitor."
    case .download: return "Choose a download in App Anatomy. No application or installer will run."
    }
}

struct InspectInstalledApplicationIntent: AppIntent {
    static let title: LocalizedStringResource = "Inspect Application"
    static let description = IntentDescription("Open the local application inspector. Choose an application or enter its exact name.")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Application name")
    var applicationName: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: navigate(.inspection, name: applicationName))
    }
}

struct InspectDownloadIntent: AppIntent {
    static let title: LocalizedStringResource = "Inspect Download"
    static let description = IntentDescription("Choose a DMG, PKG or ZIP for local inspection without running it.")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: navigate(.download))
    }
}

struct ReviewPrivacyIntent: AppIntent {
    static let title: LocalizedStringResource = "Review Privacy Declarations"
    static let description = IntentDescription("Open the privacy inspector for a selected application, not a permission grant.")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Application name")
    var applicationName: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: navigate(.privacy, name: applicationName))
    }
}

struct ReviewUpdateMonitorIntent: AppIntent {
    static let title: LocalizedStringResource = "Review Update Monitor"
    static let description = IntentDescription("Open existing Update Monitor evidence. This does not enable monitoring or change permissions.")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Application name")
    var applicationName: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: navigate(.updateMonitor, name: applicationName))
    }
}

struct AnatomyAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: InspectInstalledApplicationIntent(),
                    phrases: ["Inspect an application with \(.applicationName)", "Inspect a Mac app with \(.applicationName)"],
                    shortTitle: "Inspect App", systemImageName: "magnifyingglass")
        AppShortcut(intent: InspectDownloadIntent(),
                    phrases: ["Inspect a download with \(.applicationName)"],
                    shortTitle: "Inspect Download", systemImageName: "shippingbox")
        AppShortcut(intent: ReviewPrivacyIntent(),
                    phrases: ["Review privacy with \(.applicationName)"],
                    shortTitle: "Review Privacy", systemImageName: "hand.raised")
        AppShortcut(intent: ReviewUpdateMonitorIntent(),
                    phrases: ["Review app changes with \(.applicationName)"],
                    shortTitle: "Update Monitor", systemImageName: "arrow.trianglehead.clockwise")
    }
}
