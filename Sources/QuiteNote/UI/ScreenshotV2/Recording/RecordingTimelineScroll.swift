import CoreGraphics
import SwiftUI

/// 快剪时间线的横向滚动（纯函数，`RecordingTimelineScrollTests`）
///
/// 播放头走到视口正中之后停在那里、内容从它下面滑过；但内容不滚出自己的两头——整段放得下时从头贴着左边摆，
/// 放不下时播放头先从左边走到正中、内容才开始滑，到末尾同理（剪映 / iMovie 打开时都是这样）。
/// 以前不管内容多宽都按「播放头在正中」算：一打开左半边是空的，
/// 自适应缩放想要的「整片刚好可见」只剩右半边（2026-12-11 测试机实锤：打开时空出 441pt）。
enum RecordingTimelineScroll {

    /// 刻度尺上时间文字的对齐。第一格的刻度在内容的左沿、最后一格在右沿上，按居中画会有一半画到内容外面
    /// 被裁掉（内容只在自己的宽度内画）——内容贴着时间线左边摆之后，「0:00」看上去只剩「00」
    static func labelAnchor(x: CGFloat, contentWidth: CGFloat) -> UnitPoint {
        if x <= 0.5 { return .leading }
        if x >= contentWidth - 0.5 { return .trailing }
        return .center
    }

    /// 内容和播放头在视口里的横向位置（pt）
    struct Placement: Equatable {
        /// 轨道内容（时长 × 缩放）的左沿
        let content: CGFloat
        /// 播放头：线、圆点、拖拽热区共用
        let playhead: CGFloat
    }

    /// 内容离视口两边的留白；自适应缩放就是按「视口宽 − 两边留白」算的
    static let inset: CGFloat = 12

    /// - Parameters:
    ///   - playhead: 播放头（秒）
    ///   - zoom: 每秒多少 pt
    ///   - duration: 成片时长（秒）
    ///   - viewportWidth: 时间线视口的宽度（pt，不含左侧轨头）
    static func placement(playhead: Double, zoom: Double, duration: Double, viewportWidth: CGFloat) -> Placement {
        let contentWidth = CGFloat(duration * zoom)
        let playhead = CGFloat(playhead * zoom)
        let centred = viewportWidth / 2 - playhead
        let content = min(inset, max(viewportWidth - inset - contentWidth, centred))
        return Placement(content: content, playhead: content + playhead)
    }
}
