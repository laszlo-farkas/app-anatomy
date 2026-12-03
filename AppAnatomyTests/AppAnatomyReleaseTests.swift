import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class AppAnatomyReleaseTests: XCTestCase {
    let fixtureArchive = "App-Anatomy-0.1.10-Universal.zip"
    let page = "https://github.com/laszlo-farkas/app-anatomy/releases"
    func data(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var payload: [String: Any] = [
            "tag_name": "v0.1.10", "html_url": page + "/tag/v0.1.10", "body": "Release notes",
            "draft": false, "prerelease": false,
            "assets": [fixtureArchive, fixtureArchive + ".sha256"].map { ["name": $0, "browser_download_url": page + "/download/v0.1.10/" + $0] },
        ]
        edit(&payload)
        return try JSONSerialization.data(withJSONObject: payload)
    }
    func testNumericComparisonAndPinnedAssetPaths() throws {
        let offer = try AppAnatomyRelease.offer(from: data(), current: "0.1.9")
        XCTAssertEqual(offer?.version, "0.1.10")
        XCTAssertEqual(offer?.archiveName, fixtureArchive)
        XCTAssertNil(try AppAnatomyRelease.offer(from: data(), current: "0.1.10"))
        XCTAssertNil(try AppAnatomyRelease.offer(from: data(), current: "0.2.0"))
    }
    func testUnstableAndInvalidFeed() throws {
        XCTAssertNil(try AppAnatomyRelease.offer(from: data { $0["prerelease"] = true }, current: "0.1.9"))
        XCTAssertNil(try AppAnatomyRelease.offer(from: data { $0["draft"] = true }, current: "0.1.9"))
        XCTAssertThrowsError(try AppAnatomyRelease.offer(from: data { $0["tag_name"] = "0.1.10-rc.1" }, current: "0.1.9"))
        XCTAssertThrowsError(try AppAnatomyRelease.offer(from: data { $0["assets"] = [] }, current: "0.1.9"))
        XCTAssertThrowsError(try AppAnatomyRelease.offer(from: data { $0["html_url"] = "https://github.com/other/repo/releases/tag/v0.1.10" }, current: "0.1.9"))
        XCTAssertThrowsError(try AppAnatomyRelease.offer(from: data { payload in
            var assets = payload["assets"] as! [[String: String]]
            assets[0]["browser_download_url"] = "https://github.com/other/repo/releases/download/v0.1.10/" + fixtureArchive
            payload["assets"] = assets
        }, current: "0.1.9"))
    }
    func testStrictChecksumSidecar() {
        let hex = String(repeating: "A", count: 64)
        XCTAssertEqual(AppAnatomyRelease.checksumDigest(Data("\(hex)  \(fixtureArchive)\n".utf8), archive: fixtureArchive), hex.lowercased())
        XCTAssertNil(AppAnatomyRelease.checksumDigest(Data("\(hex)  other.zip".utf8), archive: fixtureArchive))
        XCTAssertNil(AppAnatomyRelease.checksumDigest(Data("not-a-hash  \(fixtureArchive)".utf8), archive: fixtureArchive))
    }
}
