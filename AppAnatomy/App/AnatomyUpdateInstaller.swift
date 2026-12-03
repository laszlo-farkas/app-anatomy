import CryptoKit
import Foundation

enum AnatomyUpdateInstaller {
    enum Failure: LocalizedError {
        case wrongLocation, checksum, archive, signing, helper
        var errorDescription: String? {
            switch self {
            case .wrongLocation: "Move App Anatomy to a writable Applications folder and try again."
            case .checksum: "The update failed its checksum check. Nothing has been installed."
            case .archive: "The download is not a compatible App Anatomy update."
            case .signing: "The update’s Developer ID signature could not be verified. Nothing has been installed."
            case .helper: "The installer could not start. You can download the latest version from GitHub."
            }
        }
    }

    static func install(_ release: AppAnatomyRelease) async throws {
        let fm = FileManager.default
        let target = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let parent = target.deletingLastPathComponent()
        let applications = fm.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
            .map { $0.resolvingSymlinksInPath().path }
        guard target.lastPathComponent == "App Anatomy.app", applications.contains(parent.path),
              fm.isWritableFile(atPath: parent.path) else { throw Failure.wrongLocation }
        let helper = target.appendingPathComponent("Contents/Helpers/AppAnatomyUpdater")
        guard fm.isExecutableFile(atPath: helper.path) else { throw Failure.helper }
        let selfSignature = try run("/usr/bin/codesign", ["-dv", "--verbose=4", target.path], capture: true)
        guard let line = selfSignature.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("TeamIdentifier=") }) else {
            throw Failure.signing
        }
        let team = String(line.dropFirst("TeamIdentifier=".count))
        guard team.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil else { throw Failure.signing }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 180
        config.httpAdditionalHeaders = ["User-Agent": "AppAnatomy-Updater"]
        let session = URLSession(configuration: config, delegate: UpdateRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (sha, sumResponse) = try await session.data(from: release.checksum)
        guard valid(sumResponse), let digest = AppAnatomyRelease.checksumDigest(sha, archive: release.archiveName) else {
            throw Failure.checksum
        }
        let (temp, archiveResponse) = try await session.download(from: release.archive)
        guard valid(archiveResponse), let size = try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              0 < size, size <= 128 * 1024 * 1024 else { throw Failure.archive }
        let data = try Data(contentsOf: temp, options: .mappedIfSafe)
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == digest else { throw Failure.checksum }

        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? fm.removeItem(at: work) }
        let archive = work.appendingPathComponent("update.zip")
        try data.write(to: archive, options: .atomic)
        let entries = try run("/usr/bin/zipinfo", ["-l", archive.path], capture: true)
        let inventory = entries.split(whereSeparator: \.isNewline)
        guard inventory.count <= 10_000,
              !inventory.contains(where: { $0.hasPrefix("l") || $0.hasPrefix("b") || $0.hasPrefix("c") || $0.hasPrefix("p") }) else { throw Failure.archive }
        let paths = try run("/usr/bin/zipinfo", ["-1", archive.path], capture: true).split(whereSeparator: \.isNewline)
        guard !paths.isEmpty, paths.allSatisfy({ name in
            !name.contains("\\") && !name.split(separator: "/").contains("..") &&
            (name == "LICENSE" || name.hasPrefix("App Anatomy.app/") || name.hasPrefix("__MACOSX/"))
        }) else { throw Failure.archive }
        let extracted = work.appendingPathComponent("expanded", isDirectory: true)
        _ = try run("/usr/bin/ditto", ["-x", "-k", archive.path, extracted.path])
        let candidate = extracted.appendingPathComponent("App Anatomy.app", isDirectory: true)
        let bundleID = "com.laszlo-farkas.appanatomy"
        guard let bundle = Bundle(url: candidate), bundle.bundleIdentifier == bundleID,
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == release.version,
              let executable = bundle.executableURL, fm.isExecutableFile(atPath: executable.path) else { throw Failure.archive }
        let requirement = "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"\(team)\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        let staged = parent.appendingPathComponent(".App Anatomy.update-\(UUID().uuidString).app", isDirectory: true)
        do {
            try fm.copyItem(at: candidate, to: staged)
            _ = try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=\(requirement)", staged.path])
            let process = Process()
            process.executableURL = helper
            process.arguments = [String(ProcessInfo.processInfo.processIdentifier), target.path, staged.path]
            try process.run()
        } catch {
            try? fm.removeItem(at: staged)
            throw error
        }
    }

    private static func valid(_ response: URLResponse) -> Bool {
        (response as? HTTPURLResponse)?.statusCode == 200 && UpdateRedirect.allowed(response.url)
    }

    private static func run(_ path: String, _ arguments: [String], capture: Bool = false) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = capture ? pipe : FileHandle.nullDevice
        process.standardError = capture ? pipe : FileHandle.nullDevice
        try process.run()
        let output = capture ? pipe.fileHandleForReading.readDataToEndOfFile() : Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw path == "/usr/bin/codesign" ? Failure.signing : Failure.archive }
        return String(decoding: output, as: UTF8.self)
    }
}
