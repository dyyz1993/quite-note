import XCTest
@testable import QuiteNote

/// 轻提示显示节奏（#191）：连发的提示不能被上一条的清空定时器腰斩。
final class LightHintDisplayTests: XCTestCase {
    private let display = LightHintDisplay(minDisplay: 1.8)

    func testShowMakesTextVisible() {
        var d = display
        let visible = d.apply("已取消录制，未产生文件", now: 100)
        XCTAssertEqual(visible, "已取消录制，未产生文件")
        XCTAssertEqual(d.visibleText(), "已取消录制，未产生文件")
    }

    func testNilWithinMinDisplayKeepsCurrentText() {
        var d = display
        d.apply("已取消录制", now: 100)
        let visible = d.apply(nil, now: 100 + 0.5)     // notifier 2 秒定时器之外的早清空
        XCTAssertEqual(visible, "已取消录制")
        XCTAssertEqual(d.visibleText(), "已取消录制")
    }

    /// 不卡在精确边界上：浮点数算 100 + 1.8 − 100 是 1.7999…，差一点点不到 1.8
    /// （托管 macos-15 上实红过一次）。实现里真正的收起还多留 0.05 秒余量
    func testNilAfterMinDisplayHides() {
        var d = display
        d.apply("已取消录制", now: 100)
        let stillVisible = d.apply(nil, now: 100 + 1.7)
        XCTAssertEqual(stillVisible, "已取消录制", "还差 0.1 秒才满最短展示，先留着")
        let visible = d.apply(nil, now: 100 + 1.9)
        XCTAssertNil(visible)
        XCTAssertNil(d.visibleText())
    }

    func testReplacementRestartsMinDisplayWindow() {
        var d = display
        d.apply("第一条", now: 100)
        let replaced = d.apply("第二条", now: 101)      // 1 秒后换新文字
        XCTAssertEqual(replaced, "第二条")
        // 第一条的清空定时器（t=102）到达：第二条只展示了 1 秒，不能被腰斩
        let survived = d.apply(nil, now: 102)
        XCTAssertEqual(survived, "第二条")
        // 第二条自己的清空（t=103）到达：已展示满 1.8 秒，收
        let gone = d.apply(nil, now: 103)
        XCTAssertNil(gone)
        XCTAssertNil(d.visibleText())
    }

    func testSameTextRefreshesWindow() {
        var d = display
        d.apply("同一条", now: 100)
        d.apply("同一条", now: 101.5)                   // 相同文字也重新计时
        let visible = d.apply(nil, now: 102.0)          // 距上次展示只有 0.5 秒
        XCTAssertEqual(visible, "同一条")
    }

    func testClearWhenNothingShownIsNoop() {
        var d = display
        let visible = d.apply(nil, now: 50)
        XCTAssertNil(visible)
        XCTAssertNil(d.visibleText())
    }
}
