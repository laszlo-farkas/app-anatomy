import Foundation
import Darwin

/// Uses Apple's package *expander*, never Installer. The child may read its
/// own snapshot and system dependencies but cannot read user home/Work or
/// other private temp locations, write outside its private expansion folder,
/// connect to a network, or execute package payloads/scripts. A bounded
/// extraction is checked again before reusing the contained bundle engine.
enum DownloadedPKGInspection {
    enum Failure: Error, Equatable { case unsupported, expansionFailed, limit, changed }

    private static let tools = [
        "/usr/sbin/pkgutil", "/usr/bin/xar", "/usr/bin/ditto", "/usr/bin/cpio",
        "/usr/bin/gzip", "/usr/bin/bzip2", "/usr/bin/tar", "/usr/libexec/pbzx", "/usr/bin/lsbom"
    ]

    static func profile(box: URL, work: URL) throws -> String {
        let path = box.path, output = work.path
        // Both names are created by this code under /private/tmp, not
        // archive-supplied names, and never interpolated into shell code.
        guard path.hasPrefix("/private/tmp/AppAnatomy-pkg-") || path.hasPrefix("/private/tmp/AppAnatomy-zip-"),
              output == path + "/work",
              path.range(of: #"^/private/tmp/AppAnatomy-(pkg|zip)-[A-Fa-f0-9-]+$"#, options: .regularExpression) != nil
        else { throw Failure.unsupported }
        return """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-read-data (subpath "/Users") (subpath "/Volumes") (subpath "/private/tmp") (subpath "/private/var/folders"))
        (allow file-read-data (subpath "\(path)"))
        (deny file-write* (require-not (subpath "\(output)")))
        (deny process-exec)
        (allow process-exec \(tools.map { "(literal \"\($0)\")" }.joined(separator: " ")))
        """
    }

    /// The child has a hard per-file write cap. Total size/node count are
    /// sampled during expansion and checked once more before using results;
    /// this is not a hard aggregate filesystem quota.
    private static func checkBudget(_ work: URL) throws {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey]
        guard let cursor = FileManager.default.enumerator(at: work, includingPropertiesForKeys: keys)
        else { throw Failure.expansionFailed }
        var entries = 0, bytes: UInt64 = 0
        for case let file as URL in cursor {
            entries += 1
            guard entries <= 80_000 else { throw Failure.limit }
            var st = stat()
            guard lstat(file.path, &st) == 0 else { continue } // transient during expansion
            if st.st_mode & S_IFMT == S_IFLNK { continue }
            if st.st_mode & S_IFMT == S_IFREG {
                guard st.st_size >= 0, UInt64(st.st_size) <= (512 << 20),
                      UInt64(st.st_size) <= (2 << 30) - bytes else { throw Failure.limit }
                bytes += UInt64(st.st_size)
            }
        }
        let free = try work.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
        guard free > 512 << 20 else { throw Failure.limit }
    }

    static func expand(image: URL, work: URL, profile: String, zip: Bool = false) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Fixed shell code, only to set inherited per-file limit. All paths
        // and the sandbox profile travel as separate literal arguments.
        proc.arguments = ["-c", "ulimit -f 1048576 || exit 1; exec \"$@\"", "archive-expander",
                          "/usr/bin/sandbox-exec", "-p", profile] + (zip
                          ? ["/usr/bin/ditto", "-x", "-k", "--rsrc", "--extattr", "--qtn", "--noacl",
                             image.path, work.appendingPathComponent("expanded").path]
                          : ["/usr/sbin/pkgutil", "--expand-full", image.path, work.appendingPathComponent("expanded").path])
        proc.environment = ["HOME":work.path,"TMPDIR":work.path,"PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LC_ALL":"C"]
        proc.currentDirectoryURL = work
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        defer {
            if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
            proc.waitUntilExit()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 120
        while proc.isRunning {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.limit }
            try checkBudget(work)
            Thread.sleep(forTimeInterval: 0.15)
        }
        guard proc.terminationStatus == 0 else { throw Failure.expansionFailed }
        try checkBudget(work)
    }

    static func applicationRoots(in expanded: URL) throws -> [URL] {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey]
        guard let cursor = FileManager.default.enumerator(at: expanded, includingPropertiesForKeys: keys)
        else { throw Failure.expansionFailed }
        var found: [URL] = []
        for case let child as URL in cursor {
            try Task.checkCancellation()
            let values = try child.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { continue }
            if values.isDirectory != true { continue }
            if child.lastPathComponent == "Scripts" || child.lastPathComponent == "Resources" {
                cursor.skipDescendants(); continue
            }
            guard child.pathExtension.lowercased() == "app" else { continue }
            cursor.skipDescendants()
            guard child.pathComponents.contains("Payload"),
                  MachODependencyResolver.contained(child, in: expanded) else { continue }
            guard found.count < 64 else { throw Failure.limit }
            found.append(child)
        }
        return found
    }

    struct Inspection: Sendable {
        let apps: [ArchiveZIPPayload.DownloadedApp]
        let inventory: InstallerPackageInventory
    }

    static func inspect(_ original: URL, expectedSHA256: String) async throws -> [ArchiveZIPPayload.DownloadedApp] {
        try await inspectInstaller(original, expectedSHA256: expectedSHA256).apps
    }

    static func inspectInstaller(_ original: URL, expectedSHA256: String) async throws -> Inspection {
        let fm = FileManager.default
        let box = URL(fileURLWithPath: "/private/tmp/AppAnatomy-pkg-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: box, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let result: Result<Inspection, Error>
        do {
            let image = box.appendingPathComponent("reviewed.pkg")
            let work = box.appendingPathComponent("work", isDirectory: true)
            try ReviewedContainerSnapshot.copy(original, expectedSHA256: expectedSHA256, to: image)
            // Flat PKG uses XAR. Do not expand an input with another format.
            let handle = try FileHandle(forReadingFrom: image)
            let magic = try handle.read(upToCount: 4)
            try handle.close()
            guard magic == Data("xar!".utf8) else { throw Failure.unsupported }
            try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let sandbox = try profile(box: box, work: work)
            try expand(image: image, work: work, profile: sandbox)
            let expanded = work.appendingPathComponent("expanded", isDirectory: true)
            let inventory = try InstallerPackageInventory.scan(expanded).readingBOMs(expanded: expanded, profile: sandbox)
                .readingTextPreviews(expanded: expanded)
            var found: [ArchiveZIPPayload.DownloadedApp] = []
            for child in try applicationRoots(in: expanded) {
                try Task.checkCancellation()
                _ = try ContainedBundleTreeValidator.plan(at: child)
                let snapshot = try await ApplicationAnatomyEngine(url: child).inspectDownloadedSnapshot(expandedMetadata: true)
                let path = String(child.path.dropFirst(expanded.path.count + 1))
                found.append(ArchiveZIPPayload.DownloadedApp(memberPath: path, anatomy: snapshot.anatomy, signature: snapshot.signature, signatureFailure: snapshot.signatureFailure, report: snapshot.report, entitlements: snapshot.entitlements, privacy: snapshot.privacy, bundle: snapshot.bundle, propertyList: snapshot.propertyList).presentation())
            }
            try Task.checkCancellation()
            result = .success(.init(apps: found, inventory: inventory))
        } catch { result = .failure(error) }
        // Apple expansion preserves modes/links but original packaging
        // metadata may not be equivalent; never infer installation success.
        try fm.removeItem(at: box)
        return try result.get()
    }
}
