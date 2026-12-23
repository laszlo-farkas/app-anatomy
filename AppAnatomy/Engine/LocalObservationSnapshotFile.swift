import Darwin
import Foundation

enum LocalObservationStoreError: Error, Equatable { case unsafeLocation, invalidSnapshot, busy, io, revoked }

/// Shared private snapshot storage for explicit local observations.
/// Reads never create anything. All cooperating writers acquire an
/// exclusive nonblocking lock and replace the validated, redacted snapshot
/// atomically within an owner-only directory.
struct LocalObservationSnapshotFile<Snapshot: Sendable>: Sendable {
    typealias StoreError = LocalObservationStoreError
    private let directory: URL
    private let maximumEncodedBytes: Int
    private let empty: @Sendable () -> Snapshot
    private let decode: @Sendable (Data) throws -> Snapshot
    private let encode: @Sendable (Snapshot) throws -> Data
    private let beforeCommit: @Sendable () -> Void
    private let afterReadOpen: @Sendable () -> Void
    private enum ReadRetry: Error {case replaced}
    private static var dataName: String { "observations.json" }
    private static var lockName: String { "observations.lock" }

    /// The caller supplies its private app-support child. The parent must
    /// already exist; there is no recursive folder creation or chmod.
    init(directory: URL, maximumEncodedBytes: Int,
         empty: @escaping @Sendable () -> Snapshot,
         decode: @escaping @Sendable (Data) throws -> Snapshot,
         encode: @escaping @Sendable (Snapshot) throws -> Data,
         beforeCommit: @escaping @Sendable () -> Void = {},
         afterReadOpen: @escaping @Sendable () -> Void = {}) {
        self.directory = directory
        self.maximumEncodedBytes = maximumEncodedBytes
        self.empty = empty
        self.decode = decode
        self.encode = encode
        self.beforeCommit = beforeCommit
        self.afterReadOpen = afterReadOpen
    }

    func load() throws -> Snapshot {
        guard let fd = try openDirectory(create: false) else { return empty() }
        defer { close(fd) }
        return try readSnapshot(fd)
    }

    /// The caller validates its proposed observation before creating a store.
    /// The locked read-modify-write never overwrites an undecodable snapshot.
    /// The commit guard is repeated after fsync and the deterministic test
    /// observer, directly before the atomic rename.
    func transaction<Result>(create: Bool, commitAllowed: () -> Bool = { true },
                             _ body: (inout Snapshot) throws -> (Result, Bool)) throws -> Result? {
        try Task.checkCancellation()
        guard commitAllowed() else { throw StoreError.revoked }
        guard let fd = try openDirectory(create: create) else { return nil }
        defer { close(fd) }
        return try withWriter(fd) {
            guard commitAllowed() else { throw StoreError.revoked }
            var snapshot = try readSnapshot(fd)
            let (result, commit) = try body(&snapshot)
            if commit { try replaceSnapshot(fd, snapshot: snapshot, commitAllowed: commitAllowed) }
            return result
        }
    }

    private func openDirectory(create: Bool) throws -> Int32? {
        // Foundation may rewrite a real physical path such as /private/tmp
        // to /tmp only after the directory exists. Validate lexical components
        // instead, then use the exact descriptor-relative, no-follow path.
        // Never canonicalize the final component of the store.
        let components = directory.path.split(separator: "/", omittingEmptySubsequences: false)
        guard directory.isFileURL, directory.path.hasPrefix("/"),
              components.count > 1, components.dropFirst().allSatisfy({
                  !$0.isEmpty && $0 != "." && $0 != ".."
              }),
              !directory.lastPathComponent.isEmpty,
              directory.lastPathComponent != ".", directory.lastPathComponent != ".." else { throw StoreError.unsafeLocation }
        let parent = directory.deletingLastPathComponent()
        let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard parentFD >= 0 else {
            if !create && errno == ENOENT { return nil }
            throw StoreError.unsafeLocation
        }
        defer { close(parentFD) }
        var parentInfo = stat()
        guard fstat(parentFD, &parentInfo) == 0, parentInfo.st_uid == geteuid(),
              parentInfo.st_mode & S_IFMT == S_IFDIR, parentInfo.st_mode & 0o022 == 0
        else { throw StoreError.unsafeLocation }
        let name = directory.lastPathComponent
        if create, mkdirat(parentFD, name, 0o700) != 0, errno != EEXIST { throw StoreError.io }
        let fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if !create && errno == ENOENT { return nil }
            throw StoreError.unsafeLocation
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFDIR,
              info.st_mode & 0o077 == 0 else { close(fd); throw StoreError.unsafeLocation }
        return fd
    }

    private func checkedFile(_ fd: Int32) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o077 == 0, info.st_nlink == 1
        else { throw StoreError.unsafeLocation }
        return info
    }

    private func withWriter<T>(_ directoryFD: Int32, body: () throws -> T) throws -> T {
        try Task.checkCancellation()
        let lockFD = openat(directoryFD, Self.lockName, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard lockFD >= 0 else { throw StoreError.unsafeLocation }
        defer { close(lockFD) }
        let lock = try checkedFile(lockFD)
        guard lock.st_size == 0 else { throw StoreError.unsafeLocation }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { throw StoreError.busy }
        defer { _ = flock(lockFD, LOCK_UN) }
        var path = stat()
        guard fstatat(directoryFD, Self.lockName, &path, AT_SYMLINK_NOFOLLOW) == 0,
              path.st_dev == lock.st_dev, path.st_ino == lock.st_ino else { throw StoreError.unsafeLocation }
        try Task.checkCancellation()
        return try body()
    }

    private func readSnapshot(_ directoryFD: Int32) throws -> Snapshot {
        // A cooperating atomic rename can unlink the read descriptor
        // between open and fstat. Retry only when a distinct safe named
        // replacement is present, never on a corrupt or unsafe file.
        for _ in 0..<3 {
            try Task.checkCancellation()
            do {return try readSnapshotOnce(directoryFD)}
            catch ReadRetry.replaced {continue}
        }
        throw StoreError.busy
    }

    private func checkedSnapshotFile(_ fd:Int32,directoryFD:Int32)throws->stat {
        var info=stat()
        guard fstat(fd,&info)==0,info.st_uid==geteuid(),info.st_mode&S_IFMT==S_IFREG,
              info.st_mode&0o077==0 else{throw StoreError.unsafeLocation}
        if info.st_nlink==0 {
            var named=stat()
            guard fstatat(directoryFD,Self.dataName,&named,AT_SYMLINK_NOFOLLOW)==0,
                  named.st_uid==geteuid(),named.st_mode&S_IFMT==S_IFREG,
                  named.st_mode&0o077==0,named.st_nlink==1,
                  named.st_dev != info.st_dev || named.st_ino != info.st_ino
            else{throw StoreError.unsafeLocation}
            throw ReadRetry.replaced
        }
        guard info.st_nlink==1 else{throw StoreError.unsafeLocation}
        return info
    }

    private func readSnapshotOnce(_ directoryFD: Int32) throws -> Snapshot {
        let fd = openat(directoryFD, Self.dataName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return empty() }
            throw StoreError.unsafeLocation
        }
        defer { close(fd) }
        afterReadOpen()
        let before = try checkedSnapshotFile(fd,directoryFD:directoryFD)
        guard before.st_size > 0, before.st_size <= maximumEncodedBytes
        else { throw StoreError.invalidSnapshot }
        var data = Data(count: Int(before.st_size))
        let count = data.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            var offset = 0
            while offset < raw.count {
                let readCount = Darwin.read(fd, base.advanced(by: offset), raw.count - offset)
                if readCount < 0 && errno == EINTR { continue }
                if readCount <= 0 { return -1 }
                offset += readCount
            }
            return offset
        }
        let after = try checkedSnapshotFile(fd,directoryFD:directoryFD)
        guard count == data.count, before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              before.st_size == after.st_size,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
        else { throw StoreError.invalidSnapshot }
        do { return try decode(data) }
        catch { throw StoreError.invalidSnapshot }
    }

    private func replaceSnapshot(_ directoryFD: Int32, snapshot: Snapshot, commitAllowed: () -> Bool) throws {
        try Task.checkCancellation()
        let data = try encode(snapshot)
        guard !data.isEmpty, data.count <= maximumEncodedBytes else { throw StoreError.invalidSnapshot }
        let name = ".observations-" + UUID().uuidString + ".tmp"
        let fd = openat(directoryFD, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw StoreError.io }
        var committed = false
        defer {
            close(fd)
            if !committed { _ = unlinkat(directoryFD, name, 0) }
        }
        _ = try checkedFile(fd)
        let count = data.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return -1 }
                offset += n
            }
            return offset
        }
        guard count == data.count, fsync(fd) == 0 else { throw StoreError.io }
        // Reject replacement of an unsafe destination. renameat itself does
        // not follow a final symlink and is atomic within this directory.
        var old = stat()
        if fstatat(directoryFD, Self.dataName, &old, AT_SYMLINK_NOFOLLOW) == 0 {
            guard old.st_uid == geteuid(), old.st_mode & S_IFMT == S_IFREG,
                  old.st_mode & 0o077 == 0, old.st_nlink == 1 else { throw StoreError.unsafeLocation }
        } else if errno != ENOENT { throw StoreError.io }
        // The atomic rename is the local commit point. If cancellation
        // was observed before it, preserve the previous snapshot and let
        // defer unlink the private temporary file. After rename the
        // explicitly approved exact scope is already committed.
        beforeCommit()
        try Task.checkCancellation()
        guard commitAllowed() else { throw StoreError.revoked }
        guard renameat(directoryFD, name, directoryFD, Self.dataName) == 0 else { throw StoreError.io }
        committed = true
    }
}
