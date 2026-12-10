import Foundation

/// 录制中的热键（#199）。键位先写死、不进设置页——控制条按钮上直接写着键帽，用户不用去别处找。
///
/// ⌥⌘. 停止 / ⌥⌘, 暂停·继续 / ⌥⌘⌫ 连按两次取消。只在录制进行中生效（处理入口都先看 `isRunning`），
/// 平时不抢别的应用的组合键。
enum V2RecordingHotkeys {
    enum Key: Equatable {
        case pause
        case stop
        case cancel

        /// 按钮上显示的键帽
        var keyCap: String {
            switch self {
            case .pause: return "⌥⌘,"
            case .stop: return "⌥⌘."
            case .cancel: return "⌥⌘⌫ ×2"
            }
        }
    }

    /// 录制中按 Esc 时的提示（Esc 不停止录制：用户会试这个键，以前是没有任何反应）
    static let escapeHint = "录制中：⌥⌘. 停止 · ⌥⌘, 暂停"
    /// 取消热键第一下
    static let cancelArmedHint = "再按一次 ⌥⌘⌫ 取消录制"
}

/// 「连按两次才算」的防误触（取消录制会丢掉整段，不能一下误触就没）。
/// 第一次按下只是上膛并提示；窗口期内再按一次才执行；过了窗口重新算。
struct DoublePressArming: Equatable {
    static let window: TimeInterval = 1.5

    private(set) var armedAt: TimeInterval?

    /// 这次按下算不算确认
    mutating func press(now: TimeInterval) -> Bool {
        if let armedAt, now - armedAt <= Self.window {
            self.armedAt = nil
            return true
        }
        armedAt = now
        return false
    }

    /// 录制以别的方式结束之后清掉上膛状态
    mutating func disarm() {
        armedAt = nil
    }
}
