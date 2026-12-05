import XCTest
@testable import QuiteNote

/// 截图会话前后悬浮窗（主面板 / 浮球）的收起与放回（2026-12-05 用户报"截图后浮球消失"）。
/// 根因是"会话结束放回"的接线在 9b891d1 重构里被删、11 个月没人发现：这里把决策
/// （纯值类型）和接线（finishSession → onSessionEnded → onDidFinishScreenshot）都钉住。
@MainActor
final class ScreenshotPanelVisibilityTests: XCTestCase {

    override func setUp() {
        super.setUp()
        TestStorageIsolation.activate
    }

    // MARK: - 决策

    func testVisiblePanelIsHiddenForSessionAndRestoredAfterIt() {
        var visibility = ScreenshotPanelVisibility()
        XCTAssertTrue(visibility.sessionWillStart(panelVisible: true), "截图前可见：要收起")
        XCTAssertTrue(visibility.sessionDidEnd(userHidden: false), "会话结束：要放回")
    }

    func testPanelHiddenBeforeScreenshotStaysHidden() {
        var visibility = ScreenshotPanelVisibility()
        XCTAssertFalse(visibility.sessionWillStart(panelVisible: false), "截图前就不可见：不用收")
        XCTAssertFalse(visibility.sessionDidEnd(userHidden: false), "截图前就不可见：不放回，否则替用户把窗口弹出来")
    }

    /// 截图热键连按：第二次"开始"看到的窗口已经是收起的，不能让它覆盖最初记下的可见性
    func testRepeatedStartDuringSessionKeepsOriginalVisibility() {
        var visibility = ScreenshotPanelVisibility()
        XCTAssertTrue(visibility.sessionWillStart(panelVisible: true))
        XCTAssertFalse(visibility.sessionWillStart(panelVisible: false), "会话已在进行：不重复收")
        XCTAssertTrue(visibility.sessionDidEnd(userHidden: false), "仍按第一次记下的可见性放回")
    }

    func testUserHidingDuringSessionWins() {
        var visibility = ScreenshotPanelVisibility()
        XCTAssertTrue(visibility.sessionWillStart(panelVisible: true))
        XCTAssertFalse(visibility.sessionDidEnd(userHidden: true), "会话期间用户自己收起了窗口：不放回")
    }

    func testEndWithoutSessionDoesNothingAndStateResets() {
        var visibility = ScreenshotPanelVisibility()
        XCTAssertFalse(visibility.sessionDidEnd(userHidden: false), "没有进行中的会话：什么都不做")

        XCTAssertTrue(visibility.sessionWillStart(panelVisible: true))
        XCTAssertTrue(visibility.sessionDidEnd(userHidden: false))
        XCTAssertFalse(visibility.sessionDidEnd(userHidden: false), "重复结束：不重复放回")

        // 上一轮可见不代表这一轮可见：下一轮会话重新记录
        XCTAssertFalse(visibility.sessionWillStart(panelVisible: false))
        XCTAssertFalse(visibility.sessionDidEnd(userHidden: false))
    }

    // MARK: - 接线（回归钉子：会话结束必须通知到放回主面板）

    func testFinishSessionNotifiesSessionEndOnce() {
        var fired = 0
        let previous = V2ScreenshotController.onSessionEnded
        V2ScreenshotController.onSessionEnded = { fired += 1 }
        defer { V2ScreenshotController.onSessionEnded = previous }

        V2ScreenshotController.finishSession()
        XCTAssertEqual(fired, 1, "finishSession 是会话所有出口的收尾，必须通知放回主面板")
    }

    func testServiceForwardsSessionEndToItsHook() {
        var fired = false
        let previousFinish = ScreenshotService.shared.onDidFinishScreenshot
        let previousHook = V2ScreenshotController.onSessionEnded
        defer {
            ScreenshotService.shared.onDidFinishScreenshot = previousFinish
            V2ScreenshotController.onSessionEnded = previousHook
        }

        ScreenshotService.shared.onDidFinishScreenshot = { fired = true }
        ScreenshotService.shared.wireSessionEndHook()
        V2ScreenshotController.onSessionEnded?()
        XCTAssertTrue(fired, "V2ScreenshotController 的会话结束必须转发到 onDidFinishScreenshot")
    }
}
