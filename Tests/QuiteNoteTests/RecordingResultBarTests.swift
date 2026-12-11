import AppKit
import XCTest
@testable import QuiteNote

/// 录完后的结果条（#197）：控制条原地变成结果条，不弹快剪、不抢前台；
/// 成片（视频本体）在停止那一刻进剪贴板，回聊天框 ⌘V 就能发。
final class RecordingResultBarTests: XCTestCase {

    // MARK: - 什么时候自己收起

    func testBarStaysUntilAutoDismissDeadline() {
        var lifetime = RecordingResultBarLifetime()
        lifetime.shown(now: 100)
        XCTAssertFalse(lifetime.shouldAutoDismiss(now: 100 + RecordingResultBarLifetime.autoDismissAfter - 0.1))
        XCTAssertTrue(lifetime.shouldAutoDismiss(now: 100 + RecordingResultBarLifetime.autoDismissAfter))
    }

    /// 指针停在条上（正在看、正要点）：不收
    func testHoveringKeepsTheBar() {
        var lifetime = RecordingResultBarLifetime()
        lifetime.shown(now: 100)
        lifetime.hoverChanged(entered: true, now: 103)
        XCTAssertFalse(lifetime.shouldAutoDismiss(now: 100 + RecordingResultBarLifetime.autoDismissAfter + 30))
    }

    /// 指针移开时重新计时，给完整的一轮，而不是接着算停留前剩下的
    func testLeavingRestartsTheFullWindow() {
        var lifetime = RecordingResultBarLifetime()
        lifetime.shown(now: 100)
        lifetime.hoverChanged(entered: true, now: 103)
        lifetime.hoverChanged(entered: false, now: 110)
        XCTAssertFalse(lifetime.shouldAutoDismiss(now: 110 + RecordingResultBarLifetime.autoDismissAfter - 0.1),
                       "刚移开就收走，用户会来不及点")
        XCTAssertTrue(lifetime.shouldAutoDismiss(now: 110 + RecordingResultBarLifetime.autoDismissAfter))
    }

    // MARK: - 哪些动作做完就收

    func testCopyActionsKeepTheBarAndOthersDismissIt() {
        XCTAssertFalse(RecordingResultAction.copyVideo.dismissesBar, "复制完还要让人看到「已复制」，可能再点别的")
        XCTAssertFalse(RecordingResultAction.copyPath.dismissesBar)
        XCTAssertFalse(RecordingResultAction.makeGIF.dismissesBar, "转 GIF 的时候条不能收：按钮上显示着进度（#202）")
        XCTAssertTrue(RecordingResultAction.openEditor.dismissesBar, "快剪窗口接着打开，结果条让位")
        XCTAssertTrue(RecordingResultAction.saveToNotes.dismissesBar)
        XCTAssertTrue(RecordingResultAction.showInFinder.dismissesBar)
    }

    // MARK: - 状态行说什么（#202）

    /// 转 GIF 的时候视频其实还在剪贴板里，但要说「正在转」——以前先看「视频在不在」，转的过程里状态行一直是「已复制到剪贴板」
    func testStatusPrefersConvertingThenGifThenVideo() {
        typealias Status = RecordingResultStatus
        XCTAssertEqual(Status.current(copied: true, gifCopied: false, gifProgress: 0.45, gifBytes: 0),
                       Status.convertingGIF(progress: 0.45))
        XCTAssertEqual(Status.current(copied: true, gifCopied: true, gifProgress: nil, gifBytes: 341_639),
                       Status.gifCopied(megabytes: Double(341_639) / 1_048_576))
        XCTAssertEqual(Status.current(copied: true, gifCopied: false, gifProgress: nil, gifBytes: 0), Status.copied)
        XCTAssertEqual(Status.current(copied: false, gifCopied: false, gifProgress: nil, gifBytes: 0), Status.fileName)
    }

    func testStatusText() {
        XCTAssertEqual(RecordingResultStatus.convertingGIF(progress: 0.45).text, "正在转 GIF… 45%")
        XCTAssertEqual(RecordingResultStatus.convertingGIF(progress: 1).text, "正在转 GIF… 100%")
        XCTAssertEqual(RecordingResultStatus.gifCopied(megabytes: 0.34).text, "GIF 已复制（0.3 MB），去聊天框 ⌘V 就能发")
        XCTAssertEqual(RecordingResultStatus.gifCopied(megabytes: 0).text, "GIF 已复制，去聊天框 ⌘V 就能发",
                       "不知道体积就别报一个 0.0 MB")
        XCTAssertEqual(RecordingResultStatus.copied.text, "已复制到剪贴板，去聊天框 ⌘V 就能发")
        XCTAssertEqual(RecordingResultStatus.fileName.text, "")
    }

    func testStatusIcons() {
        XCTAssertTrue(RecordingResultStatus.convertingGIF(progress: 0.1).showsSpinner)
        XCTAssertFalse(RecordingResultStatus.convertingGIF(progress: 0.1).showsCheckmark)
        XCTAssertTrue(RecordingResultStatus.gifCopied(megabytes: 0.3).showsCheckmark)
        XCTAssertTrue(RecordingResultStatus.copied.showsCheckmark)
        XCTAssertFalse(RecordingResultStatus.fileName.showsCheckmark)
        XCTAssertFalse(RecordingResultStatus.fileName.showsSpinner)
    }

    // MARK: - 摆在哪

    private let visible = CGRect(x: 0, y: 50, width: 1440, height: 850)   // 1440×900，底部 50 给 Dock

    func testBarIsCenteredOnTheControlBar() {
        let control = CGRect(x: 97, y: 742, width: 524, height: 46)
        let bar = RecordingResultBarGeometry.frame(size: CGSize(width: 470, height: 54), anchor: control, visible: visible)
        XCTAssertEqual(bar.midX, control.midX, accuracy: 0.01)
        XCTAssertEqual(bar.midY, control.midY, accuracy: 0.01)
    }

    /// 控制条贴右缘时结果条比它宽：不能出屏，钳回可见区
    func testWideBarIsClampedInsideTheVisibleArea() {
        let control = CGRect(x: 900, y: 400, width: 524, height: 46)      // 右缘 1424，贴着屏幕右边
        let bar = RecordingResultBarGeometry.frame(size: CGSize(width: 600, height: 54), anchor: control, visible: visible)
        XCTAssertEqual(bar.maxX, visible.maxX - 8, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(bar.minX, visible.minX)
    }

    func testBarFallsBackToBottomCenterWithoutAnchor() {
        let bar = RecordingResultBarGeometry.frame(size: CGSize(width: 470, height: 54), anchor: nil, visible: visible)
        XCTAssertEqual(bar.midX, visible.midX, accuracy: 0.01)
        XCTAssertEqual(bar.minY, visible.minY + 20, accuracy: 0.01)
    }

    // MARK: - 窗口尺寸

    /// 结果条的窗口尺寸是量出来的。曾经先清掉宿主视图的 sizingOptions 再量——fittingSize 变成 0×0，
    /// 面板建出来就看不见（2026-12-10 测试机上整个结果条没出现，别的单测全绿）。
    @MainActor
    func testResultBarWindowHasVisibleSize() {
        let model = V2RecordingResultModel(fileURL: URL(fileURLWithPath: "/tmp/录屏 2026-12-10 20.43.24.mp4"))
        let hosting = ResultBarHostingView(rootView: V2RecordingResultBarView(model: model))
        let size = V2RecordingResultBarController.sizeOfContent(hosting)
        XCTAssertGreaterThan(size.width, 200, "结果条宽度量成了 \(size.width)，窗口会看不见")
        XCTAssertGreaterThan(size.height, 30, "结果条高度量成了 \(size.height)，窗口会看不见")
        XCTAssertLessThan(size.height, 90, "结果条是一条窄条，不该比 90 高")
        // 已知坏样本：先清再量是 0×0
        let bad = ResultBarHostingView(rootView: V2RecordingResultBarView(model: model))
        bad.sizingOptions = []
        XCTAssertEqual(bad.fittingSize, CGSize(width: 0, height: 0), "这条是上面那条断言的依据：先清后量就是零")
    }

    // MARK: - 剪贴板里放的是什么

    /// 用具名剪贴板，不碰用户的通用剪贴板。每个测试建一次——写成计算属性的话每访问一次就是一块新的空剪贴板
    /// （往 A 里写、从 B 里读；2026-12-10 托管 macos-15 上实红）
    // 用的时候写明类型（`let url: URL = fileURL`）：隐式解包的属性拿去推断常量，推出来的是可选类型，
    // 直接当参数传会编译失败（2026-12-10 托管机器上实红；开发机上没编译过测试文件）
    private var pasteboard: NSPasteboard!
    private var fileURL: URL!

    override func setUp() {
        super.setUp()
        pasteboard = NSPasteboard(name: NSPasteboard.Name("QuiteNoteTests.RecordingClipboard.\(UUID().uuidString)"))
        // 真实存在的文件：成片是落盘之后才进剪贴板的
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("录屏 2026-12-10 14.13.49-\(UUID().uuidString).mp4")
        try? Data(repeating: 0, count: 16).write(to: fileURL)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: fileURL)
        super.tearDown()
    }

    func testCopyVideoPutsTheFileItselfOnThePasteboard() {
        let url: URL = fileURL
        XCTAssertTrue(RecordingClipboard.copyVideo(at: url, to: pasteboard))
        XCTAssertTrue(RecordingClipboard.holdsVideo(url, in: pasteboard),
                      "「复制视频」放进去的必须是文件本身（file URL），聊天框才认得")
    }

    /// 以前自动放进剪贴板的是路径文本——这不是视频：holdsVideo 必须认不出来
    func testPathTextIsNotMistakenForTheVideo() {
        let url: URL = fileURL
        let board: NSPasteboard = pasteboard
        XCTAssertTrue(RecordingClipboard.copyPath(of: url, to: board))
        XCTAssertEqual(board.string(forType: .string), url.path)
        XCTAssertFalse(RecordingClipboard.holdsVideo(url, in: board))
    }

    func testCopyingSomethingElseClearsTheCopiedState() {
        let url: URL = fileURL
        let board: NSPasteboard = pasteboard
        RecordingClipboard.copyVideo(at: url, to: board)
        XCTAssertTrue(RecordingClipboard.holdsVideo(url, in: board))
        RecordingClipboard.copyPath(of: url, to: board)          // 用户接着点了「复制路径」
        XCTAssertFalse(RecordingClipboard.holdsVideo(url, in: board))
    }
}
