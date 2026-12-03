import Foundation

/// Bump the revision whenever users must agree to revised terms.
enum TermsAcceptance {
    static let key = "acceptedTermsRevision"
    static let revision = 1

    static func permitsUse(acceptedRevision: Int) -> Bool {
        acceptedRevision == revision
    }
}
