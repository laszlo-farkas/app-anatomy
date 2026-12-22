import Foundation
import CryptoKit
import zlib
import Darwin

/// Binds verification to a private, bounded snapshot of the same archive
/// bytes used for indexing. Verification never executes content.
/// Receipts establish byte integrity, not trust or a valid code signature.
struct ArchiveZIPPayload: Sendable {
    enum Rejection: Error, Equatable, Sendable {
        case invalidMember, invalidStream, byteCountMismatch, crcMismatch, trailingInput
        case invalidLinkTarget, stagingLimit, stagingIO, stagingCleanup
    }

    struct Receipt: Equatable, Sendable {
        let path: String
        let byteCount: UInt64
        let sha256: String
    }

    /// Verified content and a validated contained-link graph from the same
    /// immutable archive. Plans attest neither filesystem reconstruction nor
    /// preservation of signatures/resource metadata.
    struct VerifiedPlan: Equatable, Sendable {
        let receipts: [Receipt]
        let graph: ArchiveContainedLinkPolicy.Plan
    }

    private let limits: ArchiveEntryPolicy.Limits
    private let bytes: Data
    let index: ArchiveZIPIndex.Index
    private static let chunkSize = 64 * 1024

    init(_ input: Data, limits: ArchiveEntryPolicy.Limits = .init(),
         archiveByteLimit: Int = ArchiveZIPIndex.maximumArchiveBytes) throws {
        guard archiveByteLimit > 0, archiveByteLimit <= ArchiveZIPIndex.maximumArchiveBytes,
              input.count <= archiveByteLimit else { throw ArchiveZIPIndex.Rejection.archiveTooLarge }
        try Task.checkCancellation()
        // Copy even a mapped/externally-backed Data before parsing.
        let snapshot = input.withUnsafeBytes { Data($0) }
        index = try ArchiveZIPIndex.parse(snapshot, limits: limits, archiveByteLimit: archiveByteLimit)
        try Task.checkCancellation()
        bytes = snapshot
        self.limits = limits
    }

    /// The caller receives all receipts or an error, never a partial success.
    /// No arbitrary external Member or range is accepted.
    func verifyAll(checkCancellation: () throws -> Void = { try Task.checkCancellation() }) throws -> [Receipt] {
        try checkCancellation()
        return try index.members.indices.map { try verify($0, checkCancellation: checkCancellation) }
    }

    func verify(_ memberIndex: Int,
                checkCancellation: () throws -> Void = { try Task.checkCancellation() }) throws -> Receipt {
        try verifyMember(memberIndex, checkCancellation: checkCancellation, collect: nil)
    }

    /// Retain only link payloads, and only up to the link-path budget. No
    /// decoded target is returned before every member's integrity check and
    /// the complete graph validation succeed.
    func verifiedPlan(checkCancellation: () throws -> Void = { try Task.checkCancellation() }) throws -> VerifiedPlan {
        try checkCancellation()
        var receipts: [Receipt] = []
        var entries: [ArchiveContainedLinkPolicy.Entry] = []
        for i in index.members.indices {
            let metadata = index.members[i].metadata
            if metadata.kind == .symbolicLink {
                guard metadata.expandedBytes > 0,
                      metadata.expandedBytes <= UInt64(min(limits.pathBytes, 4096)) else {
                    throw Rejection.invalidLinkTarget
                }
                var target = Data()
                let receipt = try verifyMember(i, checkCancellation: checkCancellation) { chunk in
                    target.append(contentsOf: chunk)
                }
                guard let decoded = String(data: target, encoding: .utf8),
                      decoded.utf8.elementsEqual(target) else { throw Rejection.invalidLinkTarget }
                receipts.append(receipt)
                entries.append(.init(metadata, target: decoded))
            } else {
                receipts.append(try verify(i, checkCancellation: checkCancellation))
                entries.append(.init(metadata))
            }
        }
        try checkCancellation()
        let graph = try ArchiveContainedLinkPolicy.plan(entries, limits: limits)
        try checkCancellation()
        return VerifiedPlan(receipts: receipts, graph: graph)
    }

    /// Staged file bytes, not a byte-for-byte reconstruction of filesystem
    /// metadata. Modes are deliberately non-executable; extended attributes,
    /// resource forks and AppleDouble application are not preserved.
    struct StagedTree: Sendable {
        let root: URL
        let evidence: VerifiedPlan
        var preservesCodeSignatureMetadata: Bool { false }
    }

    /// The consumer receives a complete tree only after all content and link
    /// checks succeed. The temporary root is removed on success or error;
    /// a URL returned by the consumer no longer identifies a staged tree.
    /// No public UI, installation, launch or execution is performed here.
    func withStagedTree<T>(checkCancellation: () throws -> Void = { try Task.checkCancellation() },
                           inspect: (StagedTree) throws -> T) throws -> T {
        let verified = try verifiedPlan(checkCancellation: checkCancellation)
        guard verified.receipts.count <= 20_000, verified.graph.expandedBytes <= 2 << 30,
              verified.graph.entries.count == index.members.count
        else { throw Rejection.stagingLimit }
        try checkCancellation()
        let stage = try PrivateStage()
        defer { stage.closeRoot() }
        let result: Result<T, Error>
        do {
            try materialize(verified, into: stage, checkCancellation: checkCancellation)
            result = .success(try inspect(.init(root: stage.url, evidence: verified)))
        } catch { result = .failure(error) }
        try stage.cleanup()
        return try result.get()
    }

    /// Same scoped staging lifetime while the existing async bundle
    /// analyzer reads its evidence. Return snapshots, not live file handles.
    func withStagedTreeAsync<T: Sendable>(
        inspect: @Sendable (StagedTree) async throws -> T
    ) async throws -> T {
        let checked = try verifiedPlan()
        guard checked.receipts.count <= 20_000, checked.graph.expandedBytes <= 2 << 30,
              checked.graph.entries.count == index.members.count
        else { throw Rejection.stagingLimit }
        try Task.checkCancellation()
        let stage = try PrivateStage()
        defer { stage.closeRoot() }
        let result: Result<T, Error>
        do {
            try materialize(checked, into: stage, checkCancellation: { try Task.checkCancellation() })
            result = .success(try await inspect(.init(root: stage.url, evidence: checked)))
        } catch { result = .failure(error) }
        try stage.cleanup()
        return try result.get()
    }

    private func materialize(_ verified: VerifiedPlan, into stage: PrivateStage,
                             checkCancellation: () throws -> Void) throws {
        // No symlink exists during any file creation. Every parent is
        // opened relative to the owned root FD; no path follows a link.
        for i in index.members.indices {
            try checkCancellation()
            let entry = verified.graph.entries[i].metadata
            switch entry.kind {
            case .directory:
                try stage.directory(entry.path)
            case .regularFile:
                try stage.file(entry.path, size: entry.expandedBytes) { descriptor in
                    let receipt = try verifyMember(i, checkCancellation: checkCancellation) {
                        try PrivateStage.writeAll($0, to: descriptor)
                    }
                    guard receipt == verified.receipts[i] else { throw Rejection.stagingIO }
                }
            case .symbolicLink: break
            case .unsupported: throw Rejection.stagingIO
            }
        }
        // Materialize the link parents before *any* symlink. The
        // validated graph guarantees all leaf paths are distinct.
        for link in verified.graph.links {
            try checkCancellation()
            try stage.linkParent(link.path)
        }
        for link in verified.graph.links {
            try checkCancellation()
            try stage.link(link)
        }
        try checkCancellation()
    }

    /// Owner-only ephemeral staging; descriptor-relative no-follow opens and
    /// exclusively created leaves. This is not a sandbox against processes
    /// already running as the same user or a consumer that mutates the tree.
    private final class PrivateStage {
        let url: URL
        let root: Int32

        init() throws {
            let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            var template = Array(directory.appendingPathComponent("AppAnatomy-archive-XXXXXX").path.utf8CString)
            guard mkdtemp(&template) != nil else { throw Rejection.stagingIO }
            url = URL(fileURLWithPath: String(decoding: template.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self),
                      isDirectory: true)
            root = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard root >= 0 else {
                _ = rmdir(url.path)
                throw Rejection.stagingIO
            }
            do { try Self.checkDirectory(root) }
            catch {
                Darwin.close(root)
                _ = rmdir(url.path)
                throw error
            }
        }

        func closeRoot() { Darwin.close(root) }

        private static func checkDirectory(_ fd: Int32) throws {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
                  info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o7777 == 0o700
            else { throw Rejection.stagingIO }
        }

        /// All components originate from the verified graph, never a caller's
        /// path. Re-open each ancestor relative to a validated directory.
        private func withDirectory<T>(_ parts: ArraySlice<String>, create: Bool,
                                      _ body: (Int32) throws -> T) throws -> T {
            var fd = fcntl(root, F_DUPFD_CLOEXEC, 0)
            guard fd >= 0 else { throw Rejection.stagingIO }
            defer { Darwin.close(fd) }
            for part in parts {
                if create, mkdirat(fd, part, 0o700) != 0, errno != EEXIST {
                    throw Rejection.stagingIO
                }
                let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw Rejection.stagingIO }
                Darwin.close(fd)
                fd = next
                try Self.checkDirectory(fd)
            }
            return try body(fd)
        }

        private func components(_ path: String) -> [String] {
            path.split(separator: "/").map(String.init)
        }

        func directory(_ path: String) throws {
            try withDirectory(components(path)[...], create: true) { _ in }
        }

        func linkParent(_ path: String) throws {
            try withDirectory(components(path).dropLast(), create: true) { _ in }
        }

        func file(_ path: String, size: UInt64, writing: (Int32) throws -> Void) throws {
            let parts = components(path)
            guard let leaf = parts.last else { throw Rejection.stagingIO }
            try withDirectory(parts.dropLast(), create: true) { parent in
                let fd = openat(parent, leaf, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard fd >= 0 else { throw Rejection.stagingIO }
                var closed = false
                defer { if !closed { Darwin.close(fd) } }
                try writing(fd)
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
                      info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o7777 == 0o600,
                      info.st_nlink == 1, info.st_size >= 0, UInt64(info.st_size) == size
                else { throw Rejection.stagingIO }
                let status = Darwin.close(fd)
                closed = true
                guard status == 0 else { throw Rejection.stagingIO }
            }
        }

        static func writeAll(_ chunk: UnsafeRawBufferPointer, to fd: Int32) throws {
            guard !chunk.isEmpty, let base = chunk.baseAddress else { return }
            var offset = 0
            while offset < chunk.count {
                let written = Darwin.write(fd, base.advanced(by: offset), chunk.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw Rejection.stagingIO }
                offset += written
            }
        }

        func link(_ link: ArchiveContainedLinkPolicy.Link) throws {
            let parts = components(link.path)
            guard let leaf = parts.last else { throw Rejection.stagingIO }
            try withDirectory(parts.dropLast(), create: false) { parent in
                guard symlinkat(link.rawTarget, parent, leaf) == 0 else { throw Rejection.stagingIO }
            }
        }

        func cleanup() throws {
            // Refuse to delete a differently identified replacement root.
            var opened = stat(), named = stat()
            guard fstat(root, &opened) == 0, lstat(url.path, &named) == 0,
                  opened.st_dev == named.st_dev, opened.st_ino == named.st_ino,
                  named.st_mode & S_IFMT == S_IFDIR else { throw Rejection.stagingCleanup }
            do { try FileManager.default.removeItem(at: url) }
            catch { throw Rejection.stagingCleanup }
            guard lstat(url.path, &named) != 0, errno == ENOENT else { throw Rejection.stagingCleanup }
        }
    }

    private func verifyMember(_ memberIndex: Int, checkCancellation: () throws -> Void,
                              collect: ((UnsafeRawBufferPointer) throws -> Void)?) throws -> Receipt {
        try checkCancellation()
        guard index.members.indices.contains(memberIndex) else { throw Rejection.invalidMember }
        let member = index.members[memberIndex]
        let expected = member.metadata.expandedBytes
        var checksum = crc32(0, nil, 0)
        var hash = SHA256()
        var produced: UInt64 = 0

        func account(_ chunk: UnsafeRawBufferPointer) throws {
            guard UInt64(chunk.count) <= expected - produced else { throw Rejection.byteCountMismatch }
            checksum = crc32(checksum, chunk.bindMemory(to: UInt8.self).baseAddress, uInt(chunk.count))
            hash.update(bufferPointer: chunk)
            produced += UInt64(chunk.count)
            try collect?(chunk)
        }

        try bytes.withUnsafeBytes { raw in
            let compressed = UnsafeRawBufferPointer(rebasing: raw[member.compressedRange])
            if member.method == 0 {
                for start in stride(from: 0, to: compressed.count, by: Self.chunkSize) {
                    try checkCancellation()
                    let end = min(start + Self.chunkSize, compressed.count)
                    try account(UnsafeRawBufferPointer(rebasing: compressed[start..<end]))
                }
                return
            }
            // ZIP method 8 uses raw RFC 1951, not a zlib or gzip wrapper.
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION,
                                Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw Rejection.invalidStream
            }
            defer { inflateEnd(&stream) }
            let input = compressed.bindMemory(to: UInt8.self)
            var cursor = 0
            var output = [UInt8](repeating: 0, count: Self.chunkSize)
            while true {
                try checkCancellation()
                if stream.avail_in == 0 && cursor < input.count {
                    let count = min(Self.chunkSize, input.count - cursor)
                    guard let base = input.baseAddress else { throw Rejection.invalidStream }
                    stream.next_in = UnsafeMutablePointer(mutating: base.advanced(by: cursor))
                    stream.avail_in = uInt(count)
                    cursor += count
                }
                // Permit exactly one byte beyond the promised size to detect
                // excess expansion, without buffering an unbounded payload.
                let capacity = Int(min(UInt64(Self.chunkSize), expected - produced + 1))
                let before = stream.avail_in
                let result = try output.withUnsafeMutableBufferPointer { buffer -> Int32 in
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = uInt(capacity)
                    let code = inflate(&stream, Z_NO_FLUSH)
                    let count = capacity - Int(stream.avail_out)
                    stream.next_out = nil
                    if count > 0 {
                        try account(UnsafeRawBufferPointer(start: buffer.baseAddress, count: count))
                    }
                    return code
                }
                if result == Z_STREAM_END {
                    guard stream.avail_in == 0, cursor == input.count else { throw Rejection.trailingInput }
                    break
                }
                guard result == Z_OK, before != stream.avail_in || stream.avail_out != uInt(capacity) else {
                    throw Rejection.invalidStream
                }
            }
        }
        try checkCancellation()
        guard produced == expected else { throw Rejection.byteCountMismatch }
        guard UInt32(checksum) == member.crc32 else { throw Rejection.crcMismatch }
        return Receipt(path: member.metadata.path, byteCount: produced,
                       sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
}
