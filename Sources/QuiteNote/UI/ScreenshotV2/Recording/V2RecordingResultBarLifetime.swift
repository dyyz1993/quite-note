import Foundation

/// 录完后的结果条上能做的事（#197）
enum RecordingResultAction: Equatable {
    case copyVideo
    /// 转成 GIF 并放进剪贴板（#202）。转的时候条不收：按钮上显示进度
    case makeGIF
    case openEditor
    case saveToNotes
    case showInFinder
    case copyPath

    /// 做完这个动作结果条要不要收起。复制类的留着——让人看到「已复制」，还能接着点别的；
    /// 其余的会把用户带走（快剪 / 访达），或者事情已经办完（存入闪记）
    var dismissesBar: Bool {
        switch self {
        case .copyVideo, .makeGIF, .copyPath:
            return false
        case .openEditor, .saveToNotes, .showInFinder:
            return true
        }
    }
}

/// 结果条什么时候自己收起（#197）。纯值类型，可单测。
///
/// 结果条不抢前台——用户可以接着在原来的应用里干活，它浮在控制条原来的位置。
/// 没人碰它 `autoDismissAfter` 秒就收起；指针停在它上面时不收（正在看、正要点）；
/// 指针移开时重新计时。
struct RecordingResultBarLifetime: Equatable {
    /// 不碰它多久自动收起
    static let autoDismissAfter: TimeInterval = 8

    /// 这一轮计时的起点（弹出那一刻，或指针最近一次移开的时刻）
    private(set) var timedFrom: TimeInterval = 0
    /// 指针什么时候停进来的；nil = 现在不在条上
    private(set) var hoverEnteredAt: TimeInterval?

    /// 刚弹出来
    mutating func shown(now: TimeInterval) {
        timedFrom = now
        hoverEnteredAt = nil
    }

    /// 指针进出。移开的那一刻重新计时——给人完整的 `autoDismissAfter` 秒，而不是接着算停留前剩下的
    mutating func hoverChanged(entered: Bool, now: TimeInterval) {
        hoverEnteredAt = entered ? now : nil
        if !entered {
            timedFrom = now
        }
    }

    func shouldAutoDismiss(now: TimeInterval) -> Bool {
        guard hoverEnteredAt == nil else { return false }
        return now - timedFrom >= Self.autoDismissAfter
    }
}

/// 结果条摆在哪（#197）。纯函数，可单测。
enum RecordingResultBarGeometry {
    /// 横向对齐锚条（控制条）的中线，纵向和它同一行；整条钳在可见区内（不压 Dock、不出屏）。
    /// 没有锚条就落到可见区底部居中。
    static func frame(size: CGSize, anchor: CGRect?, visible: CGRect) -> CGRect {
        var origin: CGPoint
        if let anchor {
            origin = CGPoint(x: anchor.midX - size.width / 2,
                             y: anchor.minY + (anchor.height - size.height) / 2)
        } else {
            origin = CGPoint(x: visible.midX - size.width / 2, y: visible.minY + 20)
        }
        origin.x = max(visible.minX + 8, min(origin.x, visible.maxX - size.width - 8))
        origin.y = max(visible.minY + 8, min(origin.y, visible.maxY - size.height - 8))
        return CGRect(origin: origin, size: size)
    }
}
