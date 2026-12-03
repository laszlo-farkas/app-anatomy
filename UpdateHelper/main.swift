import AppKit
import Darwin
import Foundation

@main
struct AppAnatomyUpdater {
    @MainActor static func main() async {
        let args = CommandLine.arguments
        let fm = FileManager.default
        guard args.count == 4, let pid = pid_t(args[1]), pid > 1, args[2].hasPrefix("/"), args[3].hasPrefix("/") else { exit(2) }
        let target = URL(fileURLWithPath: args[2]).standardizedFileURL
        let staged = URL(fileURLWithPath: args[3]).standardizedFileURL
        let parent = target.deletingLastPathComponent()
        let roots = fm.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
            .map { $0.resolvingSymlinksInPath().path }
        guard target.lastPathComponent == "App Anatomy.app", roots.contains(parent.path),
              staged.deletingLastPathComponent().path == parent.path,
              staged.lastPathComponent.range(of: #"^\.App Anatomy\.update-[0-9A-Fa-f-]{36}\.app$"#, options: .regularExpression) != nil,
              target.resolvingSymlinksInPath().path == target.path, staged.resolvingSymlinksInPath().path == staged.path,
              Bundle(url: target)?.bundleIdentifier == "com.laszlo-farkas.appanatomy",
              Bundle(url: staged)?.bundleIdentifier == "com.laszlo-farkas.appanatomy" else { exit(2) }
        let expectedHelper = target.appendingPathComponent("Contents/Helpers/AppAnatomyUpdater").path
        guard URL(fileURLWithPath: args[0]).resolvingSymlinksInPath().path == expectedHelper else { exit(2) }

        for _ in 0..<300 {
            if kill(pid, 0) != 0 { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard kill(pid, 0) != 0 else { exit(3) }

        guard verifyReplacement(target: target, staged: staged) else { exit(6) }

        let backup = parent.appendingPathComponent(".App Anatomy.previous-\(UUID().uuidString).app")
        do {
            try fm.moveItem(at: target, to: backup)
            do {
                try fm.moveItem(at: staged, to: target)
                let app = try await launch(target)
                try await Task.sleep(for: .seconds(2))
                guard !app.isTerminated else { throw CocoaError(.executableLoad) }
            } catch {
                if fm.fileExists(atPath: target.path) { try fm.moveItem(at: target, to: staged) }
                try fm.moveItem(at: backup, to: target)
                _ = try? await launch(target)
                exit(4)
            }
            try? fm.removeItem(at: backup)
        } catch {
            // Keep the backup on any unexpected failure instead of deleting the previous build.
            exit(5)
        }
    }

    private static func verifyReplacement(target: URL, staged: URL) -> Bool {
        let details = Process()
        details.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        details.arguments = ["-dv", "--verbose=4", target.path]
        let pipe = Pipe()
        details.standardOutput = pipe
        details.standardError = pipe
        guard (try? details.run()) != nil else { return false }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        details.waitUntilExit()
        guard details.terminationStatus == 0,
              let value = output.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("TeamIdentifier=") }) else { return false }
        let team = String(value.dropFirst("TeamIdentifier=".count))
        guard team.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil else { return false }
        let requirement = "anchor apple generic and identifier \"com.laszlo-farkas.appanatomy\" and certificate leaf[subject.OU] = \"\(team)\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        let verify = Process()
        verify.executableURL = details.executableURL
        verify.arguments = ["--verify", "--deep", "--strict", "-R=\(requirement)", staged.path]
        verify.standardOutput = FileHandle.nullDevice
        verify.standardError = FileHandle.nullDevice
        guard (try? verify.run()) != nil else { return false }
        verify.waitUntilExit()
        return verify.terminationStatus == 0
    }

    @MainActor private static func launch(_ path: URL) async throws -> NSRunningApplication {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        return try await NSWorkspace.shared.openApplication(at: path, configuration: config)
    }
}
