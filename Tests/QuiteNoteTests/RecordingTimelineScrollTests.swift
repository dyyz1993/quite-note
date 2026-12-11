import CoreGraphics
import XCTest
@testable import QuiteNote

/// 快剪时间线的横向位置。以前播放头不管内容多宽都固定在视口正中：一打开内容从正中开始画，
/// 左半边是空的（2026-12-11 测试机上量到：980pt 宽的快剪窗口里空出 441pt）。
final class RecordingTimelineScrollTests: XCTestCase {

    /// 时间线视口（快剪窗口 980pt 宽，去掉 84pt 的轨头）
    let viewport: CGFloat = 896

    private func placement(_ playhead: Double, zoom: Double, duration: Double,
                           viewportWidth: CGFloat? = nil) -> RecordingTimelineScroll.Placement {
        RecordingTimelineScroll.placement(playhead: playhead, zoom: zoom, duration: duration,
                                          viewportWidth: viewportWidth ?? viewport)
    }

    // MARK: - 整段放得下

    func testAClipThatFitsStartsAtTheLeftEdgeWithThePlayheadOnIt() {
        // 5.37 秒 × 162px/s = 870pt：自适应缩放之后正好占满视口（减去两边留白）
        let start = placement(0, zoom: 162, duration: 5.37)
        XCTAssertEqual(start.content, 12, accuracy: 0.001)
        XCTAssertEqual(start.playhead, 12, accuracy: 0.001)
    }

    func testTheWholeClipIsVisibleFromTheMomentItOpens() {
        // 自适应缩放之后内容正好占满视口（减去两边留白）：播到末尾时播放头落在右边的留白上
        let fit = Double(viewport - RecordingTimelineScroll.inset * 2) / 5.37
        let end = placement(5.37, zoom: fit, duration: 5.37)
        // 播放到末尾时播放头在视口右边、内容一步没滑
        XCTAssertEqual(end.content, 12, accuracy: 0.001)
        XCTAssertEqual(end.playhead, viewport - 12, accuracy: 0.01)
    }

    func testThePlayheadWalksAcrossTheClipWhileTheClipStandsStill() {
        let fit = Double(viewport - RecordingTimelineScroll.inset * 2) / 5.37
        let half = placement(5.37 / 2, zoom: fit, duration: 5.37)
        XCTAssertEqual(half.content, 12, accuracy: 0.001)
        XCTAssertEqual(half.playhead, viewport / 2, accuracy: 0.01)
    }

    func testZoomingOutKeepsTheClipOnTheLeft() {
        let small = placement(2, zoom: 10, duration: 5.37)
        XCTAssertEqual(small.content, 12, accuracy: 0.001)
        XCTAssertEqual(small.playhead, 32, accuracy: 0.001)
    }

    // MARK: - 内容比视口宽

    func testALongClipKeepsThePlayheadInTheMiddleOnceItGetsThere() {
        // 120 秒 × 10px/s = 1200pt（缩到下限也放不下）
        let atStart = placement(0, zoom: 10, duration: 120)
        XCTAssertEqual(atStart.content, 12, accuracy: 0.001)
        // 播放头还没走到正中：内容不动，播放头从左边走过去
        let walking = placement(30, zoom: 10, duration: 120)
        XCTAssertEqual(walking.content, 12, accuracy: 0.001)
        XCTAssertEqual(walking.playhead, 312, accuracy: 0.001)
        // 到了正中：播放头停住，内容开始滑
        let centre = placement(60, zoom: 10, duration: 120)
        XCTAssertEqual(centre.playhead, viewport / 2, accuracy: 0.001)
        XCTAssertEqual(centre.content, viewport / 2 - 600, accuracy: 0.001)
    }

    func testALongClipStopsSlidingAtItsEnd() {
        let end = placement(120, zoom: 10, duration: 120)
        XCTAssertEqual(end.content, viewport - 12 - 1200, accuracy: 0.001)
        XCTAssertEqual(end.playhead, viewport - 12, accuracy: 0.001)
    }

    // MARK: - 不变式

    func testTheContentNeverShowsAGapBeforeOrAfterItself() {
        for (zoom, duration) in [(162.0, 5.37), (10.0, 120.0), (400.0, 600.0), (100.0, 0.5)] {
            let contentWidth = CGFloat(duration * zoom)
            var step = 0.05
            if duration / step > 600 { step = duration / 600 }
            var playhead = 0.0
            while playhead <= duration + 0.0001 {
                let p = placement(playhead, zoom: zoom, duration: duration)
                XCTAssertLessThanOrEqual(p.content, 12 + 0.001, "\(zoom)x \(duration)s @ \(playhead)")
                XCTAssertGreaterThanOrEqual(p.content, min(12, viewport - 12 - contentWidth) - 0.001,
                                            "\(zoom)x \(duration)s @ \(playhead)")
                XCTAssertGreaterThanOrEqual(p.playhead, 12 - 0.001)
                XCTAssertLessThanOrEqual(p.playhead, viewport - 12 + 0.001)
                // 播放头永远落在内容上
                XCTAssertEqual(p.playhead - p.content, CGFloat(playhead * zoom), accuracy: 0.001)
                playhead += step
            }
        }
    }

    func testMovingThePlayheadForwardNeverSlidesTheContentRight() {
        var last = placement(0, zoom: 10, duration: 120).content
        for playhead in stride(from: 1.0, through: 120, by: 1.0) {
            let content = placement(playhead, zoom: 10, duration: 120).content
            XCTAssertLessThanOrEqual(content, last + 0.001)
            last = content
        }
    }

    func testFitZoomLeavesTheClipExactlyBetweenTheInsets() {
        // 自适应缩放 = (视口宽 − 两边留白) ÷ 时长：照这个算出来的内容左沿贴着留白、右沿也贴着
        let duration = 23.4
        let zoom = Double(viewport - RecordingTimelineScroll.inset * 2) / duration
        let p = placement(duration, zoom: zoom, duration: duration)
        XCTAssertEqual(p.content, RecordingTimelineScroll.inset, accuracy: 0.001)
        XCTAssertEqual(p.playhead, viewport - RecordingTimelineScroll.inset, accuracy: 0.001)
    }

    func testAVeryNarrowViewportStillPutsThePlayheadInsideIt() {
        let p = placement(3, zoom: 50, duration: 10, viewportWidth: 40)
        XCTAssertGreaterThanOrEqual(p.playhead, 0)
        XCTAssertLessThanOrEqual(p.playhead, 40)
    }

    // MARK: - 刻度尺上的文字

    func testRulerLabelsAtEitherEndAreAlignedInwards() {
        // 刻度在内容左沿 / 右沿上的那两格：居中画会有一半被裁掉（「0:00」只剩「00」）
        XCTAssertEqual(RecordingTimelineScroll.labelAnchor(x: 0, contentWidth: 870), .leading)
        XCTAssertEqual(RecordingTimelineScroll.labelAnchor(x: 870, contentWidth: 870), .trailing)
        XCTAssertEqual(RecordingTimelineScroll.labelAnchor(x: 127, contentWidth: 870), .center)
        XCTAssertEqual(RecordingTimelineScroll.labelAnchor(x: 743, contentWidth: 870), .center)
    }
}
