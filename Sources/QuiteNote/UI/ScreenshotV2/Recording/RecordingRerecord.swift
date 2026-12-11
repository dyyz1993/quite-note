import CoreGraphics
import Foundation

/// ⌥⌘⇧S「再录一次」（#200）：沿用上次录制的选区直接开录，不用再走一遍「发起截图 → 拖选区 → ⌘R」。
///
/// 上次选区按屏存的是归一化坐标（`PreferencesManager.lastRecordingSelection`，从第一版起就在写、一直没人读）。
/// 这里只做「按下去之后该干什么」的判断，纯函数，`RecordingRerecordTests`。
enum V2RecordingRerecord {

    /// 按下热键之后该做什么
    enum Plan: Equatable {
        /// 上次录的那块屏还在、选区还原得出来：直接在它上面开录（选区是那块屏的局部坐标）
        case record(displayID: CGDirectDisplayID, selection: CGRect)
        /// 还没录过
        case neverRecorded
        /// 上次录的那块屏现在不在，或者分辨率变了、选区落到了屏幕外
        case selectionUnavailable
    }

    /// 选区小于这个尺寸就不录（和 `start()` 的下限一致）
    static let minimumSelectionSize: CGFloat = 16

    /// - Parameters:
    ///   - normalizedRect: 存下来的归一化选区（0…1，相对那块屏的点尺寸）
    ///   - displayID: 存下来的屏
    ///   - screens: 现在接着的屏：id + 点尺寸
    static func plan(normalizedRect: CGRect?, displayID: CGDirectDisplayID?,
                     screens: [(id: CGDirectDisplayID, pointSize: CGSize)]) -> Plan {
        guard let normalizedRect, normalizedRect.width > 0, normalizedRect.height > 0, let displayID else {
            return .neverRecorded
        }
        guard let screen = screens.first(where: { $0.id == displayID }), screen.pointSize.width > 0, screen.pointSize.height > 0 else {
            return .selectionUnavailable
        }
        let size = screen.pointSize
        let rect = CGRect(x: normalizedRect.minX * size.width,
                          y: normalizedRect.minY * size.height,
                          width: normalizedRect.width * size.width,
                          height: normalizedRect.height * size.height)
        let resolved = rect.intersection(CGRect(origin: .zero, size: size))
        guard resolved.width >= minimumSelectionSize, resolved.height >= minimumSelectionSize else {
            return .selectionUnavailable
        }
        return .record(displayID: displayID, selection: resolved)
    }

    /// 热键（截图 ⌘⇧S 多按一个 ⌥ = 用上次的区域直接录）
    static let keyCap = "⌥⌘⇧S"
    static let neverRecordedHint = "还没录过：先按 ⌘⇧S 框选一次要录的区域"
    static let selectionUnavailableHint = "上次录的区域不在了：重新框选一次"
}
