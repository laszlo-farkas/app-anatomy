import Foundation
import CryptoKit
import Darwin

/// Bounded, private copy of the exact reviewed download. The caller owns
/// the temporary directory and cleanup (including any mounted device).
enum ReviewedContainerSnapshot {
    enum Failure: Error, Equatable { case invalidInput, changed, insufficientSpace }
    @discardableResult
    static func copy(_ source: URL, expectedSHA256: String? = nil, to destination: URL,
                     limit: Int64 = 4 << 30, expectedIdentity: stat? = nil) throws -> String {
        guard source.isFileURL, destination.isFileURL, expectedSHA256 == nil || expectedSHA256?.count == 64,
              limit > 0, limit <= 4 << 30 else { throw Failure.invalidInput }
        let fd = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.invalidInput }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var original = stat(), after = stat()
        guard fstat(fd, &original) == 0, original.st_mode & S_IFMT == S_IFREG,
              original.st_size >= 0, original.st_size <= limit else { throw Failure.invalidInput }
        if let expectedIdentity,
           !BundleDownloadProvenance.sameIdentity(expectedIdentity, original) {
            throw Failure.changed
        }
        var filesystem = statfs()
        guard statfs(destination.deletingLastPathComponent().path, &filesystem) == 0,
              filesystem.f_bsize > 0 else { throw Failure.insufficientSpace }
        let required = UInt64(original.st_size) + (512 << 20)
        let blockSize = UInt64(filesystem.f_bsize)
        guard UInt64(filesystem.f_bavail) >= (required + blockSize - 1) / blockSize else {
            throw Failure.insufficientSpace
        }
        let outputFD = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard outputFD >= 0 else { throw Failure.invalidInput }
        let output = FileHandle(fileDescriptor: outputFD, closeOnDealloc: true)
        defer { try? output.close() }
        var count: Int64 = 0
        var hash = SHA256()
        while count <= original.st_size {
            try Task.checkCancellation()
            let capacity = Int(min(64 << 10, original.st_size - count + 1))
            let bytes = try input.read(upToCount: capacity) ?? Data()
            if bytes.isEmpty { break }
            count += Int64(bytes.count)
            guard count <= original.st_size else { throw Failure.changed }
            hash.update(data: bytes)
            try output.write(contentsOf: bytes)
        }
        let digest = hash.finalize().map({ String(format: "%02x", $0) }).joined()
        guard count == original.st_size, fstat(fd, &after) == 0, original.st_size == after.st_size,
              original.st_dev == after.st_dev, original.st_ino == after.st_ino,
              original.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              original.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              original.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              original.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
              expectedSHA256 == nil || digest == expectedSHA256
        else { throw Failure.changed }
        try output.close()
        return digest
    }
}
