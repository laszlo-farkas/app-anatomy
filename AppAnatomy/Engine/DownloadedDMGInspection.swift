import Foundation
import Darwin

/// Read-only, no-browse disk-image inspection of an exact reviewed copy.
/// Never launches contained code, accepts a license, asks for a password,
/// or reads installed-app state. The mount is removed before returning.
enum DownloadedDMGInspection {
    enum Failure: Error, Equatable { case invalidImage, unsupportedImage, invalidMount, cleanupUnverified }

    private static func plist(_ bytes: Data) throws -> [String: Any] {
        guard let dict = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any]
        else { throw Failure.invalidImage }
        return dict
    }

    /// Only the exact private image can be detached, including a partial
    /// attach whose subprocess failed before emitting its result.
    static func ownedDevices(in info: Data, image: URL) throws -> [String] {
        guard let rows = try plist(info)["images"] as? [[String: Any]] else { throw Failure.cleanupUnverified }
        let matching = rows.filter { ($0["image-path"] as? String) == image.path }
        guard matching.count <= 1 else { throw Failure.cleanupUnverified }
        guard let record = matching.first else { return [] }
        guard let entities = record["system-entities"] as? [[String: Any]] else { throw Failure.cleanupUnverified }
        let disks = entities.compactMap { $0["dev-entry"] as? String }
            .filter { $0.range(of: #"^/dev/disk[0-9]+$"#, options: .regularExpression) != nil }
        guard let first = disks.first else { throw Failure.cleanupUnverified }
        return [first]
    }

    static func mountedRoots(in response: Data, mountRoot: URL) throws -> [URL] {
        guard let entries = try plist(response)["system-entities"] as? [[String: Any]] else { throw Failure.invalidMount }
        let mounts = entries.compactMap { $0["mount-point"] as? String }
        guard !mounts.isEmpty, mounts.count <= 16, Set(mounts).count == mounts.count else { throw Failure.invalidMount }
        return try mounts.map { path in
            let url = URL(fileURLWithPath: path, isDirectory: true)
            guard path.hasPrefix(mountRoot.path + "/"), MachODependencyResolver.contained(url, in: mountRoot)
            else { throw Failure.invalidMount }
            var mounted = statfs()
            guard statfs(url.path, &mounted) == 0,
                  (mounted.f_flags & UInt32(MNT_RDONLY)) != 0,
                  (mounted.f_flags & UInt32(MNT_NODEV)) != 0,
                  (mounted.f_flags & UInt32(MNT_NOSUID)) != 0 else { throw Failure.invalidMount }
            return url
        }
    }

    static func inspect(_ original: URL, expectedSHA256: String) async throws -> [ArchiveZIPPayload.DownloadedApp] {
        let fm = FileManager.default
        let proposed = fm.temporaryDirectory
            .appendingPathComponent("AppAnatomy-dmg-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: proposed, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        guard let physical = realpath(proposed.path, nil) else {
            try? fm.removeItem(at: proposed)
            throw Failure.invalidImage
        }
        let box = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
        free(physical)
        let image = box.appendingPathComponent("reviewed.dmg")
        let root = box.appendingPathComponent("volumes", isDirectory: true)
        var attempted = false
        let result: Result<[ArchiveZIPPayload.DownloadedApp], Error>
        do {
            try ReviewedContainerSnapshot.copy(original, expectedSHA256: expectedSHA256, to: image)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let metadata = try plist(ContainerTool.run("/usr/bin/hdiutil", ["imageinfo", "-plist", image.path]))
            guard let properties = metadata["Properties"] as? [String: Any],
                  properties["Encrypted"] as? Bool == false,
                  properties["Software License Agreement"] as? Bool == false
            else { throw Failure.unsupportedImage }
            attempted = true
            let attach = try ContainerTool.run("/usr/bin/hdiutil",
                ["attach", "-readonly", "-nobrowse", "-noautoopen", "-noautofsck",
                 "-mountroot", root.path, "-plist", image.path], seconds: 90)
            let mounts = try mountedRoots(in: attach, mountRoot: root)
            var found: [ArchiveZIPPayload.DownloadedApp] = []
            for mount in mounts {
                try Task.checkCancellation()
                let children = try fm.contentsOfDirectory(at: mount, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                for child in children where child.pathExtension.lowercased() == "app" {
                    try Task.checkCancellation()
                    let values = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
                    guard found.count < 64 else { throw ContainedBundleTreeValidator.Failure.limit }
                    _ = try ContainedBundleTreeValidator.plan(at: child)
                    let snapshot = try await ApplicationAnatomyEngine(url: child).inspectDownloadedSnapshot(originalMetadata: true)
                    let app = ArchiveZIPPayload.DownloadedApp(memberPath: mount.lastPathComponent + "/" + child.lastPathComponent, anatomy: snapshot.anatomy, signature: snapshot.signature, signatureFailure: snapshot.signatureFailure, report: snapshot.report, entitlements: snapshot.entitlements, privacy: snapshot.privacy, bundle: snapshot.bundle, propertyList: snapshot.propertyList)
                    found.append(app.presentation())
                }
            }
            try Task.checkCancellation()
            result = .success(found)
        } catch { result = .failure(error) }

        // Always query by private snapshot path, not by an untrusted
        // volume label or arbitrary disk. If we cannot confirm detachment,
        // leave the private directory rather than recursively deleting a
        // mounted filesystem or hiding its continued existence.
        if attempted {
            do {
                let info = try ContainerTool.run("/usr/bin/hdiutil", ["info", "-plist"], honourCancellation: false)
                for device in try ownedDevices(in: info, image: image) {
                    _ = try ContainerTool.run("/usr/bin/hdiutil", ["detach", device], honourCancellation: false)
                }
                let after = try ContainerTool.run("/usr/bin/hdiutil", ["info", "-plist"], honourCancellation: false)
                guard try ownedDevices(in: after, image: image).isEmpty else { throw Failure.cleanupUnverified }
                for item in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                    var rootStat = stat(), itemStat = stat()
                    guard lstat(root.path, &rootStat) == 0, lstat(item.path, &itemStat) == 0,
                          itemStat.st_dev == rootStat.st_dev else { throw Failure.cleanupUnverified }
                }
            } catch { throw Failure.cleanupUnverified }
        }
        try fm.removeItem(at: box)
        return try result.get()
    }
}
