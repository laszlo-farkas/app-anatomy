import Foundation
import Observation

/// Drives the deep signature analysis in stages, so the window never waits on the slow half.
///
/// The order is the order a reader needs it in. What the signature says arrives first and is
/// shown immediately; the nested components — every framework and helper verified on its own —
/// follow, because on a large application that is seconds of hashing and nobody should look at
/// an empty pane while it runs.
///
/// Both stages run off the main actor and both are cancellable. Selecting another application
/// supersedes the request: a result from the previous one is discarded rather than published,
/// which is what the generation stamp is for. The system's verification calls are synchronous
/// and cannot be stopped mid-call, so cancellation drops their result rather than interrupting
/// them.
@MainActor
@Observable
final class SignatureSession {
    private(set) var anatomy: CodeSignatureAnatomy?
    private(set) var failure: String?
    private(set) var isAnalysing = false
    private(set) var isCheckingNestedCode = false
    /// Whether what is on screen came from the cache rather than from a fresh check.
    private(set) var isCached = false
    /// The sightings of this application recorded on this Mac, oldest first.
    private(set) var history: [SigningHistoryEntry] = []
    private(set) var isCheckingGatekeeper = false
    private(set) var isCheckingOnlineTrust = false
    private var generation = UUID()
    private let historyStore: SigningHistoryStore

    init(historyStore: SigningHistoryStore = .shared) {
        self.historyStore = historyStore
    }

    /// Analyses one file or bundle, then verifies what it carries inside it.
    func inspect(_ url: URL, refresh: Bool = false) async {
        let request = UUID()
        generation = request
        anatomy = nil
        failure = nil
        history = []
        isCached = false
        isAnalysing = true
        defer { if generation == request { isAnalysing = false } }

        if refresh { await CodeSignatureCache.shared.remove(url) }
        if let cached = await CodeSignatureCache.shared.report(at: url) {
            guard generation == request, !Task.isCancelled else { return }
            anatomy = cached
            isCached = true
            history = historyStore.record(cached)
            // A cached report already includes its nested components.
            return
        }

        let analyzer = CodeSignatureAnalyzer()
        let worker = Task.detached(priority: .userInitiated) { try analyzer.analyze(at: url) }
        let report: CodeSignatureAnatomy
        do {
            report = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
        } catch is CancellationError {
            return
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            failure = error.localizedDescription
            return
        }
        guard generation == request else { return }
        anatomy = report
        // One sighting of one build. A Team ID that changes between two of them is the reason
        // this is kept at all, and it is only ever an observation.
        history = historyStore.record(report)
        isAnalysing = false

        await checkNestedCode(of: url, in: report, analyzer: analyzer, request: request)
    }

    /// The second stage: every component the bundle ships, checked separately.
    private func checkNestedCode(of url: URL, in report: CodeSignatureAnatomy,
                                 analyzer: CodeSignatureAnalyzer, request: UUID) async {
        isCheckingNestedCode = true
        defer { if generation == request { isCheckingNestedCode = false } }
        let team = report.teamIdentifier
        let worker = Task.detached(priority: .utility) {
            let nested = try analyzer.nestedCode(of: url, teamIdentifier: team)
            return analyzer.merging(report, nested: nested.components, nonCode: nested.nonCode, issue: nested.issue)
        }
        do {
            let merged = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            guard generation == request else { return }
            anatomy = merged
            await CodeSignatureCache.shared.insert(merged, at: url)
        } catch is CancellationError {
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            // The application's own result stands; only the nested pass failed.
            anatomy = report.with(nestedCode: [], issue: error.localizedDescription,
                                  observations: report.observations)
        }
    }
}

extension SignatureSession {
    /// Asks what Gatekeeper would say. Explicit, because it runs a tool rather than an API.
    func checkGatekeeper() async {
        guard let current = anatomy, !isCheckingGatekeeper else { return }
        isCheckingGatekeeper = true
        defer { isCheckingGatekeeper = false }
        let url = current.url
        let worker = Task.detached(priority: .userInitiated) { GatekeeperAssessment.assess(at: url) }
        let assessment = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, anatomy?.url == url else { return }
        anatomy = anatomy?.with(gatekeeper: assessment)
    }

    /// Asks the issuing authority whether the certificate is still good.
    ///
    /// The only network access in the application, and never automatic: an inspector that
    /// quietly phoned a certificate authority for every app somebody looked at would be
    /// telling that authority what they were looking at.
    func checkOnlineTrust() async {
        guard let current = anatomy, !isCheckingOnlineTrust else { return }
        isCheckingOnlineTrust = true
        defer { isCheckingOnlineTrust = false }
        let url = current.url
        let worker = Task.detached(priority: .userInitiated) { OnlineTrustCheck.evaluate(at: url) }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, anatomy?.url == url else { return }
        anatomy = anatomy?.with(onlineTrust: result)
    }

    /// Analyses another build so the two signatures can be put side by side.
    func comparison(with other: URL) async throws -> SignatureComparison {
        guard let current = anatomy else { throw CocoaError(.fileReadUnknown) }
        let analyzer = CodeSignatureAnalyzer()
        let worker = Task.detached(priority: .userInitiated) { () -> CodeSignatureAnatomy in
            let report = try analyzer.analyze(at: other)
            let nested = try analyzer.nestedCode(of: other, teamIdentifier: report.teamIdentifier)
            return analyzer.merging(report, nested: nested.components, nonCode: nested.nonCode, issue: nested.issue)
        }
        let right = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        return SignatureComparison.compare(current, right,
                                           leftName: describe(current), rightName: describe(right))
    }

    private func describe(_ anatomy: CodeSignatureAnatomy) -> String {
        anatomy.bundleVersion.map { "\(anatomy.name) \($0)" } ?? anatomy.name
    }
}
