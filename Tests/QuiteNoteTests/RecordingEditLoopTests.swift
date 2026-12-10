import XCTest
@testable import QuiteNote

/// 快剪的成片循环判定。以前真实时长没读到也循环：那时时间线上是 1 秒的占位片段，
/// 画面每播到 1 秒就跳回开头（2026-12-11 测试机上量到：打开快剪后的头 3.4 秒一直这样）。
final class RecordingEditLoopTests: XCTestCase {

    func testRestartsWhenThePlayheadReachesTheEndOfTheMovie() {
        XCTAssertTrue(RecordingEditLoop.shouldRestart(currentTime: 5.33, keepDuration: 5.37, duration: 5.37))
        XCTAssertTrue(RecordingEditLoop.shouldRestart(currentTime: 5.37, keepDuration: 5.37, duration: 5.37))
        // 播放头冲过头（周期回调间隔 1/30 秒）也算到了
        XCTAssertTrue(RecordingEditLoop.shouldRestart(currentTime: 5.4, keepDuration: 5.37, duration: 5.37))
    }

    func testRestartsAtTheEndOfWhatIsKeptAfterCutting() {
        // 删掉了后半段：成片只剩 3 秒，播到 3 秒就回去，不是播到素材末尾
        XCTAssertTrue(RecordingEditLoop.shouldRestart(currentTime: 2.96, keepDuration: 3, duration: 9.5))
        XCTAssertFalse(RecordingEditLoop.shouldRestart(currentTime: 3.5, keepDuration: 6.5, duration: 9.5))
    }

    func testDoesNotRestartWhileTheRealDurationIsUnknown() {
        // 占位片段是 1 秒：以前播到 0.95 秒就跳回开头
        XCTAssertFalse(RecordingEditLoop.shouldRestart(currentTime: 0.96, keepDuration: 1, duration: 0))
        XCTAssertFalse(RecordingEditLoop.shouldRestart(currentTime: 4.2, keepDuration: 1, duration: 0))
    }

    func testDoesNotRestartBeforeTheEnd() {
        XCTAssertFalse(RecordingEditLoop.shouldRestart(currentTime: 0, keepDuration: 5.37, duration: 5.37))
        XCTAssertFalse(RecordingEditLoop.shouldRestart(currentTime: 2.5, keepDuration: 5.37, duration: 5.37))
        XCTAssertFalse(RecordingEditLoop.shouldRestart(currentTime: 5.31, keepDuration: 5.37, duration: 5.37))
    }

    func testNeverLoopsAnEmptyCut() {
        XCTAssertFalse(RecordingEditLoop.shouldRestart(currentTime: 0.1, keepDuration: 0.1, duration: 5.37))
        XCTAssertFalse(RecordingEditLoop.shouldRestart(currentTime: 3, keepDuration: 0, duration: 5.37))
    }
}
