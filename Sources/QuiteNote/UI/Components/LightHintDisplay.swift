import Foundation

/// 轻提示的显示节奏（纯逻辑，无 AppKit，可单测）。
///
/// 规则：
/// - 新文字来了立即替换（相同文字也算一次新展示）
/// - 上游的「清空」（RecordNotifier 2 秒后置 nil）只有等满最短展示才生效——
///   连发的提示不会被上一条的清空定时器腰斩（#191：取消 → 保存成功两条挨着时，第二条只剩 0.3 秒）
struct LightHintDisplay {
    /// 最短展示时长：不到这个时长不被上游清空
    let minDisplay: TimeInterval

    private(set) var text: String?
    private(set) var shownAt: TimeInterval = 0

    init(minDisplay: TimeInterval = 1.8) {
        self.minDisplay = minDisplay
    }

    /// 上游推来一个值（文字或清空）。返回此刻应显示的文字（nil = 收起）。
    @discardableResult
    mutating func apply(_ value: String?, now: TimeInterval) -> String? {
        if let value {
            text = value
            shownAt = now
            return value
        }
        guard let current = text else { return nil }
        if now - shownAt >= minDisplay {
            hide()
            return nil
        }
        return current            // 还没展示够，先留着
    }

    /// 当前显示中的文字
    func visibleText() -> String? {
        text
    }

    mutating func hide() {
        text = nil
        shownAt = 0
    }
}
