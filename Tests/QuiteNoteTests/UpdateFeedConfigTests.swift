//
//  UpdateFeedConfigTests.swift
//  QuiteNoteTests
//
//  #255 的钉子：开发变体（build-app.sh --dev）的 Info.plist 不写 SUFeedURL，
//  UpdateManager 靠 hasUpdateFeed 决定要不要碰 Sparkle。这之前 Dev 包和正式版
//  接同一个 appcast，用户点「检查更新」会被正式版的 DMG 覆盖掉。
//  被测函数是纯函数，不依赖 Sparkle，商店版风味里也编进来。
//

import XCTest
@testable import QuiteNote

final class UpdateFeedConfigTests: XCTestCase {

    // MARK: - 什么算配了更新源

    func testHttpsFeedIsConfigured() {
        let info: [String: Any] = ["SUFeedURL": "https://dyyz1993.github.io/quite-note/appcast.xml"]
        XCTAssertTrue(UpdateManager.hasUpdateFeed(in: info))
    }

    func testHttpFeedIsConfigured() {
        let info: [String: Any] = ["SUFeedURL": "http://example.com/appcast.xml"]
        XCTAssertTrue(UpdateManager.hasUpdateFeed(in: info))
    }

    // MARK: - 什么算没配（开发变体走的分支）

    func testMissingKeyIsNotConfigured() {
        XCTAssertFalse(UpdateManager.hasUpdateFeed(in: [:]), "键不在 = 没配")
        XCTAssertFalse(UpdateManager.hasUpdateFeed(in: nil), "整个字典为 nil = 没配")
    }

    func testEmptyStringIsNotConfigured() {
        let info: [String: Any] = ["SUFeedURL": ""]
        XCTAssertFalse(UpdateManager.hasUpdateFeed(in: info), "空串不能当成有效源")
    }

    func testNonHTTPSchemeIsNotConfigured() {
        let info: [String: Any] = ["SUFeedURL": "file:///tmp/appcast.xml"]
        XCTAssertFalse(UpdateManager.hasUpdateFeed(in: info), "本地文件不是更新源")
    }

    func testURLWithoutHostIsNotConfigured() {
        let info: [String: Any] = ["SUFeedURL": "https:///appcast.xml"]
        XCTAssertFalse(UpdateManager.hasUpdateFeed(in: info), "没有 host 的 https 地址 Sparkle 会抛错")
    }

    func testNonStringValueIsNotConfigured() {
        let info: [String: Any] = ["SUFeedURL": 42]
        XCTAssertFalse(UpdateManager.hasUpdateFeed(in: info), "类型不对当没配，不要崩")
    }

    // MARK: - 和真实产物对齐

    /// 正式版 Info.plist 里那段 heredoc 的值；改了这里要同步改 build-app.sh
    func testReleaseFeedValueFromBuildScriptMatches() {
        let release: [String: Any] = [
            "SUFeedURL": "https://dyyz1993.github.io/quite-note/appcast.xml",
            "SUPublicEDKey": "lSd4xWWLtuykwCbPH/kYqFZqog7LgcJbJTyPJUyggb0=",
        ]
        XCTAssertTrue(UpdateManager.hasUpdateFeed(in: release))
    }
}
