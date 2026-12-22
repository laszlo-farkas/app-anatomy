import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class ArchiveZIPIndexTests: XCTestCase {
    typealias Z = ArchiveZIPIndex
    private struct Fixture {
        var bytes = Data()
        var central: [Int] = []
        var local: [Int] = []
        var end = 0
    }

    private func archive(_ names: [String] = ["Fixture.app/Contents/Info.plist"],
                         descriptor: Int = 0, mode: UInt16 = 0x81a4,
                         extra: [UInt8] = [], comment: [UInt8] = []) -> Fixture {
        func le16(_ v: UInt16) -> Data { Data([UInt8(truncatingIfNeeded: v), UInt8(v >> 8)]) }
        func le32(_ v: UInt32) -> Data { le16(UInt16(truncatingIfNeeded: v)) + le16(UInt16(v >> 16)) }
        var result = Fixture()
        var records: [Data] = []
        let payload = Data([65, 66, 67])
        let crc: UInt32 = 0xa3830348
        let flags: UInt16 = descriptor == 0 ? 0x0800 : 0x0808
        for name in names {
            let path = Data(name.utf8)
            result.local.append(result.bytes.count)
            result.bytes += le32(0x04034b50) + le16(20) + le16(flags) + le16(0)
            result.bytes += le32(0)
            result.bytes += le32(descriptor == 0 ? crc : 0)
            result.bytes += le32(descriptor == 0 ? 3 : 0) + le32(descriptor == 0 ? 3 : 0)
            result.bytes += le16(UInt16(path.count)) + le16(UInt16(extra.count))
            result.bytes += path + Data(extra) + payload
            if descriptor != 0 {
                if descriptor == 16 { result.bytes += le32(0x08074b50) }
                result.bytes += le32(crc) + le32(3) + le32(3)
            }
            var c = le32(0x02014b50) + le16(0x0314) + le16(20) + le16(flags) + le16(0)
            c += le32(0) + le32(crc) + le32(3) + le32(3)
            c += le16(UInt16(path.count)) + le16(UInt16(extra.count)) + le16(0) + le16(0) + le16(0)
            c += le32(UInt32(mode) << 16) + le32(UInt32(result.local.last!))
            c += path + Data(extra)
            records.append(c)
        }
        let directoryStart = result.bytes.count
        for record in records {
            result.central.append(result.bytes.count)
            result.bytes += record
        }
        result.end = result.bytes.count
        result.bytes += le32(0x06054b50) + le16(0) + le16(0)
        result.bytes += le16(UInt16(names.count)) + le16(UInt16(names.count))
        result.bytes += le32(UInt32(result.end - directoryStart)) + le32(UInt32(directoryStart))
        result.bytes += le16(UInt16(comment.count)) + Data(comment)
        return result
    }

    func testStoredNamesAndExactPayload() throws {
        for descriptor in [0, 12, 16] {
            let fixture = archive(descriptor: descriptor, comment: [65, 66])
            let index = try Z.parse(fixture.bytes)
            let member = try XCTUnwrap(index.members.first)
            XCTAssertEqual(index.expandedBytes, 3)
            XCTAssertEqual(member.metadata.path, "Fixture.app/Contents/Info.plist")
            XCTAssertEqual(member.crc32, 0xa3830348)
            XCTAssertEqual(fixture.bytes.subdata(in: member.compressedRange), Data("ABC".utf8))
        }
    }

    func testNonzeroDataIndexUsesArchiveRelativeOffsets() throws {
        let f = archive(descriptor: 16)
        let wrapped = Data([ 0, 0, 0 ]) + f.bytes
        let slice = wrapped[3...]
        XCTAssertEqual(slice.startIndex, 3)
        XCTAssertEqual(try Z.parse(slice), try Z.parse(f.bytes))
        XCTAssertEqual(Z.maximumArchiveBytes, 256 << 20)
        XCTAssertThrowsError(try Z.parse(f.bytes, archiveByteLimit: Z.maximumArchiveBytes + 1))
    }

    func testRejectsTruncationAtEveryBoundaryAndTrailingBytes() {
        let f = archive(descriptor: 16)
        for length in 0..<f.bytes.count {
            XCTAssertThrowsError(try Z.parse(Data(f.bytes.prefix(length))), "Prefix length \(length)")
        }
        XCTAssertThrowsError(try Z.parse(f.bytes + Data([0])))
    }

    func testLocalDirectoryAndDescriptorConsistency() {
        let f = archive(descriptor: 16)
        for offset in [4, 6, 8, 10, 14, 18, 22, 26, 30, f.central[0] - 8] {
            var bytes = f.bytes
            bytes[offset] ^= 0x01
            XCTAssertThrowsError(try Z.parse(bytes), "Modified byte \(offset)")
        }
    }

    func testRejectsOffsetAliasingAndOverlappingRecords() {
        let f = archive(["a", "b"])
        var overlap = f.bytes
        overlap[f.central[1] + 42] = 0
        XCTAssertThrowsError(try Z.parse(overlap))
        var gap = f.bytes
        gap[f.central[1] + 42] += 1
        XCTAssertThrowsError(try Z.parse(gap))
    }

    func testRejectsTraversalAndCaseAliases() {
        for names in [["../outside"], ["Fixture.app/Info", "fixture.app/Other"], ["a", "a/b"]] {
            XCTAssertThrowsError(try Z.parse(archive(names).bytes))
        }
    }

    func testRejectsUnsupportedFeaturesAndAmbiguousNames() {
        let f = archive()
        for (offset, mask): (Int, UInt8) in [(f.central[0] + 8, 1),
                                            (f.central[0] + 10, 7),
                                            (f.end + 4, 1)] {
            var bad = f.bytes
            bad[offset] ^= mask
            XCTAssertThrowsError(try Z.parse(bad))
        }
        for extra: [UInt8] in [[1, 0, 0, 0], [0x75, 0x70, 0, 0], [0x55, 0x58, 2, 0, 1]] {
            XCTAssertThrowsError(try Z.parse(archive(extra: extra).bytes))
        }
        XCTAssertThrowsError(try Z.parse(archive(mode: 0x21a4).bytes))
    }

    func testSymbolicLinkIdentifiedButNeverResolved() throws {
        let f = archive(["Fixture.app/Link"], mode: 0xa1ff)
        let index = try Z.parse(f.bytes)
        XCTAssertEqual(index.members.first?.metadata.kind, .symbolicLink)
        XCTAssertEqual(index.members.first?.metadata.expandedBytes, 3)
    }

    func testResourceLimits() throws {
        let f = archive(["a", "b"])
        XCTAssertThrowsError(try Z.parse(f.bytes, limits: .init(entries: 1)))
        XCTAssertThrowsError(try Z.parse(f.bytes, limits: .init(perFileBytes: 2)))
        XCTAssertThrowsError(try Z.parse(f.bytes, limits: .init(totalBytes: 5)))
        XCTAssertThrowsError(try Z.parse(f.bytes, archiveByteLimit: f.bytes.count - 1))
        XCTAssertEqual(try Z.parse(f.bytes).members.count, 2)
    }

    func testPayloadCRCNotYetVerified() throws {
        let fixture = archive()
        let member = try XCTUnwrap(Z.parse(fixture.bytes).members.first)
        var corrupted = fixture.bytes
        corrupted[member.compressedRange.lowerBound] ^= 1
        // Explicit boundary: this stage checks headers, never claims payload integrity.
        XCTAssertEqual(try Z.parse(corrupted).members.first?.crc32, member.crc32)
    }
}
