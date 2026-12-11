import XCTest
@testable import QuiteNote

/// 录屏收尾后前台归还（#195）：录屏界面全是不可激活的面板，收掉之后本 App 没有任何 key 窗口，
/// 前台却还留着——"录完打字没反应"。2026-12-10 探针实测：录制前是访达，关掉快剪后前台仍是本 App。
/// 和截图会话结束是同一个坑（PR #48 只修了截图那一侧）。
@MainActor
final class RecordingFocusHandoffTests: XCTestCase {

    override func setUp() {
        super.setUp()
        TestStorageIsolation.activate
    }

    // MARK: - 决策

    func testFocusReturnsToPreviousAppAfterRecordingUI() {
        XCTAssertEqual(
            ScreenshotPanelVisibility.recordingFocusHandoff(ourWindowIsKey: false, appIsActive: true, hasPreviousApp: true),
            .activatePreviousApp)
    }

    /// 不知道录屏前是哪个应用：本 App 退出前台，由系统挑下一个——总比占着前台没有 key 窗口强
    func testUnknownPreviousAppDeactivates() {
        XCTAssertEqual(
            ScreenshotPanelVisibility.recordingFocusHandoff(ourWindowIsKey: false, appIsActive: true, hasPreviousApp: false),
            .deactivate)
    }

    /// 录制期间用户已经切到别的应用：不抢人家的前台
    func testFocusIsLeftAloneWhenAnotherAppIsFrontmost() {
        XCTAssertEqual(
            ScreenshotPanelVisibility.recordingFocusHandoff(ourWindowIsKey: false, appIsActive: false, hasPreviousApp: true),
            .none)
    }

    /// 本 App 还有窗口是 key（快剪还开着、设置页、主面板）：焦点归它们
    func testFocusIsLeftAloneWhenOurWindowIsKey() {
        XCTAssertEqual(
            ScreenshotPanelVisibility.recordingFocusHandoff(ourWindowIsKey: true, appIsActive: true, hasPreviousApp: true),
            .none)
    }

    // MARK: - 哪个焦点算数

    /// 快剪一关，系统顺手让主面板成了焦点——用户会话前并不在主面板里，这个焦点不算数，前台要还回去
    func testMainPanelMadeKeyOnlyByClosingEditorDoesNotCount() {
        XCTAssertFalse(ScreenshotPanelVisibility.recordingKeyWindowIsReal(
            keyWindowExists: true, keyIsMainPanel: true, mainPanelWasKeyBeforeSession: false),
            "测试机上实红过：关掉快剪后前台留在本 App，就是因为把这个焦点当成了用户在用")
    }

    /// 会话开始前用户就在主面板里输入：焦点回到主面板是对的
    func testMainPanelThatWasKeyBeforeSessionCounts() {
        XCTAssertTrue(ScreenshotPanelVisibility.recordingKeyWindowIsReal(
            keyWindowExists: true, keyIsMainPanel: true, mainPanelWasKeyBeforeSession: true))
    }

    func testOtherKeyWindowsAlwaysCount() {
        XCTAssertTrue(ScreenshotPanelVisibility.recordingKeyWindowIsReal(
            keyWindowExists: true, keyIsMainPanel: false, mainPanelWasKeyBeforeSession: false))
        XCTAssertFalse(ScreenshotPanelVisibility.recordingKeyWindowIsReal(
            keyWindowExists: false, keyIsMainPanel: false, mainPanelWasKeyBeforeSession: true))
    }

    // MARK: - 接线（回归钉子：录屏界面的每个出口都要通知到）

    /// 快剪窗口关掉是这个钩子的出口之一
    func testClosingEditorNotifiesRecordingUIDidClose() {
        var fired = 0
        let previous = ScreenshotService.shared.onRecordingUIDidClose
        ScreenshotService.shared.onRecordingUIDidClose = { fired += 1 }
        defer { ScreenshotService.shared.onRecordingUIDidClose = previous }

        V2RecordingPreviewController.shared.close()
        XCTAssertEqual(fired, 1, "快剪一关，必须通知「录屏界面收起了」")
    }
}
