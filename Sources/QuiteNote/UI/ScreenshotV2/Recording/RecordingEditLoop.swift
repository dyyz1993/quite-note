import Foundation

/// 快剪「成片循环」的判定：播放头越过成片末尾就回到开头（纯函数，`RecordingEditLoopTests`）
enum RecordingEditLoop {

    /// - Parameter currentTime: 播放头在成片时间轴上的位置（秒）
    /// - Parameter keepDuration: 成片总长（保留下来的片段加起来）
    /// - Parameter duration: 素材的真实时长（秒）；0 表示还没读到
    ///
    /// 真实时长没读到时不循环。这时时间线上还是 1 秒的占位片段，拿它当成片长度的话，
    /// 画面每播到 1 秒就跳回开头（2026-12-11 测试机实锤：快剪打开后的头 3 秒一直这样）。
    static func shouldRestart(currentTime: Double, keepDuration: Double, duration: Double) -> Bool {
        duration > 0.001 && keepDuration > 0.1 && currentTime >= keepDuration - 0.05
    }
}
