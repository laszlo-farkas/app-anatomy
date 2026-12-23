import Darwin
import Foundation

/// A pre-install report describes the download itself, not the trust of code inside it.
/// Nothing is extracted, mounted, installed or executed by this inspector.
struct PackageInspection: Sendable {
    enum Kind: String, Sendable {
        case zip = "ZIP archive"
        case pkg = "Installer package"
        case dmg = "Disk image"

        init?(url: URL) {
            guard url.isFileURL else { return nil }
            switch url.pathExtension.lowercased() {
            case "zip": self = .zip
            case "pkg", "mpkg": self = .pkg
            case "dmg": self = .dmg
            default: return nil
            }
        }

        fileprivate func arguments(for path: String) -> (String, [String]) {
            switch self {
            case .zip: ("/usr/bin/unzip", ["-Z", "-1", path])
            case .pkg: ("/usr/bin/xar", ["-tf", path])
            case .dmg: ("/usr/bin/hdiutil", ["imageinfo", "-plist", path])
            }
        }

        var detailsTitle: String {
            switch self {
            case .zip: "Archive entries"
            case .pkg: "Package container entries"
            case .dmg: "Disk image metadata"
            }
        }
        var coverage: String {
            switch self {
            case .zip: "Initial ZIP entry names only. Nested app evidence is available separately after successful contained-app inspection."
            case .pkg: "Initial XAR entry names only. The optional contained-app and installer inventory is separate; nothing is executed."
            case .dmg: "Initial image metadata only. The separate contained-app inspection temporarily uses a read-only mount."
            }
        }
    }

    let url: URL
    let kind: Kind
    let size: Int64
    let modified: Date?
    let sha256: String?
    let hashError: String?
    let provenance: BundleDownloadProvenance
    let details: String
    let detailsComplete: Bool
    let detailsError: String?

    /// Never upload the file. A user may explicitly share this exact *file* digest with
    /// VirusTotal by opening a report URL. An app-bundle fingerprint is not a file digest.
    var virusTotalURL: URL? {
        guard let sha256, sha256.count == 64,
              sha256.allSatisfy({ "0123456789abcdef".contains($0) }) else { return nil }
        return URL(string: "https://www.virustotal.com/gui/file/\(sha256)")
    }

    enum Failure: LocalizedError {
        case unsupported, notRegularFile, changedDuringInspection, exceedsLimit
        var errorDescription: String? {
            switch self {
            case .unsupported: "Choose a ZIP, flat PKG or DMG file."
            case .notRegularFile: "Choose a regular file, not a directory or symbolic link."
            case .changedDuringInspection: "The file changed during inspection. Inspect it again."
            case .exceedsLimit: "This file exceeds the 4 GiB pre-install inspection limit."
            }
        }
    }

    static func inspect(_ input: URL) throws -> PackageInspection {
        guard input.isFileURL, let kind = Kind(url: input) else { throw Failure.unsupported }
        let url = input.standardizedFileURL
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.notRegularFile }
        defer { close(fd) }
        var before = stat(), after = stat(), currentPath = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size >= 0 else { throw Failure.notRegularFile }
        let size = Int64(before.st_size)
        guard size <= BundleContentHash.maximumFileBytes else { throw Failure.exceedsLimit }
        let modified = Date(timeIntervalSince1970: Double(before.st_mtimespec.tv_sec)
                            + Double(before.st_mtimespec.tv_nsec) / 1_000_000_000)
        try Task.checkCancellation()

        let fs = FileManager.default
        let box = URL(fileURLWithPath: "/private/tmp/AppAnatomy-metadata-" + UUID().uuidString, isDirectory: true)
        try fs.createDirectory(at: box, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let reviewed = box.appendingPathComponent("reviewed").appendingPathExtension(url.pathExtension.lowercased())
        let result: Result<(String, Capture), Error>
        do {
            // Hash while creating the no-follow private copy. The system
            // reader sees exactly the bytes to which the fingerprint refers.
            let digest = try ReviewedContainerSnapshot.copy(url, to: reviewed, expectedIdentity: before)
            let (tool, args) = kind.arguments(for: reviewed.path)
            let raw = try readTool(tool, arguments: args)
            result = .success((digest, Capture(text: raw.text.replacingOccurrences(of: reviewed.path, with: url.lastPathComponent),
                                              complete: raw.complete, error: raw.error)))
        } catch { result = .failure(error) }
        try fs.removeItem(at: box)
        let hash: String?
        let hashError: String?
        let capture: Capture
        switch result {
        case .success(let value):
            hash = value.0; capture = value.1; hashError = nil
        case .failure(let error):
            if error is CancellationError { throw error }
            if (error as? ReviewedContainerSnapshot.Failure) == .changed { throw Failure.changedDuringInspection }
            hash = nil
            hashError = DownloadInspectionFailure.message(error)
            capture = Capture(text: "", complete: false, error: "No verified snapshot was available for the container reader.")
        }

        let provenance = BundleDownloadProvenance.inspectContainerDescriptor(fd)
        try Task.checkCancellation()
        guard fstat(fd, &after) == 0, lstat(url.path, &currentPath) == 0,
              BundleDownloadProvenance.sameIdentity(before, after),
              BundleDownloadProvenance.sameIdentity(after, currentPath)
        else { throw Failure.changedDuringInspection }

        return PackageInspection(url: url, kind: kind, size: size, modified: modified,
                                 sha256: hash, hashError: hashError, provenance: provenance,
                                 details: capture.text, detailsComplete: capture.complete, detailsError: capture.error)
    }

    /// Optional macOS trust check for the original flat installer, not
    /// the extracted app. The explicit UI action must explain that the
    /// OS trust service may consult Apple's servers. The exact reviewed
    /// bytes are copied privately before the OS verifier sees them.
    static func checkInstallerSignature(_ original: URL, expectedSHA256: String) throws -> Capture {
        guard Kind(url: original) == .pkg else { throw Failure.unsupported }
        let fs = FileManager.default
        let box = URL(fileURLWithPath: "/private/tmp/AppAnatomy-pkg-signature-" + UUID().uuidString, isDirectory: true)
        try fs.createDirectory(at: box, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let result: Result<Capture, Error>
        do {
            let reviewed = box.appendingPathComponent("reviewed.pkg")
            try ReviewedContainerSnapshot.copy(original, expectedSHA256: expectedSHA256, to: reviewed)
            let file = try FileHandle(forReadingFrom: reviewed)
            let magic = try file.read(upToCount: 4)
            try file.close()
            guard magic == Data("xar!".utf8) else { throw Failure.unsupported }
            let capture = try readTool("/usr/sbin/pkgutil", arguments: ["--check-signature", reviewed.path])
            result = .success(capture)
        } catch { result = .failure(error) }
        try fs.removeItem(at: box)
        return try result.get()
    }

    struct Capture: Sendable {
        let text: String
        let complete: Bool
        let error: String?
    }

    /// The OS-owned readers are invoked with literal arguments, not a shell. The pipe
    /// is drained incrementally with hard time/output limits and no interactive input.
    private static func readTool(_ tool: String, arguments: [String]) throws -> Capture {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let reader = pipe.fileHandleForReading
        defer { try? reader.close(); try? pipe.fileHandleForWriting.close() }
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else {
            return Capture(text: "", complete: false, error: "Could not configure the output reader.")
        }
        do { try process.run() }
        catch { return Capture(text: "", complete: false, error: error.localizedDescription) }
        try? pipe.fileHandleForWriting.close()
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }

        let deadline = ProcessInfo.processInfo.systemUptime + 20
        let limit = 256 * 1024
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        var problem: String?
        while true {
            try Task.checkCancellation()
            if ProcessInfo.processInfo.systemUptime >= deadline {
                problem = "Reader timed out."; break
            }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                let remaining = limit - output.count
                output.append(contentsOf: buffer.prefix(min(count, remaining)))
                if count > remaining { problem = "Output limit reached; results are partial."; break }
            } else if count == 0 {
                // EOF can arrive a moment before the process exits.
                if !process.isRunning { break }
                Thread.sleep(forTimeInterval: 0.02)
            } else if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                Thread.sleep(forTimeInterval: 0.02)
            } else {
                problem = "Could not read the tool output."; break
            }
        }
        if problem == nil, !process.isRunning, process.terminationStatus != 0 {
            problem = "The system reader could not inspect this file (exit \(process.terminationStatus))."
        }
        // Display untrusted names as inert text, suppressing terminal control characters.
        let text = String(decoding: output, as: UTF8.self).unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0)
        }.map(String.init).joined()
        return Capture(text: text, complete: problem == nil, error: problem)
    }
}
