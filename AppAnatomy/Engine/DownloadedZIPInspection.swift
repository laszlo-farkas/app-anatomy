import Foundation
import CryptoKit
import Darwin

/// A verified private ZIP staging lifetime with the original archive member
/// identity separate from each nested application. No installed-app lookup,
/// mounting, launch, installer execution or external request. Consumers must
/// not use staged paths after the visit returns.
extension ArchiveZIPPayload {
    struct DownloadedApp: Sendable {
        let memberPath: String
        let anatomy: ApplicationAnatomy
        var signature: CodeSignatureAnatomy? = nil
        var signatureFailure: String? = nil
        var report: AnatomyReport? = nil
        var entitlements: EntitlementsInspection? = nil
        var privacy: PrivacyInspection? = nil
        var bundle: BundleAnatomy? = nil
        var propertyList: BundlePropertyList? = nil

        var overview: ApplicationOverview {
            var builder = ApplicationOverviewBuilder(application: nil, downloadedIdentity: anatomy.application)
            builder.bundle = bundle
            builder.signature = signature
            builder.privacy = privacy
            builder.entitlements = entitlements
            return builder.build()
        }

        /// A detached snapshot safe to display after the private tree is
        /// gone. Archive member labels are not Finder paths and transient
        /// inode identities or actionable file URLs must not escape.
        func presentation() -> DownloadedApp {
            let base = anatomy.application.path
            func label(_ value: String) -> String {
                value.replacingOccurrences(of: base, with: memberPath)
            }
            let original = anatomy.application
            let identity = AnatomyApplicationIdentity(name: original.name,
                bundleIdentifier: original.bundleIdentifier, version: original.version,
                build: original.build, path: memberPath, bytes: original.bytes,
                signingIdentity: original.signingIdentity, teamIdentifier: original.teamIdentifier)
            let entities = anatomy.entities.map { old in
                var entity = old
                entity.url = nil
                entity.identity.filesystemObject = nil
                entity.identity.canonicalPath = old.identity.canonicalPath.map(label)
                entity.attributes = old.attributes.map { .init($0.name, label($0.value), from: $0.source) }
                return entity
            }
            let relationships = anatomy.relationships.map { old in
                var edge = old
                edge.evidence = old.evidence.map {
                    .init($0.kind, from: $0.source, detail: label($0.detail), value: $0.value.map(label),
                          strength: $0.strength, polarity: $0.polarity, origin: $0.origin)
                }
                return edge
            }
            let observations = anatomy.observations.map {
                AnatomyObservation($0.tone, title: $0.title, evidence: label($0.evidence),
                                   subjects: $0.subjects, source: $0.source)
            }
            let contributions = anatomy.contributions.map { old in
                var contribution = old
                contribution.issues = old.issues.map(label)
                return contribution
            }
            return .init(memberPath: memberPath, anatomy: .init(application: identity,
                entities: entities, relationships: relationships, observations: observations,
                contributions: contributions, createdAt: anatomy.createdAt),
                signature: signature.map { $0.archivePresentation(memberPath: memberPath) }, signatureFailure: signatureFailure.map(label),
                report: report.map { $0.archivePresentation(memberPath: memberPath) },
                entitlements: entitlements.map { $0.archivePresentation(memberPath: memberPath) },
                privacy: privacy.map { $0.archivePresentation(memberPath: memberPath) },
                bundle: bundle.map { $0.archivePresentation(memberPath: memberPath) },
                propertyList: propertyList.map { list in
                    var components = URLComponents()
                    components.scheme = "app-anatomy-archive"
                    let relative = list.url.flatMap { file in
                        file.path.hasPrefix(base + "/") ? String(file.path.dropFirst(base.count)) : nil
                    } ?? "/Info.plist"
                    components.path = "/" + memberPath + relative
                    return BundlePropertyList(nodes: list.nodes, url: components.url)
                })
        }
    }

    /// Take one bounded file snapshot and compare it to the exact container
    /// fingerprint the user reviewed. Never switch to a later file silently.
    static func reviewedZIP(at url: URL, sha256 expected: String) throws -> ArchiveZIPPayload {
        guard url.isFileURL, expected.count == 64 else { throw PackageInspection.Failure.unsupported }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw PackageInspection.Failure.notRegularFile }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size >= 0, before.st_size <= ArchiveZIPIndex.maximumArchiveBytes else {
            throw ArchiveZIPIndex.Rejection.archiveTooLarge
        }
        var data = Data()
        data.reserveCapacity(Int(before.st_size))
        var hash = SHA256()
        while data.count <= Int(before.st_size) {
            try Task.checkCancellation()
            let remaining = Int(before.st_size) - data.count
            let chunk = try handle.read(upToCount: min(64 * 1024, remaining + 1)) ?? Data()
            if chunk.isEmpty { break }
            data.append(chunk)
            hash.update(data: chunk)
        }
        guard data.count == Int(before.st_size), fstat(fd, &after) == 0,
              after.st_size == before.st_size, after.st_ino == before.st_ino,
              after.st_dev == before.st_dev, after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec,
              hash.finalize().map({ String(format: "%02x", $0) }).joined() == expected
        else { throw PackageInspection.Failure.changedDuringInspection }
        return try ArchiveZIPPayload(data)
    }

    func withDownloadedApplications<T: Sendable>(
        visit: @Sendable ([DownloadedApp]) async throws -> T
    ) async throws -> T {
        try await withStagedTreeAsync { stage in
            var candidates = Set<String>()
            for entry in stage.evidence.graph.entries {
                let parts = entry.metadata.path.split(separator: "/").map(String.init)
                guard parts.first?.lowercased() != "__macosx",
                      let index = parts.firstIndex(where: { $0.lowercased().hasSuffix(".app") })
                else { continue }
                candidates.insert(parts.prefix(index + 1).joined(separator: "/"))
            }
            guard candidates.count <= 64 else { throw ArchiveZIPPayload.Rejection.stagingLimit }
            var apps: [DownloadedApp] = []
            for path in candidates.sorted() {
                try Task.checkCancellation()
                let url = stage.root.appendingPathComponent(path, isDirectory: true)
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true,
                      MachODependencyResolver.contained(url, in: stage.root) else { continue }
                let result = try await ApplicationAnatomyEngine(url: url).inspectDownloadedSnapshot()
                apps.append(.init(memberPath: path, anatomy: result.anatomy, report: result.report, entitlements: result.entitlements, privacy: result.privacy, bundle: result.bundle, propertyList: result.propertyList))
            }
            return try await visit(apps)
        }
    }
}
