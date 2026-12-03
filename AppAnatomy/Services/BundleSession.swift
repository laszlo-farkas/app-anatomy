import Foundation
import Observation

/// The bundle analysis, kept for the view that is showing it.
///
/// The analysis is derived work: the file scan has already happened and lives in
/// `InspectionSession`. This turns that scan into an explained application, and does it off the
/// main actor so a bundle with six hundred components does not stall the window.
///
/// It runs twice in the ordinary case, and that is deliberate. The first run starts the moment
/// the file scan lands, so the structure is on screen immediately; the second follows when the
/// code signature arrives, because the identifier comparison cannot be made without it. The
/// second run re-reads nothing expensive — the Mach-O parses are already cached — and a reader
/// who never looks at the signature never waits for it.
@MainActor
@Observable
final class BundleSession {
    private(set) var anatomy: BundleAnatomy?
    private(set) var isAnalyzing = false
    /// The raw Info.plist, read only when somebody asks to see it.
    private(set) var propertyList: BundlePropertyList?
    private(set) var propertyListIssue: String?
    private(set) var isReadingPropertyList = false

    /// Which binaries in this application load which others.
    ///
    /// Loaded only when somebody opens the component explorer and asks. Walking every Mach-O in
    /// a large application costs real work, and the answer is useless to a reader who never
    /// selects a component — so it is never part of the analysis everyone pays for.
    private(set) var dependencies: MachOBundleAnalysis?
    private(set) var isLoadingDependencies = false
    private(set) var dependencyIssue: String?

    private var generation = UUID()

    func analyze(report: AnatomyReport, signature: CodeSignature?) async {
        let request = UUID()
        generation = request
        isAnalyzing = true
        defer { if generation == request { isAnalyzing = false } }

        let worker = Task.detached(priority: .userInitiated) {
            await BundleAnalyzer().analyze(report: report, signature: signature)
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, generation == request else { return }
        anatomy = result
    }

    func reset() {
        generation = UUID()
        anatomy = nil
        propertyList = nil
        propertyListIssue = nil
        dependencies = nil
        dependencyIssue = nil
    }

    /// Reads the load commands of every binary in the bundle, once per application.
    ///
    /// This is what turns "what does this load" into "who loads this": a framework's own
    /// dependency list cannot answer whether anything in the application actually uses it.
    func loadDependencies(entry: URL, components: [AnatomyNode]) async {
        guard dependencies == nil, !isLoadingDependencies else { return }
        isLoadingDependencies = true
        defer { isLoadingDependencies = false }
        let worker = Task.detached(priority: .utility) {
            Result { try MachOBundleAnalyzer().analyze(entry: entry, components: components) }
        }
        let outcome = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled else { return }
        switch outcome {
        case let .success(analysis): dependencies = analysis; dependencyIssue = nil
        case let .failure(error): dependencyIssue = error.localizedDescription
        }
    }

    /// Reads the Info.plist in full. Separate from the analysis because most readers never
    /// open the raw view, and the tree it builds is larger than the summary that replaces it.
    func readPropertyList(at url: URL) async {
        guard propertyList == nil, !isReadingPropertyList else { return }
        isReadingPropertyList = true
        defer { isReadingPropertyList = false }
        let worker = Task.detached(priority: .userInitiated) {
            Result { try BundlePropertyList.read(at: url) }
        }
        let outcome = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        switch outcome {
        case let .success(list): propertyList = list; propertyListIssue = nil
        case let .failure(error): propertyListIssue = error.localizedDescription
        }
    }
}
