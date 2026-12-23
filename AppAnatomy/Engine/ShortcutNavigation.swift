import Foundation
import Observation

/// Native system shortcut routing is deliberately navigation-only. No intent
/// launches an inspected application, changes monitoring, or exports evidence.
struct ShortcutNavigation: Equatable, Sendable {
    enum Destination: Equatable, Sendable {
        case inspection, privacy, updateMonitor, download
    }
    let destination: Destination
    let applicationName: String?

    init?(destination: Destination, applicationName: String? = nil) {
        if let name = applicationName {
            let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard destination != .download, !text.isEmpty,
                  text.utf8.count <= 256, !text.contains("/"), !text.contains("\\"),
                  !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { return nil }
            self.applicationName = text
        } else {
            self.applicationName = nil
        }
        self.destination = destination
    }

    var section: InspectionSection {
        switch destination {
        case .inspection, .download: .summary
        case .privacy: .privacy
        case .updateMonitor: .overview
        }
    }

    /// Never pick the first fuzzy match or resolve an arbitrary supplied path.
    /// The caller passes only applications already discovered by the normal UI.
    func uniqueApplication(in applications: [InstalledApplication]) -> InstalledApplication? {
        guard let name = applicationName else { return nil }
        let matches = applications.filter { app in
            [app.name, app.fileName, app.url.deletingPathExtension().lastPathComponent,
             app.bundleIdentifier].compactMap { $0 }.contains {
                $0.compare(name, options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) == .orderedSame
            }
        }
        return matches.count == 1 ? matches.first : nil
    }
}

/// An in-process one-use navigation mailbox. It is not persisted, and pending
/// requests are overwritten by the latest explicit intent rather than queued.
@MainActor
@Observable
final class AnatomyShortcutInbox {
    static let shared = AnatomyShortcutInbox()
    struct Pending: Identifiable {
        let id = UUID()
        let request: ShortcutNavigation
    }
    private(set) var pending: Pending?

    func submit(_ request: ShortcutNavigation, acceptedRevision: Int) -> Bool {
        guard TermsAcceptance.permitsUse(acceptedRevision: acceptedRevision) else {
            pending = nil
            return false
        }
        pending = Pending(request: request)
        return true
    }

    func take(id: UUID, acceptedRevision: Int) -> ShortcutNavigation? {
        guard pending?.id == id else { return nil }
        defer { pending = nil }
        guard TermsAcceptance.permitsUse(acceptedRevision: acceptedRevision) else { return nil }
        return pending?.request
    }
}

