import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The whole-snapshot path against the real kernel, exercised on this test process so that no
/// installed application is involved.
///
/// `OpenFileReadingTests` covers one process at a time; these are the two facts that only show
/// up in a full snapshot — that a closed file leaves it, and that an empty population is an
/// answer rather than an error.
final class OpenFileInspectorTests: XCTestCase {
    private func currentProcess() -> RunningProcess {
        RunningProcess(
            identity: ProcessIdentity(pid: getpid(), startedAt: Date()),
            parentID: getppid(), name: "tests",
            executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0]),
            component: "tests", classification: .main)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    /// A closed file must not linger: the snapshot is of this moment, not of history.
    ///
    /// Matched by filesystem object rather than by path, because the object is what the model
    /// identifies — the path is only how it was reached.
    func testAClosedFileLeavesTheNextSnapshot() throws {
        let directory = try temporaryDirectory()
        let file = directory.appendingPathComponent("transient.bin")
        try Data("x".utf8).write(to: file)
        let path = file.canonicalPath

        let handle = try FileHandle(forReadingFrom: file)
        func object() throws -> FileObjectIdentity? {
            try OpenFileInspector()
                .snapshot(for: [currentProcess()], bundleURL: directory)
                .objects.first { $0.observedPaths.contains { $0.path == path } }?.object
        }

        let whileOpen = try XCTUnwrap(try object(), "The file this process just opened must be listed.")
        try handle.close()
        XCTAssertNil(try object(), "Once closed, it is not in the next snapshot.")
        XCTAssertNotEqual(whileOpen.inode, 0, "It really was identified while it was open.")
    }

    /// An application with nothing running is not an application with nothing open.
    func testAnEmptyProcessPopulationIsASnapshotWithNoSubjectRatherThanAnError() throws {
        let snapshot = try OpenFileInspector()
            .snapshot(for: [], bundleURL: URL(fileURLWithPath: "/Applications"))
        XCTAssertTrue(snapshot.objects.isEmpty)
        XCTAssertTrue(snapshot.readings.isEmpty,
                      "No per-process absence is manufactured where there was no process.")
        XCTAssertFalse(snapshot.hasRunningProcesses)
        XCTAssertEqual(snapshot.coverage.discoveredProcessCount, 0)
        XCTAssertEqual(snapshot.coverage.extent, .none)
    }

    /// One object opened twice is one object and two descriptors, read from the real kernel.
    func testOneFileHeldOnTwoDescriptorsIsOneObjectWithTwoObservations() throws {
        let directory = try temporaryDirectory()
        let file = directory.appendingPathComponent("shared.bin")
        try Data("shared".utf8).write(to: file)
        let path = file.canonicalPath

        let first = try FileHandle(forReadingFrom: file)
        let second = try FileHandle(forReadingFrom: file)
        defer { try? first.close(); try? second.close() }

        let snapshot = try OpenFileInspector()
            .snapshot(for: [currentProcess()], bundleURL: directory)
        let matches = snapshot.objects.filter { $0.observedPaths.contains { $0.path == path } }
        XCTAssertEqual(matches.count, 1, "Two descriptors on one file are one object.")
        XCTAssertEqual(matches.first?.descriptorCount, 2, "And two observations of it.")
        XCTAssertEqual(matches.first?.processCount, 1)
    }
}
