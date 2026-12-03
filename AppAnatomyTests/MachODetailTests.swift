import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// What the parser does when the file lies about itself.
///
/// Every structure here is one a hostile or simply broken file can contain. The requirement is
/// not that the analysis succeeds — it is that the parser refuses, in bounded time, without
/// reading outside the region it was given and without allocating on a number the file supplied.
final class MachODetailTests: XCTestCase {
    private func url(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        return url
    }

    private func valid() -> Data {
        var fixture = MachOFixture()
        fixture.add(MachOFixture.buildVersion(minimum: 0x001a0000, sdk: 0x001a0500))
        fixture.add(MachOFixture.dylib("/usr/lib/libSystem.B.dylib"))
        fixture.add(MachOFixture.segment("__TEXT", fileSize: 0x1000, protection: 5, sections: ["__text"]))
        return fixture.data()
    }

    func testValidFixtureParses() throws {
        let target = try url(valid())
        defer { try? FileManager.default.removeItem(at: target) }
        let slice = try XCTUnwrap(try MachOInspector.details(at: target).slices.first)
        XCTAssertEqual(slice.architecture, "arm64")
        XCTAssertEqual(slice.minimumOS, "26.0")
        XCTAssertEqual(slice.sdk, "26.5")
        XCTAssertEqual(slice.platform, "macOS")
        XCTAssertEqual(slice.dependencies.first?.installName, "/usr/lib/libSystem.B.dylib")
    }

    /// Each case replaces one field of a valid file with a value it cannot honour.
    func testMalformedStructuresAreRefused() throws {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: target) }

        func reject(_ description: String, _ transform: (inout Data) -> Void) throws {
            var data = valid()
            transform(&data)
            try data.write(to: target)
            XCTAssertThrowsError(try MachOInspector.details(at: target), description)
        }

        try reject("A file that ends mid-command cannot be parsed") { $0 = $0.prefix($0.count - 1) }
        try reject("A zero-length command would loop forever") {
            $0.replaceSubrange(36..<40, with: MachOFixture.words([0]))
        }
        try reject("A command longer than the region it sits in") {
            $0.replaceSubrange(36..<40, with: MachOFixture.words([0xffff]))
        }
        try reject("A command size that is not a whole number of words") {
            $0.replaceSubrange(36..<40, with: MachOFixture.words([25]))
        }
        try reject("More commands than the declared bytes hold") {
            $0.replaceSubrange(16..<20, with: MachOFixture.words([64]))
        }
        try reject("Fewer commands than the declared bytes hold") {
            $0.replaceSubrange(16..<20, with: MachOFixture.words([1]))
        }
        try reject("Command bytes beyond the end of the file") {
            $0.replaceSubrange(20..<24, with: MachOFixture.words([0x00ff_0000]))
        }
        try reject("A load command count no file could hold") {
            $0.replaceSubrange(16..<20, with: MachOFixture.words([0xffff_ffff]))
        }
        try reject("A string offset outside its own command") {
            // The dylib command's name offset, which points past the command's last byte.
            let dylib = 32 + 24
            $0.replaceSubrange((dylib + 8)..<(dylib + 12), with: MachOFixture.words([0xfff0]))
        }
    }

    /// A segment may not claim more sections than its own command has room for.
    func testSectionCountIsBoundedByTheCommand() throws {
        var fixture = MachOFixture()
        var segment = MachOFixture.segment("__TEXT", sections: ["__text"])
        segment.replaceSubrange(64..<68, with: MachOFixture.words([4096]))
        fixture.add(segment)
        let target = try url(fixture.data())
        defer { try? FileManager.default.removeItem(at: target) }
        XCTAssertThrowsError(try MachOInspector.details(at: target))
    }

    /// A universal header whose table points outside the file must be refused before any read.
    func testFatHeaderBoundsAreChecked() throws {
        var fixture = MachOFixture()
        fixture.add(MachOFixture.buildVersion(minimum: 0x000d0000, sdk: 0x000d0000))
        var data = MachOFixture.universal([(0x0100000c, 0, fixture.data())])
        data.replaceSubrange(16..<20, with: MachOFixture.bigWords([0x00ff_0000]))
        let target = try url(data)
        defer { try? FileManager.default.removeItem(at: target) }
        XCTAssertThrowsError(try MachOInspector.header(at: target))
        XCTAssertThrowsError(try MachOInspector.details(at: target))

        var empty = MachOFixture.universal([(0x0100000c, 0, fixture.data())])
        empty.replaceSubrange(4..<8, with: MachOFixture.bigWords([0]))
        try empty.write(to: target)
        XCTAssertThrowsError(try MachOInspector.header(at: target))
    }

    /// Corruption anywhere in a valid file must end in an answer or an error, never a crash.
    func testMutatedFilesAreSurvived() throws {
        let original = valid()
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: target) }
        // A fixed sequence, so a failure can be reproduced from the test alone.
        var seed: UInt64 = 0x5eed_1234
        func next() -> UInt64 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return seed >> 16
        }
        for _ in 0..<400 {
            var data = original
            for _ in 0..<(1 + Int(next() % 4)) {
                let index = Int(next() % UInt64(data.count))
                data[index] = UInt8(next() % 256)
            }
            if next() % 4 == 0 { data = data.prefix(Int(next() % UInt64(data.count))) }
            try data.write(to: target)
            // Either answer is acceptable. Hanging, crashing or reading out of bounds is not.
            _ = try? MachOInspector.details(at: target)
            _ = try? MachOInspector.header(at: target)
        }
    }
}
