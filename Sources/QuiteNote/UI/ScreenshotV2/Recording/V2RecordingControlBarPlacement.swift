import Foundation
import CoreGraphics

/// 录制控制条摆在哪（#201）：用户拖过的位置优先，没拖过才自动摆。纯函数，单测在 RecordingControlBarPlacementTests
enum V2RecordingControlBarPlacement {

    /// 用户拖过的位置：相对该屏 frame 左上角的归一化坐标（换分辨率、改排列后仍落在同一块地方）
    struct Remembered: Equatable {
        let x: Double
        let y: Double
    }

    static func remembered(origin: CGPoint, screenFrame: CGRect) -> Remembered? {
        guard screenFrame.width > 0, screenFrame.height > 0 else { return nil }
        return Remembered(x: Double(origin.x - screenFrame.minX) / Double(screenFrame.width),
                          y: Double(origin.y - screenFrame.minY) / Double(screenFrame.height))
    }

    /// 自动定位（复用截图工具栏 V2FloatingToolbar 的策略，换算到 AppKit 全局坐标）：
    /// ① 选区下方 → ② 选区上方 → ③ 选区内部底部（全屏选区兜底）；
    /// X 方向钳制在可见区内，保证控制条任何情况下都完整可见、不压 Dock
    static func automaticFrame(selection globalRect: CGRect, barSize: CGSize, visible: CGRect) -> CGRect {
        let spacing: CGFloat = 12

        var x = globalRect.midX - barSize.width / 2
        x = max(visible.minX + 8, min(x, visible.maxX - barSize.width - 8))

        var y: CGFloat
        let below = globalRect.minY - spacing - barSize.height
        let above = globalRect.maxY + spacing
        if below >= visible.minY {
            y = below
        } else if above + barSize.height <= visible.maxY {
            y = above
        } else {
            // 全屏/贴边选区：放进选区内部底部；选区本身贴可见区底部时抬到中部
            y = globalRect.minY + spacing
            if y < visible.minY {
                y = globalRect.midY - barSize.height / 2
            }
        }

        return CGRect(origin: CGPoint(x: x, y: y), size: barSize)
    }

    /// 用户拖过的位置：整条钳制在可见区内（屏幕分辨率变了、菜单栏 / Dock 位置变了，也还整条在屏里）
    static func rememberedFrame(_ remembered: Remembered?, barSize: CGSize,
                                screenFrame: CGRect, visible: CGRect) -> CGRect? {
        guard let remembered else { return nil }
        let origin = CGPoint(x: screenFrame.minX + CGFloat(remembered.x) * screenFrame.width,
                             y: screenFrame.minY + CGFloat(remembered.y) * screenFrame.height)
        return CGRect(origin: clamped(origin, barSize: barSize, visible: visible), size: barSize)
    }

    /// 拖动中：按下时的位置 + 鼠标位移，整条留在可见区内
    static func draggedOrigin(pressOrigin: CGPoint, delta: CGPoint, barSize: CGSize, visible: CGRect) -> CGPoint {
        clamped(CGPoint(x: pressOrigin.x + delta.x, y: pressOrigin.y + delta.y), barSize: barSize, visible: visible)
    }

    private static func clamped(_ origin: CGPoint, barSize: CGSize, visible: CGRect) -> CGPoint {
        // 可见区比控制条还小（理论上不会）：贴可见区左下角，而不是算出一个反向的钳制范围
        let maxX = max(visible.minX, visible.maxX - barSize.width)
        let maxY = max(visible.minY, visible.maxY - barSize.height)
        return CGPoint(x: min(max(origin.x, visible.minX), maxX),
                       y: min(max(origin.y, visible.minY), maxY))
    }
}
