import Foundation

/// Narrow, in-memory static update evidence. Unlike exporting the entire
/// graph, this contains no current process, user-file, absolute path, raw
/// usage description, command line, network address, or permission decision.
/// A separate capture owner must obtain a fresh, locally validated report
/// and explicitly approved installed scope before using this projection.
/// No file writes, host polling, external requests or model inference.
struct UpdateMonitorEvidence: Equatable, Sendable {
    typealias Scope = BundleProvenanceHistory.Scope

    enum Section<Value: Hashable & Sendable>: Equatable, Sendable {
        case complete(Set<Value>)
        case partial
        case unavailable
    }

    struct Component: Hashable, Sendable, Codable {
        let path: String
        let kind: String
    }

    struct NestedCode: Hashable, Sendable, Codable {
        let path: String
        let kind: String
        let fingerprint: String
    }

    static func validNested(_ row: NestedCode) -> Bool {
        LaunchdDeclaration.validPath(row.path,absolute:false) &&
            BundleComponentType(rawValue:row.kind).map(UpdateMonitorNestedCode.eligible)==true &&
            validFingerprint(row.fingerprint)
    }

    struct PrivacyFact: Hashable, Sendable, Codable {
        let component: String
        let category: String
        let key: String
    }

    struct Job: Hashable, Sendable, Codable {
        let path: String
        let label: String
        let kind: String
        /// Only a relative bundled target is retained. An external program
        /// is not a host path to follow or store in an update record.
        let bundledProgram: String?
    }

    let scope: Scope
    let inspectedAt: Date
    let version: String?
    let build: String?
    let components: Section<Component>
    let declarations: Section<PrivacyFact>
    let signingCapabilities: Section<PrivacyFact>
    let launchd: Section<Job>
    /// This is a local cryptographic assessment, never notarization or
    /// revocation/trust. Identity failures are separate from accepted evidence.
    let localSignature: SignatureStatus
    var rootCodeFingerprint: String? = nil
    /// Catalogued capabilities of the selected root code only, not nested code/all architectures.
    var rootCapabilities: Section<PrivacyFact> = .unavailable
    var nestedCode: Section<NestedCode> = .unavailable
    /// Actual permissions and network observations deliberately excluded
    /// until a separate reviewed sampling policy is implemented.
    var actualPermissions: Section<String> { .unavailable }
    var observedNetworkEndpoints: Section<String> { .unavailable }

    enum Projection: Equatable, Sendable {
        case accepted(UpdateMonitorEvidence)
        case notApproved
        case mismatchedInspection
        case signingIdentityUnverified
    }

    static func project(approvedScope: Scope?, subject: BundleDownloadProvenance.Subject,
                        report: AnatomyReport, bundle: BundleAnatomy,
                        privacy: PrivacyInspection?, signature: CodeSignature?, rootCodeFingerprint: String? = nil,
                        rootCapabilities: Section<PrivacyFact> = .unavailable,
                        nestedCode: Section<NestedCode> = .unavailable) -> Projection {
        guard let approvedScope else { return .notApproved }
        let url = subject.url.standardizedFileURL
        guard !Task.isCancelled, subject.url.isFileURL, report.root.url.isFileURL, bundle.url.isFileURL,
              report.root.url.standardizedFileURL == url, bundle.url.standardizedFileURL == url,
              report.inspectedAt == subject.inspectionDate, bundle.inspectedAt == report.inspectedAt,
              report.inspectedAt.timeIntervalSinceReferenceDate.isFinite,
              report.metadata?.identifier == bundle.identity.bundleIdentifier,
              report.metadata?.version == bundle.identity.version,
              report.metadata?.build == bundle.identity.build else { return .mismatchedInspection }
        guard let signature, signature.inspectedAt >= subject.inspectionDate,
              signature.inspectedAt.timeIntervalSinceReferenceDate.isFinite,
              let scope = Scope.installed(subject: subject, declaredID: bundle.identity.bundleIdentifier,
                                          signature: signature),
              bundle.identity.signingIdentifier == signature.identifier,
              bundle.identity.teamIdentifier == signature.teamID
        else { return .signingIdentityUnverified }
        guard scope == approvedScope else { return .notApproved }
        guard rootCodeFingerprint.map(Self.validFingerprint) ?? true else {return .signingIdentityUnverified}
        if case .complete(let rows)=rootCapabilities {
            guard rows.count <= PrivacyCatalog.capabilities.count,
                  rows.allSatisfy(Self.validRootCapability) else {return .signingIdentityUnverified}
        }

        let componentRows = bundle.components.map { Component(path: $0.id, kind: $0.type.rawValue) }
        let completeComponents = !bundle.componentInventoryPartial && bundle.health == .complete &&
            report.issues.isEmpty && bundle.issues.isEmpty
        if case .complete(let rows)=nestedCode {
            let expected=Set(bundle.components.filter{UpdateMonitorNestedCode.eligible($0.type)}.map{Component(path:$0.id,kind:$0.type.rawValue)})
            guard completeComponents,rows.count<=UpdateMonitorNestedCode.maximum,
                  rows.allSatisfy(Self.validNested),Set(rows.map(\.path)).count==rows.count,
                  Set(rows.map{Component(path:$0.path,kind:$0.kind)})==expected else{return .mismatchedInspection}
        }
        let components = bounded(componentRows, complete: completeComponents, maximum: 600) {
            path($0.path) && text($0.kind, limit: 128)
        }

        let jobs = bundle.launchd.jobs.map { job -> Job in
            let program: String?
            if case .bundleRelative(let value) = job.declaration.target { program = value }
            else { program = nil }
            return .init(path: job.relativePath, label: job.declaration.label,
                         kind: job.type.rawValue, bundledProgram: program)
        }
        let launchd = bounded(jobs, complete: !bundle.launchd.partial && report.issues.isEmpty, maximum: 128) {
            path($0.path) && text($0.label, limit: 512) && text($0.kind, limit: 128) &&
            ($0.bundledProgram.map { path($0) } ?? true)
        }

        var declarations: Section<PrivacyFact> = .unavailable
        let capabilities: Section<PrivacyFact> = .unavailable
        if let privacy, privacy.url.isFileURL, privacy.url.standardizedFileURL == url,
           privacy.bundleIdentifier == bundle.identity.bundleIdentifier,
           privacy.version == bundle.identity.version, privacy.inspectedAt >= subject.inspectionDate,
           privacy.inspectedAt.timeIntervalSinceReferenceDate.isFinite {
            let expectedBundles = Set(bundle.components.filter { $0.type.isBundle }.map(\.id)).union(["."])
            let inspectedBundles = Set(privacy.components.map(\.path))
            let complete = completeComponents && expectedBundles.isSubset(of: inspectedBundles) &&
                privacy.declarationInventoryComplete && !privacy.truncated && privacy.issues.isEmpty &&
                privacy.categories.count == PrivacyCategory.allCases.count &&
                Set(privacy.categories.map(\.category)) == Set(PrivacyCategory.allCases)
            declarations = bounded(privacy.declarations.map {
                PrivacyFact(component: $0.component, category: $0.category.rawValue, key: $0.key)
            }, complete: complete, maximum: 4_096, valid: validPrivacyFact)
            // PrivacyInspector scans nested signatures on a budget and may
            // omit a capability when code could not be inspected. Do not
            // treat its empty or partial capability list as complete here.
            // A separately verified exhaustive capability scan is required.
        }
        return .accepted(.init(scope: scope, inspectedAt: subject.inspectionDate,
            version: boundedVersion(bundle.identity.version), build: boundedVersion(bundle.identity.build),
            components: components, declarations: declarations, signingCapabilities: capabilities,
            launchd: launchd, localSignature: .valid, rootCodeFingerprint: rootCodeFingerprint, rootCapabilities:rootCapabilities,nestedCode:nestedCode))
    }

    static func validRootCapability(_ row: PrivacyFact) -> Bool {
        row.component == "." && PrivacyCatalog.capability(for:row.key)?.category.rawValue == row.category
    }

    static func validFingerprint(_ value: String)->Bool {
        value.utf8.count==64 && value.utf8.allSatisfy{(48...57).contains($0)||(97...102).contains($0)}
    }

    private static func text(_ value: String, limit: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= limit &&
        !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
    private static func path(_ value: String) -> Bool {
        LaunchdDeclaration.validPath(value, absolute: false)
    }
    private static func validPrivacyFact(_ row: PrivacyFact) -> Bool {
        (row.component == "." || path(row.component)) &&
        text(row.category, limit: 128) && text(row.key, limit: 512)
    }
    private static func boundedVersion(_ value: String?) -> String? {
        value.flatMap { text($0, limit: 128) ? $0 : nil }
    }
    private static func bounded<T: Hashable & Sendable>(_ values: [T], complete: Bool,
                                                         maximum: Int, valid: (T) -> Bool) -> Section<T> {
        guard complete, values.count <= maximum, values.allSatisfy(valid) else { return .partial }
        return .complete(Set(values))
    }

    enum Difference<Value: Hashable & Sendable>: Equatable, Sendable {
        case compared(added: Set<Value>, removed: Set<Value>)
        /// No absence or change inferred across a gap in either scan.
        case notComparable
    }
    enum NestedChange: Equatable, Sendable {
        case notComparable
        /// Changed only at matching relative paths; additions and
        /// removals refer to independently validated candidate locations.
        case compared(added:Set<String>,removed:Set<String>,changed:Set<String>)
    }
    enum CodeFingerprintChange: Equatable, Sendable {case notComparable,unchanged,changed}
    struct Change: Equatable, Sendable {
        let previousVersion: String?
        let currentVersion: String?
        let previousBuild: String?
        let currentBuild: String?
        var versionChanged: Bool { previousVersion != nil && currentVersion != nil && previousVersion != currentVersion }
        var buildChanged: Bool { previousBuild != nil && currentBuild != nil && previousBuild != currentBuild }
        let components: Difference<Component>
        let declarations: Difference<PrivacyFact>
        let launchd: Difference<Job>
        let localSignature: SignatureStatus
        let rootCodeFingerprint: CodeFingerprintChange
        let rootCapabilities: Difference<PrivacyFact>
        var nestedCode: NestedChange = .notComparable
        var actualPermissions: Difference<String> { .notComparable }
        var observedNetworkEndpoints: Difference<String> { .notComparable }
        var signingCapabilities: Difference<PrivacyFact> { .notComparable }
    }

    /// Keep a stale/other-subject/nonchronological result out of the report.
    /// No requirement that the displayed version changed: structural changes
    /// at the same version are meaningful too. No inference about causation.
    static func compare(_ before: Self, _ after: Self) -> Change? {
        guard before.scope == after.scope, before.inspectedAt < after.inspectedAt,
              before.inspectedAt.timeIntervalSinceReferenceDate.isFinite,
              after.inspectedAt.timeIntervalSinceReferenceDate.isFinite else { return nil }
        let fingerprint:CodeFingerprintChange
        if let old=before.rootCodeFingerprint,let new=after.rootCodeFingerprint,
           validFingerprint(old),validFingerprint(new) {fingerprint=old==new ? .unchanged:.changed}
        else {fingerprint = .notComparable}
        return .init(previousVersion: before.version, currentVersion: after.version,
                     previousBuild: before.build, currentBuild: after.build,
                     components: difference(before.components, after.components),
                     declarations: difference(before.declarations, after.declarations),
                     launchd: difference(before.launchd, after.launchd), localSignature: after.localSignature,rootCodeFingerprint:fingerprint,
                     rootCapabilities:difference(before.rootCapabilities,after.rootCapabilities),
                     nestedCode:nestedDifference(before.nestedCode,after.nestedCode))
    }

    private static func nestedDifference(_ before:Section<NestedCode>,_ after:Section<NestedCode>)->NestedChange {
        guard case .complete(let old)=before,case .complete(let new)=after,
              old.allSatisfy(validNested),new.allSatisfy(validNested),
              Set(old.map(\.path)).count==old.count,Set(new.map(\.path)).count==new.count else{return .notComparable}
        let a=Dictionary(uniqueKeysWithValues:old.map{($0.path,$0)}),b=Dictionary(uniqueKeysWithValues:new.map{($0.path,$0)})
        let shared=Set(a.keys).intersection(b.keys)
        let changed=Set(shared.filter{a[$0]?.fingerprint != b[$0]?.fingerprint})
        return .compared(added:Set(b.keys).subtracting(a.keys),removed:Set(a.keys).subtracting(b.keys),changed:changed)
    }

    private static func difference<T>(_ before: Section<T>, _ after: Section<T>) -> Difference<T> {
        guard case .complete(let old) = before, case .complete(let new) = after else { return .notComparable }
        return .compared(added: new.subtracting(old), removed: old.subtracting(new))
    }
}
