import XCTest
@testable import QuiteNote

/// 录制控制条的位置（#201）：自动定位的三级策略 + 「拖过的位置优先」+ 按屏记忆
/// 坐标系：AppKit 全局（左下原点）
final class RecordingControlBarPlacementTests: XCTestCase {

    private let barSize = CGSize(width: 520, height: 52)
    // 1440×900 的屏：上面菜单栏 25，下面 Dock 70
    private let screenFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let visible = CGRect(x: 0, y: 70, width: 1440, height: 805)

    private typealias Placement = V2RecordingControlBarPlacement

    // MARK: - 自动定位（三级）

    func testAutomaticGoesBelowTheSelection() {
        let selection = CGRect(x: 460, y: 400, width: 520, height: 300)   // 选区下沿 400
        let frame = Placement.automaticFrame(selection: selection, barSize: barSize, visible: visible)
        XCTAssertEqual(frame.minX, 460, accuracy: 0.001, "水平居中在选区下面")
        XCTAssertEqual(frame.minY, 400 - 12 - 52, accuracy: 0.001, "选区下方留 12pt")
    }

    func testAutomaticGoesAboveWhenThereIsNoRoomBelow() {
        let selection = CGRect(x: 460, y: 90, width: 520, height: 300)    // 下方只有 20pt，放不下
        let frame = Placement.automaticFrame(selection: selection, barSize: barSize, visible: visible)
        XCTAssertEqual(frame.minY, selection.maxY + 12, accuracy: 0.001, "改放选区上方")
    }

    func testAutomaticFallsInsideWhenNeitherSideFits() {
        // 几乎整屏的选区：下面放不下（选区贴着 Dock），上面也放不下（贴着菜单栏）→ 选区内部底部
        let selection = CGRect(x: 20, y: 75, width: 1400, height: 795)
        let frame = Placement.automaticFrame(selection: selection, barSize: barSize, visible: visible)
        XCTAssertEqual(frame.minY, selection.minY + 12, accuracy: 0.001)
        XCTAssertEqual(frame.midX, selection.midX, accuracy: 0.001)
    }

    func testAutomaticLiftsToTheMiddleWhenTheSelectionTouchesTheBottom() {
        // 选区下沿在可见区之下（选区盖住了 Dock 那一带）：内部底部也在屏外，抬到中部
        let selection = CGRect(x: 460, y: 0, width: 520, height: 875)
        let frame = Placement.automaticFrame(selection: selection, barSize: barSize, visible: visible)
        XCTAssertEqual(frame.midY, selection.midY, accuracy: 0.001)
    }

    func testAutomaticKeepsTheBarInsideTheVisibleAreaHorizontally() {
        let selection = CGRect(x: 1200, y: 400, width: 200, height: 300)  // 选区靠右
        let frame = Placement.automaticFrame(selection: selection, barSize: barSize, visible: visible)
        XCTAssertEqual(frame.maxX, visible.maxX - 8, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(frame.minX, visible.minX)

        let leftEdge = CGRect(x: 0, y: 400, width: 200, height: 300)
        XCTAssertEqual(Placement.automaticFrame(selection: leftEdge, barSize: barSize, visible: visible).minX,
                       visible.minX + 8, accuracy: 0.001)
    }

    // MARK: - 拖过的位置优先

    func testNoRememberedPositionMeansAutomatic() {
        XCTAssertNil(Placement.rememberedFrame(nil, barSize: barSize, screenFrame: screenFrame, visible: visible))
    }

    func testRememberedPositionIsRestoredOnTheSameScreen() {
        let origin = CGPoint(x: 300, y: 500)
        let remembered = Placement.remembered(origin: origin, screenFrame: screenFrame)
        let frame = Placement.rememberedFrame(remembered, barSize: barSize, screenFrame: screenFrame, visible: visible)
        XCTAssertEqual(frame?.origin.x ?? -1, 300, accuracy: 0.01)
        XCTAssertEqual(frame?.origin.y ?? -1, 500, accuracy: 0.01)
    }

    func testRememberedPositionIsRelativeToTheScreenNotTheGlobalOrigin() {
        // 副屏：全局坐标原点不在它的左上角，记的必须是「相对这块屏」的位置
        let sideScreen = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
        let remembered = Placement.remembered(origin: CGPoint(x: 1440 + 100, y: -200 + 200), screenFrame: sideScreen)
        XCTAssertEqual(remembered?.x ?? -1, 100.0 / 1920.0, accuracy: 0.0001)
        XCTAssertEqual(remembered?.y ?? -1, 200.0 / 1080.0, accuracy: 0.0001)
        // 屏幕挪了位置（改了排列）：还原出来的还是屏内同一个相对位置
        let moved = sideScreen.offsetBy(dx: -1440, dy: 900)
        let frame = Placement.rememberedFrame(remembered, barSize: barSize, screenFrame: moved,
                                              visible: moved.insetBy(dx: 0, dy: 25))
        XCTAssertEqual(frame?.origin.x ?? -1, moved.minX + 100, accuracy: 0.5)
    }

    func testRememberedPositionIsPulledBackWhenTheScreenGotSmaller() {
        // 在大屏上把控制条拖到了右上角；换成小屏 / 分辨率变低后，归一化坐标换算出来会跑到屏外
        let remembered = Placement.Remembered(x: 0.98, y: 0.98)
        let frame = Placement.rememberedFrame(remembered, barSize: barSize, screenFrame: screenFrame, visible: visible)
        XCTAssertEqual(frame?.maxX ?? -1, visible.maxX, accuracy: 0.001)
        XCTAssertEqual(frame?.maxY ?? -1, visible.maxY, accuracy: 0.001, "整条留在可见区内，不压菜单栏")
    }

    // MARK: - 拖动

    func testDraggingMovesTheBarByTheDelta() {
        let origin = Placement.draggedOrigin(pressOrigin: CGPoint(x: 300, y: 400), delta: CGPoint(x: 40, y: -25),
                                             barSize: barSize, visible: visible)
        XCTAssertEqual(origin.x, 340, accuracy: 0.001)
        XCTAssertEqual(origin.y, 375, accuracy: 0.001)
    }

    func testDraggingCannotPushTheBarOffTheVisibleArea() {
        let origin = Placement.draggedOrigin(pressOrigin: CGPoint(x: 300, y: 400), delta: CGPoint(x: 5000, y: -5000),
                                             barSize: barSize, visible: visible)
        XCTAssertEqual(origin.x, visible.maxX - barSize.width, accuracy: 0.001)
        XCTAssertEqual(origin.y, visible.minY, accuracy: 0.001)
        let topLeft = Placement.draggedOrigin(pressOrigin: CGPoint(x: 300, y: 400), delta: CGPoint(x: -5000, y: 5000),
                                              barSize: barSize, visible: visible)
        XCTAssertEqual(topLeft.x, visible.minX, accuracy: 0.001)
        XCTAssertEqual(topLeft.y, visible.maxY - barSize.height, accuracy: 0.001)
    }

    // MARK: - 偏好：按显示器存

    func testPositionIsStoredPerDisplayAndCanBeForgotten() {
        let key = PreferencesManager.recordingControlBarPositionsKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        XCTAssertTrue(PreferencesManager.resettableKeys.contains(key), "resetAll 要能清掉它")
        let prefs = PreferencesManager.shared
        let main: CGDirectDisplayID = 0x1234, side: CGDirectDisplayID = 0x5678
        prefs.setRecordingControlBarPosition(nil, displayID: main)

        XCTAssertNil(prefs.recordingControlBarPosition(displayID: main), "没拖过就没有记录")

        prefs.setRecordingControlBarPosition(Placement.Remembered(x: 0.25, y: 0.75), displayID: main)
        prefs.setRecordingControlBarPosition(Placement.Remembered(x: 0.5, y: 0.5), displayID: side)
        XCTAssertEqual(prefs.recordingControlBarPosition(displayID: main), Placement.Remembered(x: 0.25, y: 0.75))
        XCTAssertEqual(prefs.recordingControlBarPosition(displayID: side), Placement.Remembered(x: 0.5, y: 0.5))
        XCTAssertNil(prefs.recordingControlBarPosition(displayID: 99), "别的屏不受影响")

        // 连按两下抓手 = 忘掉这一块屏的，别的屏还记着
        prefs.setRecordingControlBarPosition(nil, displayID: main)
        XCTAssertNil(prefs.recordingControlBarPosition(displayID: main))
        XCTAssertEqual(prefs.recordingControlBarPosition(displayID: side), Placement.Remembered(x: 0.5, y: 0.5))
    }
}
