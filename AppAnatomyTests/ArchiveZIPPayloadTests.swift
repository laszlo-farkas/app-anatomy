import Foundation
import XCTest
import zlib
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class ArchiveZIPPayloadTests: XCTestCase {
    typealias P = ArchiveZIPPayload
    private let abc = Data([65, 66, 67])
    private let deflatedABC = Data([0x73, 0x74, 0x72, 0x06, 0x00])
    private let abcHash = "b5d4045c3f466fa91fe2cc6abe79232a1a57cdf104f7a26e716e0a1e2789df78"
    private let emptyHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    private func archive(_ payload: Data, method: UInt16 = 8, size: UInt32 = 3,
                         crc: UInt32 = 0xa3830348) -> Data {
        func le16(_ v: UInt16) -> Data { Data([UInt8(truncatingIfNeeded: v), UInt8(v >> 8)]) }
        func le32(_ v: UInt32) -> Data { le16(UInt16(truncatingIfNeeded: v)) + le16(UInt16(v >> 16)) }
        let name = Data("Fixture.app/Contents/Info.plist".utf8)
        let packed = UInt32(payload.count)
        var bytes = le32(0x04034b50) + le16(20) + le16(0x0800) + le16(method)
        bytes += le32(0) + le32(crc) + le32(packed) + le32(size)
        bytes += le16(UInt16(name.count)) + le16(0) + name + payload
        let start = UInt32(bytes.count)
        bytes += le32(0x02014b50) + le16(0x0314) + le16(20) + le16(0x0800) + le16(method)
        bytes += le32(0) + le32(crc) + le32(packed) + le32(size)
        bytes += le16(UInt16(name.count)) + le16(0) + le16(0) + le16(0) + le16(0)
        bytes += le32(0x81a40000) + le32(0) + name
        let centralSize = UInt32(bytes.count) - start
        bytes += le32(0x06054b50) + le16(0) + le16(0) + le16(1) + le16(1)
        bytes += le32(centralSize) + le32(start) + le16(0)
        return bytes
    }

    func testStoredAndRawDeflateMatchKnownSHA256() throws {
        for bytes in [archive(abc, method: 0), archive(deflatedABC)] {
            let payload = try P(bytes)
            let receipts = try payload.verifyAll()
            XCTAssertEqual(receipts, [.init(path: "Fixture.app/Contents/Info.plist", byteCount: 3, sha256: abcHash)])
            XCTAssertThrowsError(try payload.verify(-1))
            XCTAssertThrowsError(try payload.verify(1))
        }
    }

    func testEmptyStoredAndDeflated() throws {
        for bytes in [archive(Data(), method: 0, size: 0, crc: 0),
                      archive(Data([3, 0]), size: 0, crc: 0)] {
            XCTAssertEqual(try P(bytes).verify(0).sha256, emptyHash)
        }
    }

    func testCRCFailureDespiteConsistentHeaders() throws {
        let wrongCRC = archive(abc, method: 0, crc: 1)
        XCTAssertThrowsError(try P(wrongCRC).verifyAll()) { XCTAssertEqual($0 as? P.Rejection, .crcMismatch) }
        let wrongDeflateCRC = archive(deflatedABC, crc: 1)
        XCTAssertThrowsError(try P(wrongDeflateCRC).verifyAll()) { XCTAssertEqual($0 as? P.Rejection, .crcMismatch) }
    }

    func testDeflateMustConsumeExactInputAndReachStreamEnd() throws {
        let bad = archive(deflatedABC + Data([0]))
        XCTAssertThrowsError(try P(bad).verifyAll()) { XCTAssertEqual($0 as? P.Rejection, .trailingInput) }
        for length in 0..<deflatedABC.count {
            let truncated = archive(Data(deflatedABC.prefix(length)))
            XCTAssertThrowsError(try P(truncated).verifyAll())
        }
        let wrappedZlib = Data([0x78, 0x9c, 0x73, 0x74, 0x72, 0x06, 0x00, 0x01, 0x8d, 0x00, 0xc7])
        XCTAssertThrowsError(try P(archive(wrappedZlib)).verifyAll())
    }

    func testOutputCountMayNotExceedOrFallShortOfDeclaredSize() throws {
        for size: UInt32 in [0, 2, 4] {
            XCTAssertThrowsError(try P(archive(deflatedABC, size: size)).verifyAll()) {
                XCTAssertEqual($0 as? P.Rejection, .byteCountMismatch)
            }
        }
        XCTAssertThrowsError(try P(archive(deflatedABC), limits: .init(perFileBytes: 2)))
    }

    func testMultiChunkExpansionAndCancellation() throws {
        // Independent Python raw zlib result for 200,000 ASCII A bytes.
        let compressed = try XCTUnwrap(Data(base64Encoded: "7cExAQAAAMKgbOtfygz+QAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAArwE="))
        let large = try P(archive(compressed, size: 200_000, crc: 0xaceb6ad1))
        XCTAssertEqual(try large.verify(0).sha256, "05ece9bde690bf39239aca4213a06d0a5ddb2eb6ec9ce0c2a5593bb1832f5b2a")
        var checks = 0
        XCTAssertThrowsError(try large.verifyAll {
            checks += 1
            if checks == 5 { throw CancellationError() }
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(checks, 5)
        XCTAssertThrowsError(try P(archive(compressed, size: 2, crc: 0xaceb6ad1)).verifyAll()) {
            XCTAssertEqual($0 as? P.Rejection, .byteCountMismatch)
        }
    }

    func testSnapshotDoesNotReadChangedCallerStorage() throws {
        let original = archive(abc, method: 0)
        let location = try XCTUnwrap(ArchiveZIPIndex.parse(original).members.first).compressedRange.lowerBound
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: original.count, alignment: 1)
        defer { pointer.deallocate() }
        original.copyBytes(to: pointer.assumingMemoryBound(to: UInt8.self), count: original.count)
        let external = Data(bytesNoCopy: pointer, count: original.count, deallocator: .none)
        let reader = try P(external)
        pointer.storeBytes(of: UInt8(90), toByteOffset: location, as: UInt8.self)
        XCTAssertEqual(try reader.verify(0).sha256, abcHash)
        XCTAssertThrowsError(try P(external).verifyAll())
    }
    private struct FixtureMember {
        let path: String
        let content: Data
        var link = false
        var packed: Data? = nil
        var crcOverride: UInt32? = nil
    }

    private func fixture(_ members: [FixtureMember]) -> Data {
        func le16(_ v: UInt16) -> Data { Data([UInt8(truncatingIfNeeded: v), UInt8(v >> 8)]) }
        func le32(_ v: UInt32) -> Data { le16(UInt16(truncatingIfNeeded: v)) + le16(UInt16(v >> 16)) }
        var body = Data(), central = Data()
        for member in members {
            let name = Data(member.path.utf8)
            let packed = member.packed ?? member.content
            let method: UInt16 = member.packed == nil ? 0 : 8
            let crc = member.crcOverride ?? member.content.withUnsafeBytes {
                UInt32(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count)))
            }
            let size = UInt32(member.content.count)
            let offset = UInt32(body.count)
            var fields = le16(20) + le16(0x0800) + le16(method)
            fields += le32(0) + le32(crc) + le32(UInt32(packed.count)) + le32(size)
            body += le32(0x04034b50) + fields + le16(UInt16(name.count)) + le16(0) + name + packed
            central += le32(0x02014b50) + le16(0x0314) + fields
            central += le16(UInt16(name.count)) + le16(0) + le16(0) + le16(0) + le16(0)
            central += le32(member.link ? 0xa1ff0000 : 0x81a40000) + le32(offset) + name
        }
        let start = UInt32(body.count)
        body += central
        body += le32(0x06054b50) + le16(0) + le16(0)
        body += le16(UInt16(members.count)) + le16(UInt16(members.count))
        body += le32(UInt32(central.count)) + le32(start) + le16(0)
        return body
    }

    func testVerifiedPlanDecodesStoredAndDeflatedFrameworkLinks() throws {
        let prefix = "Demo.app/Contents/Frameworks/Foo.framework/"
        let members: [FixtureMember] = [
            .init(path: prefix + "Versions/A/Foo", content: abc),
            .init(path: prefix + "Versions/Current", content: Data("A".utf8),
                  link: true, packed: Data([0x73, 0x04, 0x00])),
            .init(path: prefix + "Foo", content: Data("Versions/Current/Foo".utf8), link: true)
        ]
        let reader = try P(fixture(members))
        let verified = try reader.verifiedPlan()
        XCTAssertEqual(verified.receipts, try reader.verifyAll())
        XCTAssertEqual(verified.graph.links.map(\.rawTarget), ["A", "Versions/Current/Foo"])
        XCTAssertEqual(verified.graph.links.map(\.resolvedTarget),
                       [prefix + "Versions/A", prefix + "Versions/A/Foo"])
    }

    func testLinkBytesMustPassCRCAndStrictUTF8() throws {
        let real = FixtureMember(path: "Demo.app/A", content: abc)
        let badCRC = FixtureMember(path: "Demo.app/Link", content: Data("A".utf8),
                                   link: true, crcOverride: 1)
        XCTAssertThrowsError(try P(fixture([real, badCRC])).verifiedPlan()) {
            XCTAssertEqual($0 as? P.Rejection, .crcMismatch)
        }
        let invalid = FixtureMember(path: "Demo.app/Link", content: Data([0xc3, 0x28]), link: true)
        XCTAssertThrowsError(try P(fixture([real, invalid])).verifiedPlan()) {
            XCTAssertEqual($0 as? P.Rejection, .invalidLinkTarget)
        }
        let nul = FixtureMember(path: "Demo.app/Link", content: Data([65, 0]), link: true)
        XCTAssertThrowsError(try P(fixture([real, nul])).verifiedPlan())
    }

    func testIntegrityAloneDoesNotAdmitUnsafeLinkGraph() throws {
        let real = FixtureMember(path: "Demo.app/A", content: abc)
        for target in ["../Other.app/A", "/tmp/file", "Missing", "Link", "."] {
            let link = FixtureMember(path: "Demo.app/Link", content: Data(target.utf8), link: true)
            let other = FixtureMember(path: "Other.app/A", content: abc)
            let reader = try P(fixture([real, link, other]))
            XCTAssertEqual(try reader.verifyAll().count, 3)
            XCTAssertThrowsError(try reader.verifiedPlan(), target)
        }
    }

    func testVerifiedPlanNeverReturnsAfterLaterMemberFailureOrCancellation() throws {
        let real = FixtureMember(path: "Demo.app/A", content: abc)
        let link = FixtureMember(path: "Demo.app/Link", content: Data("A".utf8), link: true)
        let corrupt = FixtureMember(path: "Demo.app/Other", content: abc, crcOverride: 1)
        XCTAssertThrowsError(try P(fixture([real, link, corrupt])).verifiedPlan()) {
            XCTAssertEqual($0 as? P.Rejection, .crcMismatch)
        }
        let reader = try P(fixture([real, link]))
        var checks = 0
        XCTAssertThrowsError(try reader.verifiedPlan {
            checks += 1
            if checks == 6 { throw CancellationError() }
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(checks, 6)
    }

    func testVerifiedPlanChecksBoundBeforeRetainingLargeLink() throws {
        let link = FixtureMember(path: "Demo.app/Link", content: Data(repeating: 65, count: 4097), link: true)
        let reader = try P(fixture([link]), limits: .init(pathBytes: 8192))
        XCTAssertEqual(try reader.verifyAll().count, 1)
        XCTAssertThrowsError(try reader.verifiedPlan()) {
            XCTAssertEqual($0 as? P.Rejection, .invalidLinkTarget)
        }
    }


    func testStagedTreePreservesVerifiedBytesAndLinksButNotSignatureMetadata() throws {
        let base = "Demo.app/Contents/Frameworks/Foo.framework/"
        let members: [FixtureMember] = [
            .init(path: base + "Versions/A/Foo", content: abc, packed: deflatedABC),
            .init(path: base + "Versions/Current", content: Data("A".utf8), link: true),
            .init(path: base + "Foo", content: Data("Versions/Current/Foo".utf8), link: true),
            .init(path: "__MACOSX/._Demo.app", content: Data([0, 5, 22, 7]))
        ]
        let reader = try P(fixture(members))
        let fm = FileManager.default
        let root = try reader.withStagedTree { stage in
            XCTAssertFalse(stage.preservesCodeSignatureMetadata)
            XCTAssertEqual(stage.evidence, try reader.verifiedPlan())
            let rootMode = try XCTUnwrap(fm.attributesOfItem(atPath: stage.root.path)[.posixPermissions] as? NSNumber)
            XCTAssertEqual(rootMode.intValue, 0o700)
            let file = stage.root.appendingPathComponent(base + "Versions/A/Foo")
            let mode = try XCTUnwrap(fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)
            XCTAssertEqual(mode.intValue, 0o600)
            XCTAssertEqual(try Data(contentsOf: file), abc)
            let alias = stage.root.appendingPathComponent(base + "Foo")
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: alias.path), "Versions/Current/Foo")
            XCTAssertEqual(try Data(contentsOf: alias), abc)
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath:
                stage.root.appendingPathComponent(base + "Versions/Current").path), "A")
            XCTAssertEqual(try Data(contentsOf: stage.root.appendingPathComponent("__MACOSX/._Demo.app")),
                           Data([0, 5, 22, 7]))
            return stage.root
        }
        XCTAssertFalse(fm.fileExists(atPath: root.path))
    }

    private func stagingRoots() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("AppAnatomy-archive-") })
    }

    func testCorruptOrEscapingArchivesNeverReachConsumerOrLeaveStage() throws {
        let original = try stagingRoots()
        let real = FixtureMember(path: "Demo.app/A", content: abc)
        let escape = FixtureMember(path: "Demo.app/Link", content: Data("../Other.app/A".utf8), link: true)
        let corrupt = FixtureMember(path: "Demo.app/Other", content: abc, crcOverride: 1)
        for entries in [[real, escape], [real, corrupt]] {
            let reader = try P(fixture(entries))
            XCTAssertThrowsError(try reader.withStagedTree { _ in
                XCTFail("Unverified tree reached consumer")
            })
            XCTAssertEqual(try stagingRoots(), original)
        }
    }

    func testStageCleanupAfterConsumerError() throws {
        let reader = try P(fixture([.init(path: "Demo.app/A", content: abc),
                                    .init(path: "Demo.app/Link", content: Data("A".utf8), link: true)]))
        var root: URL?
        XCTAssertThrowsError(try reader.withStagedTree { stage in
            root = stage.root
            throw CancellationError()
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(root).path))
    }

    func testStageCleanupAfterCancellationDuringFileWrite() throws {
        let reader = try P(fixture([.init(path: "Demo.app/A", content: abc),
                                    .init(path: "Demo.app/B", content: abc)]))
        let original = try stagingRoots()
        var sawPartialFile = false
        XCTAssertThrowsError(try reader.withStagedTree(checkCancellation: {
            let now = try stagingRoots().subtracting(original)
            if let root = now.first {
                let staged = FileManager.default.temporaryDirectory.appendingPathComponent(root)
                    .appendingPathComponent("Demo.app/A")
                if FileManager.default.fileExists(atPath: staged.path) {
                    sawPartialFile = true
                    throw CancellationError()
                }
            }
        }) { _ in XCTFail("Cancelled tree reached consumer") }) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertTrue(sawPartialFile)
        XCTAssertEqual(try stagingRoots(), original)
    }


    func testDownloadedGraphReusesNativeContributorsWithoutHostRuntime() async throws {
        let sentinel = FileManager.default.temporaryDirectory.appendingPathComponent("Outside-\(UUID().uuidString).dylib")
        try MachOFixture().data().write(to: sentinel)
        defer { try? FileManager.default.removeItem(at: sentinel) }
        var binary = MachOFixture()
        binary.add(MachOFixture.dylib(sentinel.path))
        binary.add(MachOFixture.dylib("@loader_path/../Frameworks/Internal.dylib"))
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "example.downloaded", "CFBundleExecutable": "Example",
            "CFBundleShortVersionString": "1.0", "NSMicrophoneUsageDescription": "Example declaration only"
        ], format: .xml, options: 0)
        let hostile = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "example.downloaded.plugin",
            "CFBundleExecutable": "../../../../../" + sentinel.lastPathComponent
        ], format: .xml, options: 0)
        let members: [FixtureMember] = [
            .init(path: "Example.app/Contents/Info.plist", content: plist),
            .init(path: "Example.app/Contents/MacOS/Example", content: binary.data()),
            .init(path: "Example.app/Contents/Frameworks/Internal.dylib", content: MachOFixture().data()),
            .init(path: "Example.app/Contents/PlugIns/Helper.appex/Contents/Info.plist", content: hostile),
            .init(path: "__MACOSX/Example.app/._Contents", content: Data([0,5,22,7]))
        ]
        let reader = try P(fixture(members))
        let member = try await reader.withDownloadedApplications { apps in
            XCTAssertEqual(apps.map(\.memberPath), ["Example.app"])
            let app = try XCTUnwrap(apps.first)
            XCTAssertEqual(app.anatomy.application.bundleIdentifier, "example.downloaded")
            XCTAssertNotNil(app.anatomy.root)
            XCTAssertFalse(app.anatomy.relationships.isEmpty)
            let states = Dictionary(uniqueKeysWithValues: app.anatomy.contributions.map { ($0.analyzer, $0.state) })
            XCTAssertEqual(states[.codeSignature], .unavailable)
            XCTAssertEqual(states[.entitlements], .unavailable)
            XCTAssertEqual(states[.runtime], .unavailable)
            XCTAssertEqual(states[.uninstall], .unavailable)
            XCTAssertEqual(states[.privacy], .partial)
            XCTAssertTrue(app.anatomy.entities.contains(where: { $0.title.contains("Internal") }))
            XCTAssertFalse(app.anatomy.entities.contains(where: {
                $0.identity.canonicalPath?.contains(sentinel.lastPathComponent) == true
            }))
            let preview = app.presentation().anatomy
            XCTAssertEqual(preview.application.path, "Example.app")
            XCTAssertEqual(preview.relationships.count, app.anatomy.relationships.count)
            XCTAssertTrue(preview.entities.allSatisfy { $0.url == nil && $0.identity.filesystemObject == nil })
            XCTAssertNotNil(preview.root)
            return app.anatomy.application.path
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: member))
    }


    func testReviewedZIPRefusesChangedDigestOrSymlink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = fixture([.init(path: "Demo.app/A", content: abc)])
        let url = root.appendingPathComponent("Demo.zip")
        try bytes.write(to: url)
        let hash = try BundleContentHash.file(at: url).hex
        XCTAssertEqual(try P.reviewedZIP(at: url, sha256: hash).verifyAll().count, 1)
        XCTAssertThrowsError(try P.reviewedZIP(at: url, sha256: String(repeating: "0", count: 64)))
        let symlink = root.appendingPathComponent("link.zip")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: url)
        XCTAssertThrowsError(try P.reviewedZIP(at: symlink, sha256: hash))
    }

}
