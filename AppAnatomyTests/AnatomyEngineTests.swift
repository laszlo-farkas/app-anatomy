import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class AnatomyEngineTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func thin(cpu: UInt32 = 0x0100000c) -> Data {
        var data = Data([0xcf, 0xfa, 0xed, 0xfe])
        for value: UInt32 in [cpu, 0, 2, 0, 0, 0, 0] {
            data.append(contentsOf: (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        return data
    }

    func testThinAndNonMachO() throws {
        let url = try temporaryDirectory().appendingPathComponent("binary")
        try thin().write(to: url)
        XCTAssertEqual(try MachOInspector.architectures(at: url), ["arm64"])
        try Data("#!/bin/sh".utf8).write(to: url)
        XCTAssertEqual(try MachOInspector.architectures(at: url), [])
        try thin().prefix(12).write(to: url)
        XCTAssertThrowsError(try MachOInspector.architectures(at: url))
    }

    func testUniversalAndInvalidSlice() throws {
        let url = try temporaryDirectory().appendingPathComponent("universal")
        var data = Data()
        for value: UInt32 in [0xcafebabe, 2, 0x0100000c, 0, 48, 32, 0, 0x01000007, 0, 80, 32, 0] {
            data.append(contentsOf: (0..<4).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        data.append(thin())
        data.append(thin(cpu: 0x01000007))
        try data.write(to: url)
        XCTAssertEqual(try MachOInspector.architectures(at: url), ["arm64", "x86_64"])
        try data.prefix(90).write(to: url)
        XCTAssertThrowsError(try MachOInspector.architectures(at: url))
    }

    func testUniversalStaticArchiveIsNotReportedAsMalformedMachO() throws {
        let root = try temporaryDirectory()
        let archive = root.appendingPathComponent("libFixture.a")
        var data = Data()
        for value: UInt32 in [0xcafebabe, 1, 0x0100000c, 0, 28, 8, 0] {
            data.append(contentsOf: (0..<4).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        data.append(Data("!<arch>\n".utf8))
        try data.write(to: archive)
        let report = try AnatomyEngine().inspect(at: root)
        XCTAssertTrue(report.issues.isEmpty)
        XCTAssertEqual(report.root.children?.first?.kind, .staticLibrary)
        XCTAssertEqual(report.root.children?.first?.architectures, ["arm64"])
        XCTAssertTrue(try MachOInspector.details(at: archive).slices.isEmpty)
    }

    func testStaticArchiveRecognitionUsesHeaderInsteadOfFilename() throws {
        let root = try temporaryDirectory()
        for name in ["libFixture.a", "RenamedArchive"] {
            try Data("!<arch>\n".utf8).write(to: root.appendingPathComponent(name))
        }
        try Data("ordinary text".utf8).write(to: root.appendingPathComponent("NotAnArchive.a"))
        let report = try AnatomyEngine().inspect(at: root)
        XCTAssertTrue(report.issues.isEmpty)
        XCTAssertEqual(report.root.components.filter { $0.kind == .staticLibrary }.count, 2)
        XCTAssertTrue(report.root.components.allSatisfy { $0.architectures.isEmpty })
        XCTAssertEqual(report.root.children?.first { $0.url.lastPathComponent == "NotAnArchive.a" }?.kind, .file)
    }

    func testTreeIncludesHiddenFilesAndDoesNotFollowLinks() throws {
        let root = try temporaryDirectory()
        let framework = root.appendingPathComponent("Contents/Frameworks/Test.framework")
        try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
        try thin().write(to: framework.appendingPathComponent("Test"))
        try Data([1, 2, 3]).write(to: root.appendingPathComponent(".hidden"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("cycle"), withDestinationURL: root)
        let report = try AnatomyEngine().inspect(at: root)
        XCTAssertEqual(report.root.bytes, 35)
        XCTAssertEqual(report.fileCount, 2)
        XCTAssertTrue(report.issues.isEmpty)
        XCTAssertEqual(report.root.components.filter { $0.kind == .framework }.count, 1)
        XCTAssertEqual(report.root.children?.first { $0.id == "cycle" }?.kind, .symbolicLink)
    }

    func testLimitsAndMissingRoot() throws {
        let root = try temporaryDirectory()
        try Data([1]).write(to: root.appendingPathComponent("file"))
        XCTAssertFalse(try AnatomyEngine(maximumNodes: 1).inspect(at: root).issues.isEmpty)
        XCTAssertThrowsError(try AnatomyEngine().inspect(at: root.appendingPathComponent("missing")))
    }

    func testExactNodeBudgetDoesNotMarkCompleteTreePartial() throws {
        let root = try temporaryDirectory()
        XCTAssertTrue(try AnatomyEngine(maximumNodes: 1).inspect(at: root).issues.isEmpty)
        let folder = root.appendingPathComponent("Nested")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appendingPathComponent("file"))
        let complete = try AnatomyEngine(maximumNodes: 3).inspect(at: root)
        XCTAssertTrue(complete.issues.isEmpty)
        XCTAssertEqual(complete.fileCount, 1)
        let partial = try AnatomyEngine(maximumNodes: 2).inspect(at: root)
        XCTAssertEqual(partial.issues.count, 1)
        XCTAssertEqual(partial.fileCount, 0)
    }

    func testExecutableScriptAndDepthLimit() throws {
        let root = try temporaryDirectory()
        let directory = root.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("Launcher")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let report = try AnatomyEngine().inspect(at: root)
        XCTAssertEqual(report.root.components.first?.kind, .executable)
        XCTAssertEqual(report.root.components.first?.architectures, [])
        let limited = try AnatomyEngine(maximumDepth: 0).inspect(at: root)
        XCTAssertFalse(limited.issues.isEmpty)
        XCTAssertTrue(limited.root.children?.isEmpty == true)
    }

    func testCancellation() async throws {
        let root = try temporaryDirectory()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try AnatomyEngine().inspect(at: root)
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
    }
}
