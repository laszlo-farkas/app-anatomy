import Foundation
import Observation

/// Drives the privacy inspection off the main actor, one result per selection.
///
/// The read is cheap next to a signature verification — a handful of plists and one entitlement
/// dictionary per component — but it still walks the bundle, so it runs detached and is
/// cancellable. Selecting another application supersedes the request: a result from the previous
/// one is discarded rather than published, which is what the generation stamp is for.
@MainActor
@Observable
final class PrivacySession {
    private(set) var inspection: PrivacyInspection?
    private(set) var failure: String?
    private(set) var isInspecting = false
    private var generation = UUID()

    /// What the published inspection was made from, so an identical request is not run twice.
    ///
    /// Two views now ask for this: the Overview, which needs it to answer "what can it reach",
    /// and the pane itself. Without this the second asker throws the first's result away and
    /// walks the whole bundle again — and the pane flashes empty while it does.
    private struct Request: Equatable {
        let url: URL
        let hasSignature: Bool
    }

    private var completed: Request?

    func inspect(_ url: URL, signature: CodeSignature?) async {
        let asked = Request(url: url, hasSignature: signature != nil)
        // A repeat of the request that produced what is already on screen answers itself.
        if completed == asked, inspection != nil { return }
        let request = UUID()
        generation = request
        inspection = nil
        completed = nil
        failure = nil
        isInspecting = true
        defer { if generation == request { isInspecting = false } }

        let worker = Task.detached(priority: .userInitiated) {
            try PrivacyInspector().inspect(at: url, signature: signature)
        }
        do {
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            guard generation == request else { return }
            inspection = result
            completed = asked
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, generation == request else { return }
            failure = error.localizedDescription
        }
    }
}
