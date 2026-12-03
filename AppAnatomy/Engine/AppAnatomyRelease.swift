import Foundation

struct AppAnatomyRelease: Equatable, Sendable {
    let version: String
    let notes: String
    let page: URL
    let archive: URL
    let checksum: URL
    let archiveName: String

    static let repository = "laszlo-farkas/app-anatomy"
    static let endpoint = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!

    enum FeedError: LocalizedError {
        case invalid
        var errorDescription: String? { "The update feed did not contain a valid release." }
    }

    private struct Payload: Decodable {
        let tag_name: String
        let html_url: URL
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    private struct Asset: Decodable {
        let name: String
        let browser_download_url: URL
    }

    static func offer(from data: Data, current: String) throws -> Self? {
        guard data.count <= 256 * 1024 else { throw FeedError.invalid }
        let release = try JSONDecoder().decode(Payload.self, from: data)
        guard !release.draft, !release.prerelease else { return nil }
        let version = release.tag_name.hasPrefix("v") ? String(release.tag_name.dropFirst()) : release.tag_name
        guard let next = components(version), let installed = components(current) else { throw FeedError.invalid }
        guard installed.lexicographicallyPrecedes(next) else { return nil }
        let base = "https://github.com/\(repository)/releases"
        let name = "App-Anatomy-\(version)-Universal.zip"
        let checksumName = "\(name).sha256"
        let assets = release.assets.filter { $0.name == name }
        let checksums = release.assets.filter { $0.name == checksumName }
        guard release.html_url.absoluteString == "\(base)/tag/\(release.tag_name)",
              assets.count == 1, checksums.count == 1,
              let archive = assets.first?.browser_download_url, let sha = checksums.first?.browser_download_url,
              archive.absoluteString == "\(base)/download/\(release.tag_name)/\(name)",
              sha.absoluteString == "\(base)/download/\(release.tag_name)/\(checksumName)" else {
            throw FeedError.invalid
        }
        return Self(version: version, notes: String((release.body ?? "").prefix(2_000)), page: release.html_url,
                    archive: archive, checksum: sha, archiveName: name)
    }

    static func checksumDigest(_ data: Data, archive: String) -> String? {
        guard data.count <= 4096, let text = String(data: data, encoding: .utf8) else { return nil }
        let fields = text.split(whereSeparator: \.isWhitespace)
        guard fields.count == 2, fields[1] == Substring(archive) || fields[1] == Substring("*" + archive),
              fields[0].range(of: #"^[a-fA-F0-9]{64}$"#, options: .regularExpression) != nil else { return nil }
        return fields[0].lowercased()
    }

    private static func components(_ value: String) -> [Int]? {
        guard value.range(of: #"^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$"#, options: .regularExpression) != nil else { return nil }
        return value.split(separator: ".").compactMap { Int($0) }
    }
}
