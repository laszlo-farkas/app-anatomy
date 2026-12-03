import Foundation

/// What an application occupies on this Mac: the bundle, and everything it left elsewhere.
///
/// The interesting number is not the size of the `.app`. An application of a few hundred
/// megabytes can hold several gigabytes of caches and application data, and that difference
/// is the point of the calculation. Sizes that could not be read are never counted as zero;
/// the total says it is a lower bound instead.
struct Footprint: Sendable {
    struct Slice: Identifiable, Sendable {
        let category: RelatedFile.Category
        let bytes: Int64
        let itemCount: Int
        /// Whether at least one item in this category has an unknown size.
        let isLowerBound: Bool

        var id: String { category.rawValue }
    }

    let applicationBytes: Int64?
    let relatedBytes: Int64?
    let slices: [Slice]
    /// True when something could not be measured, so every total here is a floor.
    let isLowerBound: Bool

    var totalBytes: Int64? {
        switch (applicationBytes, relatedBytes) {
        case let (application?, related?): application + related
        case let (application?, nil): application
        case let (nil, related?): related
        case (nil, nil): nil
        }
    }

    /// The share of the total one slice occupies, for a proportional bar. Zero when the
    /// total is unknown, so nothing is drawn from a number that does not exist.
    func fraction(of slice: Slice) -> Double {
        guard let total = totalBytes, total > 0 else { return 0 }
        return min(1, Double(slice.bytes) / Double(total))
    }

    static func measuring(application: RelatedFile?, related: [RelatedFile]) -> Footprint {
        let all = ([application].compactMap { $0 } + related)
        var slices: [Slice] = []
        for category in RelatedFile.Category.allCases {
            let items = all.filter { $0.category == category }
            guard !items.isEmpty else { continue }
            slices.append(Slice(category: category,
                                bytes: items.compactMap(\.bytes).reduce(0, +),
                                itemCount: items.count,
                                isLowerBound: items.contains { $0.bytes == nil }))
        }
        let relatedKnown = related.compactMap(\.bytes)
        return Footprint(
            applicationBytes: application?.bytes,
            relatedBytes: relatedKnown.isEmpty ? nil : relatedKnown.reduce(0, +),
            slices: slices.sorted { $0.bytes > $1.bytes },
            isLowerBound: all.contains { $0.bytes == nil }
        )
    }
}

/// Whether anything belonging to the application is running right now.
///
/// Asked before anything else, because a component that is running will recreate the files
/// it owns. `isKnown` is false when the process table could not be read at all, which is
/// reported as not knowing rather than as nothing running.
struct RunningState: Sendable {
    let isKnown: Bool
    let applicationProcessCount: Int
    /// Components running from outside the bundle: helpers, daemons and updaters.
    let runningComponents: [String]

    static let unknown = RunningState(isKnown: false, applicationProcessCount: 0, runningComponents: [])

    var isApplicationRunning: Bool { applicationProcessCount > 0 }
    var isAnythingRunning: Bool { isApplicationRunning || !runningComponents.isEmpty }

    /// A plain sentence, or `nil` when there is nothing to report.
    var summary: String? {
        guard isKnown else { return nil }
        switch (isApplicationRunning, runningComponents.count) {
        case (false, 0): return nil
        case (true, 0):
            return "\(applicationProcessCount) \(applicationProcessCount == 1 ? "process is" : "processes are") running from this application bundle."
        case (false, let components):
            return "\(components) related background \(components == 1 ? "component is" : "components are") running: \(runningComponents.joined(separator: ", "))."
        case (true, let components):
            return "\(applicationProcessCount) \(applicationProcessCount == 1 ? "process is" : "processes are") running from this bundle, and \(components) related background \(components == 1 ? "component" : "components") outside it: \(runningComponents.joined(separator: ", "))."
        }
    }
}

/// One application's uninstall anatomy: the bundle, what belongs to it elsewhere, what is
/// running, and what it all occupies.
///
/// This is an inspection result. Nothing in App Anatomy acts on it, and the deletion-safety
/// labels describe what removal *would* involve, for a person deciding by hand.
struct UninstallReport: Sendable {
    /// The application bundle itself, when it is still installed.
    let application: RelatedFile?
    let related: RelatedFileReport
    let running: RunningState
    let analyzedAt: Date

    var footprint: Footprint { .measuring(application: application, related: related.files) }

    /// Everything found, the bundle included.
    var files: [RelatedFile] { [application].compactMap { $0 } + related.files }

    var backgroundComponents: [RelatedFile] { related.backgroundComponents }
    var storedData: [RelatedFile] { related.storedData }
    var sharedComponents: [RelatedFile] { files.filter(\.isShared) }

    var isIncompleteWithoutPermission: Bool { related.isIncompleteWithoutPermission }
    var deniedLocations: [URL] { related.deniedLocations }
    var issues: [String] { related.issues }
    var scannedAt: Date { related.scannedAt }

    func count(in category: RelatedFile.Category) -> Int { files.count { $0.category == category } }

    func count(of confidence: RelatedFile.Confidence) -> Int { files.count { $0.confidence == confidence } }

    var populatedCategories: [RelatedFile.Category] {
        RelatedFile.Category.allCases.filter { count(in: $0) > 0 }
    }
}
