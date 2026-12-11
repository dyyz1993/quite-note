import AppKit
import XCTest
@testable import QuiteNote

/// 看门狗心跳源（#196）：在主线程并发任务里调 `runModal()` 时，主队列上的心跳整段停掉，
/// 面板能点能打字却被记成「主线程卡死 10 秒」（2026-12-10 探针实录）。
/// 这里的复现不弹任何窗口：在主队列的 block 里把主 run loop 嵌套进模态模式跑一小段——
/// 这就是「任务里调 runModal」时心跳源的处境（macOS 13 实测：旧的主队列心跳在这种处境里 0 次）。
final class WatchdogHeartbeatSourceTests: XCTestCase {

    private final class Counter {
        private let lock = NSLock()
        private var stored = 0
        var value: Int { lock.lock(); defer { lock.unlock() }; return stored }
        func set(_ value: Int) { lock.lock(); stored = value; lock.unlock() }
        func increment() { lock.lock(); stored += 1; lock.unlock() }
    }

    /// 在主队列的 block 里嵌套跑模态模式的循环 `seconds` 秒，返回这段时间里心跳跳了几次；没跑到返回 nil
    private func beatsInsideModalLoopRunFromMainQueueBlock(seconds: TimeInterval) -> Int? {
        let counter = Counter()
        WatchdogHeartbeatSource.start { counter.increment() }

        let outcome = Counter()          // -1 = 还没结果，>= 0 = 跳的次数
        outcome.set(-1)
        DispatchQueue.main.async {
            let before = counter.value
            let until = Date() + seconds
            while Date() < until { RunLoop.main.run(mode: .modalPanel, before: until) }
            outcome.set(counter.value - before)
        }
        let deadline = Date() + seconds + 5
        while outcome.value < 0, Date() < deadline {
            RunLoop.main.run(until: Date() + 0.05)
        }
        return outcome.value >= 0 ? outcome.value : nil
    }

    func testHeartbeatKeepsBeatingInsideModalLoopRunFromMainQueueBlock() {
        // 0.9 秒、间隔 0.25 秒：至少 2 次；旧的主队列心跳在这里是 0 次
        let beats = beatsInsideModalLoopRunFromMainQueueBlock(seconds: 0.9)
        XCTAssertNotNil(beats, "主队列的 block 没跑完，测试本身没成立")
        XCTAssertGreaterThanOrEqual(beats ?? 0, 2, "模态面板开着的时候心跳不能停——否则看门狗把它记成卡死")
    }

    func testHeartbeatAlsoBeatsInNormalRunLoop() {
        let counter = Counter()
        WatchdogHeartbeatSource.start { counter.increment() }
        RunLoop.main.run(until: Date() + 0.9)
        XCTAssertGreaterThanOrEqual(counter.value, 2)
    }
}
