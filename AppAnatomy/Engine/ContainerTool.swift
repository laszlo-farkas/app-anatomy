import Darwin
import Foundation

/// OS-owned subprocess, literal args, capped output, finite deadline and
/// no inherited credentials or interactive input. Cleanup calls may ignore
/// caller cancellation so an already attached image can be detached.
enum ContainerTool {
    enum Failure: Error, Equatable { case failed, timedOut, outputLimit }
    static func run(_ executable: String, _ arguments: [String], seconds: Double = 60,
                    limit: Int = 2 << 20, honourCancellation: Bool = true) throws -> Data {
        let ordinary = ["/usr/bin/hdiutil", "/usr/sbin/pkgutil"].contains(executable)
        let bomReader = executable == "/usr/bin/sandbox-exec" && arguments.count == 5 &&
            arguments[0] == "-p" && arguments[2] == "/usr/bin/lsbom" && arguments[3] == "-s" &&
            arguments[4].hasPrefix("/private/tmp/AppAnatomy-pkg-")
        guard ordinary || bomReader,
              (1...180).contains(seconds), (1...(8 << 20)).contains(limit) else { throw Failure.failed }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let reader = pipe.fileHandleForReading
        defer { try? reader.close(); try? pipe.fileHandleForWriting.close() }
        guard fcntl(reader.fileDescriptor, F_SETFL, O_NONBLOCK) != -1 else { throw Failure.failed }
        try process.run()
        try? pipe.fileHandleForWriting.close()
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        let end = ProcessInfo.processInfo.systemUptime + seconds
        var output = Data()
        var bytes = [UInt8](repeating: 0, count: 8192)
        while true {
            if honourCancellation { try Task.checkCancellation() }
            guard ProcessInfo.processInfo.systemUptime < end else { throw Failure.timedOut }
            let n = bytes.withUnsafeMutableBytes { Darwin.read(reader.fileDescriptor, $0.baseAddress, $0.count) }
            if n > 0 {
                guard n <= limit - output.count else { throw Failure.outputLimit }
                output.append(contentsOf: bytes.prefix(n))
            } else if n == 0 {
                if !process.isRunning { break }
                Thread.sleep(forTimeInterval: 0.02)
            } else if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                Thread.sleep(forTimeInterval: 0.02)
            } else { throw Failure.failed }
        }
        guard process.terminationStatus == 0 else { throw Failure.failed }
        return output
    }
}
