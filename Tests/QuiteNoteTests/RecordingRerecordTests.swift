import XCTest
@testable import QuiteNote

/// ⌥⌘⇧S「再录一次」（#200）的纯函数部分：上次选区还原得出来吗、退回框选后 Esc 的自动重复算不算按键
@MainActor
final class RecordingRerecordTests: XCTestCase {

    private let mainID: CGDirectDisplayID = 1000
    private let sideID: CGDirectDisplayID = 2000
    private var screens: [(id: CGDirectDisplayID, pointSize: CGSize)] {
        [(id: mainID, pointSize: CGSize(width: 1000, height: 800)),
         (id: sideID, pointSize: CGSize(width: 1440, height: 900))]
    }

    // MARK: - 没有可沿用的选区

    func testNeverRecorded() {
        XCTAssertEqual(
            V2RecordingRerecord.plan(normalizedRect: nil, displayID: nil, screens: screens),
            .neverRecorded)
        XCTAssertEqual(
            V2RecordingRerecord.plan(normalizedRect: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5),
                                     displayID: nil, screens: screens),
            .neverRecorded)
        // 存了零尺寸的旧值也当没录过
        XCTAssertEqual(
            V2RecordingRerecord.plan(normalizedRect: CGRect(x: 0.1, y: 0.1, width: 0, height: 0.5),
                                     displayID: mainID, screens: screens),
            .neverRecorded)
    }

    func testScreenGone() {
        let rect = CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        XCTAssertEqual(
            V2RecordingRerecord.plan(normalizedRect: rect, displayID: 7, screens: screens),
            .selectionUnavailable)
        XCTAssertEqual(
            V2RecordingRerecord.plan(normalizedRect: rect, displayID: mainID, screens: []),
            .selectionUnavailable)
    }

    // MARK: - 还原选区

    func testSameScreenRestoresTheOriginalRect() {
        let plan = V2RecordingRerecord.plan(
            normalizedRect: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.25),
            displayID: mainID, screens: screens)
        guard case .record(let displayID, let selection) = plan else {
            return XCTFail("应该直接开录，实际 \(plan)")
        }
        XCTAssertEqual(displayID, mainID)
        XCTAssertEqual(selection.minX, 100, accuracy: 0.0001)
        XCTAssertEqual(selection.minY, 160, accuracy: 0.0001)
        XCTAssertEqual(selection.width, 500, accuracy: 0.0001)
        XCTAssertEqual(selection.height, 200, accuracy: 0.0001)
    }

    func testPicksItsOwnScreenAmongSeveral() {
        // 选区记在副屏（1440×900）上：还原要按副屏的尺寸算，不是主屏的
        let plan = V2RecordingRerecord.plan(
            normalizedRect: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5),
            displayID: sideID, screens: screens)
        guard case .record(let displayID, let selection) = plan else {
            return XCTFail("应该直接开录，实际 \(plan)")
        }
        XCTAssertEqual(displayID, sideID)
        XCTAssertEqual(selection.minX, 720, accuracy: 0.0001)
        XCTAssertEqual(selection.width, 720, accuracy: 0.0001)
        XCTAssertEqual(selection.height, 450, accuracy: 0.0001)
    }

    func testResolutionChangedClampsToTheScreen() {
        // 上次在 1440×900 的屏上选了右下角；现在这块屏是 1280×720——选区还在，只是被屏边裁掉一截
        let plan = V2RecordingRerecord.plan(
            normalizedRect: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
            displayID: mainID,
            screens: [(id: mainID, pointSize: CGSize(width: 1280, height: 720))])
        guard case .record(_, let selection) = plan else {
            return XCTFail("应该直接开录，实际 \(plan)")
        }
        XCTAssertEqual(selection, CGRect(x: 640, y: 360, width: 640, height: 360))
    }

    func testTooSmallAfterClampingFallsBackToSelection() {
        // 屏幕换小了，上次那一小条选区裁完不到 16pt：不录，回截图重新框选
        let plan = V2RecordingRerecord.plan(
            normalizedRect: CGRect(x: 0.995, y: 0.5, width: 0.004, height: 0.2),
            displayID: mainID, screens: [(id: mainID, pointSize: CGSize(width: 1000, height: 800))])
        XCTAssertEqual(plan, .selectionUnavailable)
    }

    // MARK: - 退回框选那一下 Esc

    func testEscRepeatRightAfterAbortIsIgnored() {
        let now = DispatchTime.now()
        let ignoreUntil = now + .seconds(2)
        XCTAssertTrue(V2ScreenshotController.escRepeatIsIgnored(isRepeat: true, now: now, ignoreUntil: ignoreUntil))
        XCTAssertTrue(V2ScreenshotController.escRepeatIsIgnored(isRepeat: true, now: now + .milliseconds(1900), ignoreUntil: ignoreUntil))
        // 真的又按一下（不是自动重复）永远算数
        XCTAssertFalse(V2ScreenshotController.escRepeatIsIgnored(isRepeat: false, now: now, ignoreUntil: ignoreUntil))
        // 窗口过了、或者根本不是从倒计时退回来的：重复照常处理
        XCTAssertFalse(V2ScreenshotController.escRepeatIsIgnored(isRepeat: true, now: now + .milliseconds(2100), ignoreUntil: ignoreUntil))
        XCTAssertFalse(V2ScreenshotController.escRepeatIsIgnored(isRepeat: true, now: now, ignoreUntil: nil))
    }
}
