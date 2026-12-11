import AppKit
import XCTest
@testable import QuiteNote

/// 主面板 Esc 监听的接管范围（#194）。这个监听是本地的，看得到整个 App 的按键；
/// 以前不分窗口一律吞 Esc——录屏的快剪窗口里按 Esc 关不掉，⌘.（同一条 cancelOperation）却能关。
/// 2026-12-10 测试机对照：直接 Esc / 先点视频区再 Esc / 先点时间轴再 Esc 三种都不关，⌘. 关。
final class PanelEscapePolicyTests: XCTestCase {
    private let escape: UInt16 = 53
    private let commandPeriod: UInt16 = 47

    func testEscapeInAnotherWindowIsPassedThrough() {
        XCTAssertFalse(KeyboardInterceptView.shouldTakeEscape(
            keyCode: escape, inOwnWindow: false,
            symbolSuggestionVisible: false, symbolBrowserVisible: false, screenshotPanelsVisible: false),
            "别的窗口（快剪等）的 Esc 不归主面板管")
    }

    func testEscapeInOwnWindowIsTaken() {
        XCTAssertTrue(KeyboardInterceptView.shouldTakeEscape(
            keyCode: escape, inOwnWindow: true,
            symbolSuggestionVisible: false, symbolBrowserVisible: false, screenshotPanelsVisible: false))
    }

    func testSymbolAndScreenshotPanelsKeepTheirOwnEscape() {
        XCTAssertFalse(KeyboardInterceptView.shouldTakeEscape(
            keyCode: escape, inOwnWindow: true,
            symbolSuggestionVisible: true, symbolBrowserVisible: false, screenshotPanelsVisible: false))
        XCTAssertFalse(KeyboardInterceptView.shouldTakeEscape(
            keyCode: escape, inOwnWindow: true,
            symbolSuggestionVisible: false, symbolBrowserVisible: true, screenshotPanelsVisible: false))
        XCTAssertFalse(KeyboardInterceptView.shouldTakeEscape(
            keyCode: escape, inOwnWindow: true,
            symbolSuggestionVisible: false, symbolBrowserVisible: false, screenshotPanelsVisible: true))
    }

    func testOtherKeysAreNeverTaken() {
        XCTAssertFalse(KeyboardInterceptView.shouldTakeEscape(
            keyCode: commandPeriod, inOwnWindow: true,
            symbolSuggestionVisible: false, symbolBrowserVisible: false, screenshotPanelsVisible: false))
    }
}
