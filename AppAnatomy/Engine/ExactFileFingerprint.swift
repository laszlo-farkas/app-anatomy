import CryptoKit
import Darwin
import Foundation

/// A SHA-256 of one selected regular file, not a component-tree digest.
/// Descriptor-relative traversal rejects symlink components, special files,
/// replacement and partial reads. No network or execution occurs here.
enum ExactFileFingerprint {
    struct Subject: Hashable, Sendable {
        let root: URL
        let file: URL
        let inspectionDate: Date
        fileprivate let components: [String]

        static func installed(selected: URL?, reportRoot: URL, node: AnatomyNode,
                              inspectionDate: Date) -> Self? {
            guard let selected, selected.isFileURL, reportRoot.isFileURL, node.url.isFileURL,
                  [selected, reportRoot, node.url].allSatisfy({ ($0.host ?? "").isEmpty }),
                  selected.standardizedFileURL == reportRoot.standardizedFileURL,
                  selected.pathExtension.lowercased() == "app",
                  [.file, .executable, .library, .staticLibrary].contains(node.kind),
                  node.children == nil, inspectionDate.timeIntervalSinceReferenceDate.isFinite
            else { return nil }
            let root = selected.standardizedFileURL, child = node.url.standardizedFileURL
            let parts = node.id.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard (1...64).contains(parts.count),
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\u{0}") }),
                  child.path == root.path + "/" + parts.joined(separator: "/") else { return nil }
            return .init(root: root, file: child, inspectionDate: inspectionDate, components: parts)
        }
    }

    fileprivate struct Identity: Equatable, Sendable {
        let device: Int32
        let inode: UInt64
        let mode: UInt16
        let bytes: Int64
        let msec: Int
        let mnsec: Int
        let csec: Int
        let cnsec: Int
        init(_ value: stat) {
            device = value.st_dev; inode = value.st_ino; mode = value.st_mode; bytes = value.st_size
            msec = value.st_mtimespec.tv_sec; mnsec = value.st_mtimespec.tv_nsec
            csec = value.st_ctimespec.tv_sec; cnsec = value.st_ctimespec.tv_nsec
        }
    }

    struct Receipt: Equatable, Sendable {
        let id: UUID
        let subject: Subject
        let sha256: String
        let bytes: Int64
        let reviewedAt: Date
        fileprivate let identities: [Identity]

        var virusTotalURL: URL? {
            guard sha256.count == 64, sha256.allSatisfy({ "0123456789abcdef".contains($0) }) else { return nil }
            return URL(string: "https://www.virustotal.com/gui/file/\(sha256)")
        }
    }

    /// One-use, exact receipt-bound authorization. The UI still revalidates
    /// the physical file independently before it opens the external URL.
    struct LookupConsent: Sendable {
        struct Review: Sendable, Equatable {
            fileprivate let id: UUID
            let receipt: Receipt
        }
        private var pending: Review?

        mutating func prepare(_ receipt: Receipt, currentSubject: Subject) -> Review? {
            guard receipt.subject == currentSubject, receipt.virusTotalURL != nil else { return nil }
            let review = Review(id: UUID(), receipt: receipt)
            pending = review
            return review
        }

        mutating func consume(_ review: Review, currentReceipt: Receipt,
                              currentSubject: Subject) -> URL? {
            guard pending == review, review.receipt == currentReceipt,
                  currentReceipt.subject == currentSubject else { return nil }
            pending = nil
            return review.receipt.virusTotalURL
        }

        mutating func invalidate() { pending = nil }
    }

    enum Failure: LocalizedError {
        case unavailable, changed, exceedsLimit
        var errorDescription: String? {
            switch self {
            case .unavailable: "An exact regular file inside the selected application could not be read safely."
            case .changed: "The selected file or its enclosing path changed. Compute a new fingerprint."
            case .exceedsLimit: "The file exceeds the 4 GiB hashing limit."
            }
        }
    }

    private struct Chain {
        let descriptors: [Int32]
        let identities: [Identity]
        var file: Int32 { descriptors.last! }

        func stillCurrent(_ subject: Subject) -> Bool {
            var path = stat()
            guard lstat(subject.root.path, &path) == 0, Identity(path) == identities[0] else { return false }
            for index in descriptors.indices {
                var current = stat()
                guard fstat(descriptors[index], &current) == 0,
                      Identity(current) == identities[index] else { return false }
                if index > 0 {
                    guard fstatat(descriptors[index-1], subject.components[index-1], &path, AT_SYMLINK_NOFOLLOW) == 0,
                          Identity(path) == identities[index] else { return false }
                }
            }
            return true
        }
    }

    private static func withChain<T>(_ subject: Subject, perform: (Chain) throws -> T) throws -> T {
        try Task.checkCancellation()
        var descriptors: [Int32] = [], identities: [Identity] = []
        defer { descriptors.reversed().forEach { _ = close($0) } }
        let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let root = open(subject.root.path, flags | O_DIRECTORY)
        guard root >= 0 else { throw Failure.unavailable }
        descriptors.append(root)
        var info = stat()
        guard fstat(root, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Failure.unavailable }
        identities.append(.init(info))
        for (index, part) in subject.components.enumerated() {
            try Task.checkCancellation()
            let last = index == subject.components.count - 1
            // Reject special files before opening them and compare to the
            // descriptor afterward. Do not follow links or read a file with
            // another hard-link alias outside the inspected path.
            var expected = stat()
            guard fstatat(descriptors.last!, part, &expected, AT_SYMLINK_NOFOLLOW) == 0,
                  expected.st_mode & S_IFMT == (last ? S_IFREG : S_IFDIR),
                  !last || expected.st_nlink == 1 else { throw Failure.unavailable }
            let child = openat(descriptors.last!, part, last ? flags : (flags | O_DIRECTORY))
            guard child >= 0 else { throw Failure.unavailable }
            descriptors.append(child)
            guard fstat(child, &info) == 0, Identity(info) == Identity(expected),
                  !last || info.st_nlink == 1 else { throw Failure.changed }
            identities.append(.init(info))
        }
        let chain = Chain(descriptors: descriptors, identities: identities)
        guard chain.stillCurrent(subject) else { throw Failure.changed }
        return try perform(chain)
    }

    static func compute(_ subject: Subject, maximumBytes: Int64 = BundleContentHash.maximumFileBytes) throws -> Receipt {
        guard maximumBytes >= 0, maximumBytes <= BundleContentHash.maximumFileBytes else { throw Failure.exceedsLimit }
        return try withChain(subject) { chain in
            let size = chain.identities.last!.bytes
            guard size >= 0, size <= maximumBytes else { throw Failure.exceedsLimit }
            var hash = SHA256(), total: Int64 = 0
            var buffer = [UInt8](repeating: 0, count: 1 << 20)
            while true {
                try Task.checkCancellation()
                let cap = Int(min(Int64(buffer.count), size - total + 1))
                let count = buffer.withUnsafeMutableBytes { Darwin.read(chain.file, $0.baseAddress, cap) }
                if count < 0 && errno == EINTR { continue }
                guard count >= 0 else { throw Failure.unavailable }
                if count == 0 { break }
                total += Int64(count)
                guard total <= size else { throw Failure.changed }
                hash.update(data: Data(buffer.prefix(count)))
            }
            try Task.checkCancellation()
            guard total == size, chain.stillCurrent(subject) else { throw Failure.changed }
            return .init(id: UUID(), subject: subject,
                         sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(),
                         bytes: total, reviewedAt: Date(), identities: chain.identities)
        }
    }

    /// Cheap, local revalidation of the reviewed descriptor identities.
    /// No new digest is computed or silently substituted at confirmation.
    static func isCurrent(_ receipt: Receipt, subject: Subject) -> Bool {
        guard receipt.subject == subject else { return false }
        return (try? withChain(subject) { chain in
            !Task.isCancelled && chain.identities == receipt.identities && chain.stillCurrent(subject)
        }) == true
    }
}
