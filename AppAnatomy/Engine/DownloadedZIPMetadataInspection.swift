import Foundation
import Darwin

/// A second, independently checked reconstruction for original Apple ZIP
/// metadata. Never treats extraction failure as invalid original code.
/// ditto restores AppleDouble data in a restricted private directory only;
/// the normal data and link tree must agree exactly with our verified ZIP.
enum DownloadedZIPMetadataInspection {
    enum Failure: Error, Equatable { case mismatch, unsupportedMode }
    static func inspect(_ original: URL, expectedSHA256: String) async throws -> [ArchiveZIPPayload.DownloadedApp] {
        let fm = FileManager.default
        let box = URL(fileURLWithPath: "/private/tmp/AppAnatomy-zip-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: box, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let result: Result<[ArchiveZIPPayload.DownloadedApp], Error>
        do {
            let image = box.appendingPathComponent("reviewed.zip")
            let work = box.appendingPathComponent("work", isDirectory: true)
            try ReviewedContainerSnapshot.copy(original, expectedSHA256: expectedSHA256, to: image, limit: Int64(ArchiveZIPIndex.maximumArchiveBytes))
            let zip = try ArchiveZIPPayload.reviewedZIP(at: image, sha256: expectedSHA256)
            let verified = try zip.verifiedPlan()
            let modes = Dictionary(uniqueKeysWithValues: zip.index.members.map { ($0.metadata.path, $0.unixMode) })
            let receipts = Dictionary(uniqueKeysWithValues: verified.receipts.map { ($0.path, $0) })
            let links = Dictionary(uniqueKeysWithValues: verified.graph.links.map { ($0.path, $0.rawTarget) })
            var candidates = Set<String>()
            for entry in verified.graph.entries {
                let parts = entry.metadata.path.split(separator: "/").map(String.init)
                guard parts.first?.lowercased() != "__macosx",
                      let index = parts.firstIndex(where: { $0.lowercased().hasSuffix(".app") })
                else { continue }
                if let mode = modes[entry.metadata.path] ?? nil, mode & 0o7000 != 0 { throw Failure.unsupportedMode }
                candidates.insert(parts.prefix(index + 1).joined(separator: "/"))
            }
            guard candidates.count <= 64 else { throw ArchiveZIPPayload.Rejection.stagingLimit }
            try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try DownloadedPKGInspection.expand(image: image, work: work,
                profile: DownloadedPKGInspection.profile(box: box, work: work), zip: true)
            let expanded = work.appendingPathComponent("expanded")
            var apps: [ArchiveZIPPayload.DownloadedApp] = []
            for path in candidates.sorted() {
                try Task.checkCancellation()
                let app = expanded.appendingPathComponent(path)
                guard MachODependencyResolver.contained(app, in: expanded) else { throw Failure.mismatch }
                try validateMaterializedBundle(app: app, memberPath: path, extractedRoot: expanded,
                                               expected: verified.graph.entries, receipts: receipts, modes: modes, links: links)
                let snapshot = try await ApplicationAnatomyEngine(url: app).inspectDownloadedSnapshot(expandedMetadata: true)
                apps.append(ArchiveZIPPayload.DownloadedApp(memberPath: path, anatomy: snapshot.anatomy, signature: snapshot.signature, signatureFailure: snapshot.signatureFailure, report: snapshot.report, entitlements: snapshot.entitlements, privacy: snapshot.privacy, bundle: snapshot.bundle, propertyList: snapshot.propertyList).presentation())
            }
            try Task.checkCancellation()
            result = .success(apps)
        } catch { result = .failure(error) }
        try fm.removeItem(at: box)
        return try result.get()
    }
    static func validateMaterializedBundle(app: URL, memberPath path: String, extractedRoot expanded: URL,
        expected entries: [ArchiveContainedLinkPolicy.Entry],
        receipts: [String: ArchiveZIPPayload.Receipt], modes: [String: UInt16?], links: [String: String]) throws {
        let actual = try ContainedBundleTreeValidator.plan(at: app)
        let expected = entries.filter { $0.metadata.path == path || $0.metadata.path.hasPrefix(path + "/") }
        let byPath = Dictionary(uniqueKeysWithValues: expected.map { ($0.metadata.path, $0) })
        let outer = path.split(separator: "/").dropLast().joined(separator: "/")
        func full(_ member: String) -> String { outer.isEmpty ? member : outer + "/" + member }
        let expectedFiles = Set(expected.filter { $0.metadata.kind != .directory }.map { $0.metadata.path })
        let actualFiles = Set(actual.entries.filter { $0.metadata.kind != .directory }.map { full($0.metadata.path) })
        guard expectedFiles == actualFiles else { throw Failure.mismatch }
        var allowedDirectories: Set<String> = [path]
        for entry in expected {
            let parts = entry.metadata.path.split(separator: "/")
            let count = entry.metadata.kind == .directory ? parts.count : parts.count - 1
            if count > 0 {
                for i in 1...count { allowedDirectories.insert(parts.prefix(i).joined(separator: "/")) }
            }
        }
        for entry in actual.entries {
            try Task.checkCancellation()
            let member = full(entry.metadata.path)
            let url = expanded.appendingPathComponent(member)
            if entry.metadata.kind == .directory {
                var st = stat()
                guard allowedDirectories.contains(member), lstat(url.path, &st) == 0,
                      st.st_mode & 0o7000 == 0 else { throw Failure.mismatch }
                continue
            }
            guard let prior = byPath[member], prior.metadata.kind == entry.metadata.kind,
                  prior.metadata.expandedBytes == entry.metadata.expandedBytes else { throw Failure.mismatch }
            if entry.metadata.kind == .symbolicLink {
                guard entry.target == links[member] else { throw Failure.mismatch }
            } else {
                guard let receipt = receipts[member],
                      try BundleContentHash.file(at: url).hex == receipt.sha256 else { throw Failure.mismatch }
                var st = stat()
                guard lstat(url.path, &st) == 0, UInt16(st.st_mode) & 0o7000 == 0 else { throw Failure.unsupportedMode }
                if let mode = modes[member] ?? nil {
                    guard UInt16(st.st_mode) & 0o111 == mode & 0o111 else { throw Failure.unsupportedMode }
                }
            }
        }
    }

}
