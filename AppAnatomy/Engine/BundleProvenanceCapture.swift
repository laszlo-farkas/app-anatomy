import Darwin
import Foundation
import Security

/// Ephemeral evidence binding for an explicitly reviewed local observation.
/// Never writes history or opens a browser. The root must remain the same
/// directory, and local signed identity must be freshly verified without
/// network access. This detects ordinary replacement and stale selection,
/// not a hostile same-user process racing every filesystem operation.
enum BundleProvenanceCapture {
    struct RootIdentity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        let changedSeconds: Int
        let changedNanos: Int

        fileprivate init(_ value: stat) {
            device = value.st_dev; inode = value.st_ino; mode = value.st_mode
            changedSeconds = value.st_ctimespec.tv_sec
            changedNanos = value.st_ctimespec.tv_nsec
        }
    }

    struct Receipt: Equatable, Sendable {
        let subject: BundleDownloadProvenance.Subject
        let observation: BundleDownloadProvenance
        fileprivate let root: RootIdentity
    }

    struct SignedIdentity: Equatable, Sendable {
        let identifier: String
        let declaredIdentifier: String
        let team: String
    }

    struct ReviewedObservation: Equatable, Sendable {
        let scope: BundleProvenanceHistory.Scope
        let observation: BundleDownloadProvenance
        let observedAt: Date
    }

    /// The UI can keep this ephemeral receipt instead of just the display
    /// value. It is not serializable and cannot authorize a store write.
    static func read(subject: BundleDownloadProvenance.Subject) -> Receipt? {
        withRoot(subject) { fd, root in
            let observation = BundleDownloadProvenance.inspect(subject.url)
            guard stillCurrent(subject, fd, root) else { return nil }
            return Receipt(subject: subject, observation: observation, root: root)
        }
    }

    /// Capture only the exact reviewed receipt, with an independently
    /// inspected signed ID/team. No silent record on a selection or task.
    static func review(_ receipt: Receipt, currentSubject: BundleDownloadProvenance.Subject,
                       declaredID: String?, inspectedSignature: CodeSignature?,
                       explicitlyApproved: Bool, now: Date = Date(),
                       verify: (URL) -> SignedIdentity? = verifyLocalSignature) -> ReviewedObservation? {
        guard explicitlyApproved, !Task.isCancelled,
              receipt.subject == currentSubject,
              let scope = BundleProvenanceHistory.Scope.installed(subject: currentSubject,
                 declaredID: declaredID, signature: inspectedSignature),
              let declaredID, let team = inspectedSignature?.teamID,
              receipt.observation.sourceStatus != .unavailable,
              receipt.observation.quarantineStatus != .unavailable,
              now.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return withRoot(currentSubject) { fd, identity in
            guard identity == receipt.root,
                  let verified = verify(currentSubject.url),
                  !Task.isCancelled,
                  verified.identifier == declaredID,
                  verified.declaredIdentifier == declaredID,
                  verified.team == team,
                  stillCurrent(currentSubject, fd, identity) else { return nil }
            let observation = BundleDownloadProvenance.inspect(currentSubject.url)
            guard !Task.isCancelled, observation == receipt.observation,
                  stillCurrent(currentSubject, fd, identity) else { return nil }
            return ReviewedObservation(scope: scope, observation: observation, observedAt: now)
        }
    }

    /// The explicit recording entry point for the native UI. There is no
    /// persistent effect until the exact displayed receipt passes fresh offline
    /// verification. Cancellation before the store transaction is a refusal.
    static func save(_ receipt: Receipt, currentSubject: BundleDownloadProvenance.Subject,
                     declaredID: String?, inspectedSignature: CodeSignature?,
                     explicitlyApproved: Bool, store: BundleProvenanceHistoryStore,
                     now: Date = Date(),
                     verify: (URL) -> SignedIdentity? = verifyLocalSignature)
        throws -> BundleProvenanceHistory.RecordResult {
        guard explicitlyApproved else { return .notApproved }
        guard !Task.isCancelled,
              let reviewed = review(receipt, currentSubject: currentSubject,
                  declaredID: declaredID, inspectedSignature: inspectedSignature,
                  explicitlyApproved: true, now: now, verify: verify),
              !Task.isCancelled else { return .stale }
        return try store.record(scope: reviewed.scope, observation: reviewed.observation,
                                explicitlyApproved: true, observedAt: reviewed.observedAt)
    }

    private static func withRoot<T>(_ subject: BundleDownloadProvenance.Subject,
                                    _ body: (Int32, RootIdentity) -> T?) -> T? {
        guard subject.url.isFileURL, subject.url.pathExtension.lowercased() == "app",
              !Task.isCancelled else { return nil }
        let fd = open(subject.url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var state = stat()
        guard fstat(fd, &state) == 0, state.st_mode & S_IFMT == S_IFDIR else { return nil }
        let root = RootIdentity(state)
        guard stillCurrent(subject, fd, root) else { return nil }
        return body(fd, root)
    }

    private static func stillCurrent(_ subject: BundleDownloadProvenance.Subject,
                                     _ fd: Int32, _ root: RootIdentity) -> Bool {
        var descriptor = stat(), path = stat()
        return fstat(fd, &descriptor) == 0 && lstat(subject.url.path, &path) == 0 &&
            RootIdentity(descriptor) == root && RootIdentity(path) == root
    }

    /// Only cryptographic code/resource validation, offline. No Gatekeeper,
    /// notarization, certificate trust claim, executable launch, or network.
    static func verifyLocalSignature(_ url: URL) -> SignedIdentity? {
        guard !Task.isCancelled else { return nil }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url.standardizedFileURL as CFURL, [], &code) == errSecSuccess,
              let code else { return nil }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | SecCSFlags.noNetworkAccess.rawValue)
        guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess, !Task.isCancelled else { return nil }
        var dictionary: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dictionary) == errSecSuccess,
              let info = dictionary as? [String: Any],
              let rawFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value,
              rawFlags & SecCodeSignatureFlags.adhoc.rawValue == 0,
              let identifier = info[kSecCodeInfoIdentifier as String] as? String,
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
              let sealed = info[kSecCodeInfoPList as String] as? [String: Any],
              let declared = sealed["CFBundleIdentifier"] as? String,
              identifier == declared else { return nil }
        return SignedIdentity(identifier: identifier, declaredIdentifier: declared, team: team)
    }
}
