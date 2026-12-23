import Foundation

/// Selection-local state only. It never opens a URL, reads files, executes
/// anything or stores approval. A new review must originate from the
/// currently displayed exact report and is consumed at most once.
struct PackageInspectionPresentation: Sendable {
    enum ExternalAction: Sendable, Equatable { case virusTotal, installerTrust }
    struct Request: Sendable, Equatable {
        fileprivate let id: UUID
        let url: URL
    }
    struct Review: Sendable, Equatable {
        fileprivate let id: UUID
        let request: Request
        let action: ExternalAction
        let digest: String
    }

    private(set) var current: Request?
    private var published = false
    private var digest: String?
    private var kind: PackageInspection.Kind?
    private var pending: Review?

    mutating func begin(_ url: URL) -> Request {
        invalidate()
        let request = Request(id: UUID(), url: url.standardizedFileURL)
        current = request
        return request
    }

    func isCurrent(_ request: Request) -> Bool { current == request }

    mutating func invalidate() {
        current = nil
        published = false
        digest = nil
        kind = nil
        pending = nil
    }

    mutating func publish(_ report: PackageInspection, for request: Request) -> Bool {
        guard isCurrent(request), !published, report.url.standardizedFileURL == request.url,
              PackageInspection.Kind(url: request.url) == report.kind else { return false }
        published = true
        digest = report.virusTotalURL == nil ? nil : report.sha256
        kind = report.kind
        return true
    }

    func matches(_ report: PackageInspection, request: Request) -> Bool {
        isCurrent(request) && published && report.url.standardizedFileURL == request.url &&
        kind == report.kind && digest == report.sha256
    }

    mutating func prepare(_ action: ExternalAction, report: PackageInspection) -> Review? {
        guard let request = current, matches(report, request: request),
              let digest, report.virusTotalURL != nil,
              action != .installerTrust || kind == .pkg else { return nil }
        let review = Review(id: UUID(), request: request, action: action, digest: digest)
        pending = review
        return review
    }

    mutating func consume(_ review: Review, action: ExternalAction, report: PackageInspection) -> Bool {
        guard pending == review, review.action == action,
              matches(report, request: review.request), digest == review.digest else { return false }
        pending = nil
        return true
    }
}
