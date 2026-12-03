import Foundation
import Observation

/// Drives the entitlement inspection off the main actor, one result per selection.
///
/// Reading one component's entitlements is fast — a single call into Security.framework, with no
/// verification behind it — but an application that ships forty frameworks, services and
/// extensions is forty of them plus the walk that finds them. So the work runs detached and is
/// cancellable, and selecting another application supersedes the request: a result from the
/// previous one is discarded rather than published, which is what the generation stamp is for.
@MainActor
@Observable
final class EntitlementsSession {
    private(set) var inspection: EntitlementsInspection?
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
            try EntitlementsAnalyzer().inspect(at: url, signature: signature)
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
