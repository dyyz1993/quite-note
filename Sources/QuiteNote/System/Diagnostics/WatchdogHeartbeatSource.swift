import AppKit
import Foundation

/// 主线程看门狗的心跳源：每 0.25s 打一次点。真卡死时下面两个来源一起停。
///
/// - 主队列上的 asyncAfter 链：平时靠它，主线程被堵住时自然停。
/// - 主 run loop 上的定时器，注册进 common / 模态面板 / 菜单与拖拽跟踪三种模式。
///
/// 第二个来源是给「在主线程并发任务里调 `runModal()`」准备的（#196）：那时嵌套的模态循环排不进
/// 主队列，上面那条链整段停掉——面板明明能点能打字，看门狗却记成「主线程卡死」还白采一次样。
/// 2026-12-10 在 macOS 13 上实测：面板开 2 秒，主队列心跳 0 次，这种定时器 9 次。
/// 在事件回调里调 `runModal()`（设置页的按钮）没有这个问题。
enum WatchdogHeartbeatSource {
    static let interval: TimeInterval = 0.25

    /// 调一次即可；`onBeat` 都在主线程上回调。在哪个线程调都行——装定时器和第一次打点都排到主线程上做。
    static func start(onBeat: @escaping () -> Void) {
        DispatchQueue.main.async {
            func beat() {
                onBeat()
                DispatchQueue.main.asyncAfter(deadline: .now() + interval) { beat() }
            }
            beat()

            let timer = Timer(timeInterval: interval, repeats: true) { _ in onBeat() }
            for mode in [RunLoop.Mode.common, .modalPanel, .eventTracking] {
                RunLoop.main.add(timer, forMode: mode)
            }
        }
    }
}
