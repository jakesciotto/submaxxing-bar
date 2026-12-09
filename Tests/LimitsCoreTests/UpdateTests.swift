import Foundation
import Testing
@testable import LimitsCore

private func releaseJSON(tag: String = "v0.2.0", draft: Bool = false, assets: String) -> Data {
    Data("""
    {"tag_name":"\(tag)","draft":\(draft),"prerelease":false,
     "html_url":"https://github.com/jakesciotto/submaxxing-bar/releases/tag/\(tag)",
     "assets":\(assets)}
    """.utf8)
}

private let zipAsset = """
{"name":"SubmaxxingBar.zip","digest":"sha256:5B23F85E3CA6AC13D5189FB76A85F7DFE6AA4F4C5494925125C8D2D7E0F1F3AA",
 "browser_download_url":"https://github.com/jakesciotto/submaxxing-bar/releases/download/v0.2.0/SubmaxxingBar.zip"}
"""

@Test func versionsCompareByNumberNotByText() throws {
    #expect(try #require(AppVersion("v0.1.10")) > #require(AppVersion("0.1.9")))
    #expect(AppVersion("0.2") == AppVersion("0.2.0"))
    #expect(AppVersion("0.2.0-beta") == nil)
}

@Test func releaseOffersTheZipWithItsDigest() throws {
    let other = #"{"name":"notes.txt","digest":"sha256:00","browser_download_url":"https://example.com/notes.txt"}"#
    let release = try #require(Release.parse(releaseJSON(assets: "[\(other),\(zipAsset)]")))
    #expect(release.download.lastPathComponent == "SubmaxxingBar.zip")
    #expect(release.sha256 == "5b23f85e3ca6ac13d5189fb76a85f7dfe6aa4f4c5494925125c8d2d7e0f1f3aa")
    #expect(release.isNewer(than: "0.1.9"))
    #expect(!release.isNewer(than: "0.2.0"))
}

@Test func releaseWithoutACheckableZipOffersNothing() {
    let noDigest = #"[{"name":"SubmaxxingBar.zip","browser_download_url":"https://example.com/a.zip"}]"#
    #expect(Release.parse(releaseJSON(assets: noDigest)) == nil)
    #expect(Release.parse(releaseJSON(assets: "[]")) == nil)
    #expect(Release.parse(releaseJSON(draft: true, assets: "[\(zipAsset)]")) == nil)
}

@Test func keyHintShowsOnlyTheLastFourCharactersAndBadKeysFailTheCheck() {
    let key = "sk-or-v1-" + String(repeating: "a", count: 60) + "7f2c"
    #expect(OpenRouterKey.hint(key) == "••••7f2c")
    #expect(OpenRouterKey.isValid(key))
    #expect(!OpenRouterKey.isValid("sk-or-v1-abc\" -w x"))
}
