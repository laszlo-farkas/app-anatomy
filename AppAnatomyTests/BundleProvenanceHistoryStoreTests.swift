import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class BundleProvenanceHistoryStoreTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let a = BundleProvenanceHistory.Scope(digest: String(repeating: "a", count: 64))
    let b = BundleProvenanceHistory.Scope(digest: String(repeating: "b", count: 64))
    let value = BundleDownloadProvenance(sourceStatus: .recorded, hosts: ["fictional.example"], quarantineStatus: .notRecorded, recordedQuarantineDate: nil)

    private func inFixture(_ body: (URL, URL, BundleProvenanceHistoryStore) throws -> Void) throws {
        let parent = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("provenance-fixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: parent) }
        let directory = parent.appendingPathComponent("private", isDirectory: true)
        try body(parent, directory, .init(directory: directory))
    }

    func testPhysicalMacTemporaryDirectoryAliasDoesNotInvalidateSavedHistory() throws {
        // The native GUI provides a physical /private/tmp path, whereas a
        // command-line URL often uses /tmp. Foundation standardizes the former
        // to the latter after the directory exists. Preserve the exact path.
        let parent = URL(fileURLWithPath: "/private/tmp/provenance-physical-" + UUID().uuidString,
                         isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: parent) }
        let directory = parent.appendingPathComponent("private", isDirectory: true)
        let store = BundleProvenanceHistoryStore(directory: directory)
        XCTAssertTrue(try store.load().entries.isEmpty)
        XCTAssertEqual(try store.record(scope: a, observation: value, explicitlyApproved: true, observedAt: now), .recorded)
        XCTAssertEqual(try store.load().history(for: a).count, 1)
        XCTAssertEqual(try BundleProvenanceHistoryStore(directory: directory).load().history(for: a).count, 1)
        try store.forget(a, explicitlyApproved: true)
        XCTAssertTrue(try store.load().entries.isEmpty)
    }

    func testReadAndDeniedRecordCreateNothing() throws {
        try inFixture { _, dir, store in
            XCTAssertTrue(try store.load().entries.isEmpty)
            XCTAssertEqual(try store.record(scope:a, observation:value, explicitlyApproved:false, observedAt:now), .notApproved)
            XCTAssertEqual(try store.record(scope:a, observation:.unavailable, explicitlyApproved:true, observedAt:now), .unavailable)
            try store.forget(a, explicitlyApproved: true)
            XCTAssertFalse(FileManager.default.fileExists(atPath:dir.path))
        }
    }

    func testPrivateAtomicRoundTripAndScopedForget() throws {
        try inFixture { _, dir, store in
            XCTAssertEqual(try store.record(scope:a, observation:value, explicitlyApproved:true, observedAt:now), .recorded)
            let other = BundleProvenanceHistoryStore(directory:dir)
            XCTAssertEqual(try other.record(scope:b, observation:value, explicitlyApproved:true, observedAt:now.addingTimeInterval(1)), .recorded)
            XCTAssertEqual(try store.record(scope:a, observation:value, explicitlyApproved:true, observedAt:now.addingTimeInterval(2)), .unchanged)
            XCTAssertEqual(try other.load().history(for:a).count, 1)
            XCTAssertEqual(try other.load().history(for:a).first?.lastObserved, now.addingTimeInterval(2))
            let data = dir.appendingPathComponent("observations.json")
            for url in [dir, data, dir.appendingPathComponent("observations.lock")] {
                var st = stat()
                XCTAssertEqual(lstat(url.path,&st), 0)
                XCTAssertEqual(st.st_uid,geteuid())
                XCTAssertEqual(st.st_mode & 0o077,0)
            }
            try store.forget(a, explicitlyApproved:false)
            XCTAssertEqual(try other.load().history(for:a).count,1)
            try store.forget(a, explicitlyApproved:true)
            XCTAssertTrue(try other.load().history(for:a).isEmpty)
            XCTAssertEqual(try other.load().history(for:b).count,1)
            XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath:dir.path)), ["observations.json","observations.lock"])
        }
    }

    func testRefusesSymlinkDirectoryAndDataWithoutChangingTarget() throws {
        try inFixture { parent, dir, store in
            let target = parent.appendingPathComponent("target",isDirectory:true)
            try FileManager.default.createDirectory(at:target,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            try FileManager.default.createSymbolicLink(at:dir,withDestinationURL:target)
            XCTAssertThrowsError(try store.load())
            XCTAssertThrowsError(try store.record(scope:a, observation:value, explicitlyApproved:true, observedAt:now))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:target.path),[])
            try FileManager.default.removeItem(at:dir)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            let outside = parent.appendingPathComponent("outside.json")
            let original = Data("fictional target".utf8)
            try original.write(to:outside)
            try FileManager.default.createSymbolicLink(at:dir.appendingPathComponent("observations.json"),withDestinationURL:outside)
            XCTAssertThrowsError(try store.load())
            XCTAssertThrowsError(try store.record(scope:a, observation:value, explicitlyApproved:true, observedAt:now))
            XCTAssertEqual(try Data(contentsOf:outside),original)
        }
    }

    func testCorruptionAndHeldLockFailClosedWithoutOverwriting() throws {
        try inFixture { _, dir, store in
            XCTAssertEqual(try store.record(scope:a, observation:value, explicitlyApproved:true, observedAt:now), .recorded)
            let lock = open(dir.appendingPathComponent("observations.lock").path,O_RDWR | O_NOFOLLOW)
            XCTAssertGreaterThanOrEqual(lock,0)
            defer { close(lock) }
            XCTAssertEqual(flock(lock,LOCK_EX | LOCK_NB),0)
            XCTAssertThrowsError(try store.record(scope:b, observation:value, explicitlyApproved:true, observedAt:now)) { XCTAssertEqual($0 as? BundleProvenanceHistoryStore.StoreError, .busy) }
            XCTAssertEqual(flock(lock,LOCK_UN),0)
            let data = dir.appendingPathComponent("observations.json")
            let corrupt = Data("bad fixture snapshot".utf8)
            try corrupt.write(to:data)
            XCTAssertThrowsError(try store.load())
            XCTAssertThrowsError(try store.record(scope:b, observation:value, explicitlyApproved:true, observedAt:now))
            XCTAssertThrowsError(try store.forget(a, explicitlyApproved:true))
            XCTAssertEqual(try Data(contentsOf:data),corrupt)
        }
    }
    @MainActor
    func testPrecancelledWriteNeverCreatesHistory() async throws {
        let parent = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("cancelled-provenance-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: parent) }
        let directory = parent.appendingPathComponent("private")
        let store = BundleProvenanceHistoryStore(directory: directory)
        let a = self.a, value = self.value, now = self.now
        let rejected = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try store.record(scope: a, observation: value, explicitlyApproved: true, observedAt: now)
                return false
            } catch is CancellationError { return true }
            catch { return false }
        }.value
        XCTAssertTrue(rejected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    @MainActor
    func testCancellationAfterFsyncBeforeCommitPreservesBothScopesAndCleansTemp() async throws {
        let parent = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("cancelled-commit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: parent) }
        let directory = parent.appendingPathComponent("private")
        let store = BundleProvenanceHistoryStore(directory: directory)
        let a = self.a, b = self.b, value = self.value, now = self.now
        XCTAssertEqual(try store.record(scope: a, observation: value, explicitlyApproved: true, observedAt: now), .recorded)
        XCTAssertEqual(try store.record(scope: b, observation: value, explicitlyApproved: true, observedAt: now), .recorded)
        let data = directory.appendingPathComponent("observations.json")
        let original = try Data(contentsOf: data)
        let cancelled = BundleProvenanceHistoryStore(directory: directory, beforeCommit: {
            withUnsafeCurrentTask { $0?.cancel() }
        })
        let saveRefused = await Task.detached {
            do {
                _ = try cancelled.record(scope: a, observation: value, explicitlyApproved: true,
                                         observedAt: now.addingTimeInterval(60))
                return false
            } catch is CancellationError { return true }
            catch { return false }
        }.value
        XCTAssertTrue(saveRefused)
        XCTAssertEqual(try Data(contentsOf: data), original)
        let clearRefused = await Task.detached {
            do {
                try cancelled.forget(b, explicitlyApproved: true)
                return false
            } catch is CancellationError { return true }
            catch { return false }
        }.value
        XCTAssertTrue(clearRefused)
        XCTAssertEqual(try Data(contentsOf: data), original)
        XCTAssertEqual(try store.load().history(for: a).count, 1)
        XCTAssertEqual(try store.load().history(for: b).count, 1)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)),
                       ["observations.json", "observations.lock"])
        try store.forget(b, explicitlyApproved: true)
        XCTAssertTrue(try store.load().history(for: b).isEmpty)
        XCTAssertEqual(try store.load().history(for: a).count, 1)
    }

}
