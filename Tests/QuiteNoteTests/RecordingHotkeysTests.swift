import XCTest
@testable import QuiteNote

/// 录制中的热键（#199）：键位写在按钮上；取消要连按两次。
final class RecordingHotkeysTests: XCTestCase {

    func testKeyCapsNameTheRealShortcuts() {
        XCTAssertEqual(V2RecordingHotkeys.Key.stop.keyCap, "⌥⌘.")
        XCTAssertEqual(V2RecordingHotkeys.Key.pause.keyCap, "⌥⌘,")
        XCTAssertEqual(V2RecordingHotkeys.Key.cancel.keyCap, "⌥⌘⌫ ×2", "取消键帽要让人看得出是连按两次")
    }

    func testFirstPressOnlyArms() {
        var arming = DoublePressArming()
        XCTAssertFalse(arming.press(now: 100), "一下就丢掉整段录像，不能让误触得逞")
        XCTAssertNotNil(arming.armedAt)
    }

    func testSecondPressInsideWindowConfirms() {
        var arming = DoublePressArming()
        arming.press(now: 100)
        XCTAssertTrue(arming.press(now: 100 + DoublePressArming.window - 0.1))
        XCTAssertNil(arming.armedAt, "确认之后要退出上膛状态")
    }

    /// 慢了一下的那次不算确认，而是重新上膛（用户可能是想取消但手慢了，再按一次就行）
    func testSecondPressAfterWindowRearmsInsteadOfCancelling() {
        var arming = DoublePressArming()
        arming.press(now: 100)
        XCTAssertFalse(arming.press(now: 100 + DoublePressArming.window + 0.3))
        XCTAssertNotNil(arming.armedAt)
        XCTAssertTrue(arming.press(now: 100 + DoublePressArming.window + 0.9))
    }

    /// 录制用别的方式结束（停止 / 点了取消钮）之后，隔一会儿再按一下取消键不该有后续
    func testDisarmClearsArming() {
        var arming = DoublePressArming()
        arming.press(now: 100)
        arming.disarm()
        XCTAssertFalse(arming.press(now: 100.5), "录制都结束了，这一下是新一轮的第一下")
    }

    func testThirdPressRightAfterConfirmArmsAgain() {
        var arming = DoublePressArming()
        arming.press(now: 100)
        XCTAssertTrue(arming.press(now: 100.5))
        XCTAssertFalse(arming.press(now: 100.8), "确认后的下一下是新的第一下")
    }
}
