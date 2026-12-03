import Foundation
import Observation

@MainActor
@Observable
final class InspectionSession {
    var report: AnatomyReport?
    var signature: CodeSignature?
    var failure: String?
    var securityFailure: String?
    var isLoading = false
    var isCheckingSecurity = false
    var isCached = false
    private var generation = UUID()

    func inspect(_ url: URL, refresh: Bool) async {
        let request = UUID()
        generation = request
        report = nil; signature = nil; failure = nil; securityFailure = nil
        isLoading = true; isCheckingSecurity = true; isCached = false
        async let anatomy: Void = loadAnatomy(url, refresh: refresh, request: request)
        async let security: Void = loadSecurity(url, request: request)
        _ = await (anatomy, security)
    }

    private func loadAnatomy(_ url: URL, refresh: Bool, request: UUID) async {
        defer { if generation == request { isLoading = false } }
        if refresh { await InspectionCache.shared.remove(url) }
        if let cached = await InspectionCache.shared.report(at: url) {
            guard !Task.isCancelled, generation == request else { return }
            report = cached; isCached = true
            return
        }
        let worker = Task.detached(priority: .userInitiated) { try AnatomyEngine().inspect(at: url) }
        do {
            let value = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            guard generation == request else { return }
            report = value
            await InspectionCache.shared.insert(value, at: url)
        } catch is CancellationError {} catch {
            guard !Task.isCancelled, generation == request else { return }
            failure = error.localizedDescription
        }
    }

    private func loadSecurity(_ url: URL, request: UUID) async {
        defer { if generation == request { isCheckingSecurity = false } }
        let worker = Task.detached(priority: .utility) { try SecurityInspector().inspect(at: url) }
        do {
            let value = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            guard generation == request else { return }
            signature = value
        } catch is CancellationError {} catch {
            guard !Task.isCancelled, generation == request else { return }
            securityFailure = error.localizedDescription
        }
    }
}
