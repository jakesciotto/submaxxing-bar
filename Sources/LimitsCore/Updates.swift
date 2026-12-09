import Foundation

/// A dotted version such as "0.1.10". Parts compare as numbers, so 0.1.10 is newer than 0.1.9.
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    public let parts: [Int]

    public init?(_ string: String) {
        let text = string.hasPrefix("v") ? String(string.dropFirst()) : string
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        self.parts = parts.compactMap { $0 }
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.parts.count, rhs.parts.count)
        let left = lhs.parts + Array(repeating: 0, count: count - lhs.parts.count)
        let right = rhs.parts + Array(repeating: 0, count: count - rhs.parts.count)
        return left.lexicographicallyPrecedes(right)
    }

    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }
}

/// The latest published release, from GET /repos/{repo}/releases/latest.
public struct Release: Sendable, Equatable {
    public static let repo = "jakesciotto/submaxxing-bar"
    public static let assetName = "SubmaxxingBar.zip"
    public static let latestURL = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!

    public let version: AppVersion
    public let page: URL
    public let download: URL
    /// Lowercase hex SHA-256 of the zip, as GitHub lists it for the asset.
    public let sha256: String

    public init(version: AppVersion, page: URL, download: URL, sha256: String) {
        self.version = version
        self.page = page
        self.download = download
        self.sha256 = sha256
    }

    /// Nil for a draft, a prerelease, or a release without the zip and its digest: the app offers nothing it cannot check.
    public static func parse(_ data: Data) -> Release? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["draft"] as? Bool != true, root["prerelease"] as? Bool != true,
              let version = (root["tag_name"] as? String).flatMap(AppVersion.init),
              let page = (root["html_url"] as? String).flatMap(URL.init(string:)),
              let asset = (root["assets"] as? [[String: Any]])?.first(where: { $0["name"] as? String == assetName }),
              let download = (asset["browser_download_url"] as? String).flatMap(URL.init(string:)),
              let digest = asset["digest"] as? String, digest.hasPrefix("sha256:")
        else { return nil }
        let hex = digest.dropFirst("sha256:".count).lowercased()
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
        return Release(version: version, page: page, download: download, sha256: hex)
    }

    public func isNewer(than current: String) -> Bool {
        guard let current = AppVersion(current) else { return false }
        return version > current
    }
}
