import Foundation

/// 起流流程的「这一轮还作数吗」凭证（#193）。
///
/// 起流要等系统的回调（`SCStream.startCapture`），可能很晚才回，也可能永不回。超时、取消、
/// 收尾都会让还在等的那一轮作废——它回来之后不许再动控制器的状态，否则会出现一段没有界面、
/// 停不掉的「幽灵录制」。纯值类型，可单测。
struct RecordingStartGate: Equatable {
    private(set) var current = 0

    /// 新一轮开始，返回这一轮的凭证
    mutating func begin() -> Int {
        current += 1
        return current
    }

    /// 在等的这一轮作废（超时 / 取消 / 收尾）。凭证只增不减：旧凭证永远不会再匹配，
    /// 之后 `begin()` 发出的新凭证也不会和任何旧凭证撞号。
    mutating func invalidate() {
        current += 1
    }

    /// 这个凭证还是当前这一轮的吗
    func isCurrent(_ token: Int) -> Bool {
        token == current && token > 0
    }
}
