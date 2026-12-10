import XCTest
@testable import QuiteNote

/// 快剪窗口的层级（#215）：录完之后它是唯一要操作的窗口，得压在自家的悬浮面板和便利贴上面
@MainActor
final class RecordingEditorLevelTests: XCTestCase {

    func testEditorSitsAboveTheFloatingPanelAndStickyNotes() {
        // 主悬浮面板是 .mainMenu + 2、便利贴是 .mainMenu + 1（FloatingPanelController）
        XCTAssertGreaterThan(V2RecordingPreviewController.windowLevel.rawValue,
                             NSWindow.Level.mainMenu.rawValue + 2)
    }

    func testScreenshotAndRecordingOverlaysStayAboveTheEditor() {
        // 截图遮罩、录制红框和控制条在 .screenSaver 层；它们始终比快剪高（快剪开着时不会再起截图会话，但层级关系别写反）
        XCTAssertLessThan(V2RecordingPreviewController.windowLevel.rawValue, NSWindow.Level.screenSaver.rawValue)
    }
}
