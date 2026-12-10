import AVFoundation
import Foundation

/// 录屏画面的编码设置（#223）
///
/// 用恒定质量，不用平均码率。实测（2026-12-11，工具和数字见 issue #223）：
/// - 「平均码率」在这种实时录屏的用法下更像预算上限：画面几乎不动（相邻两帧只有 0.07% 的像素在变）也会把码率花掉，
///   大选区每分钟 116 MB；往低调也救不了多少（8 / 5 / 3 Mbps 在静止画面上体积几乎不变，编码器不肯把质量降到某个水平以下）
/// - 恒定质量 0.7：同一段成片只有原片的 9%（PSNR 44 dB、SSIM 0.994），文字 / 图标 1:1 看不出差别。
///   0.6 和 0.7 之间质量差一大截（PSNR 差 5 dB），0.75 / 0.8 比 0.7 大 26% / 83%、PSNR 只多 0.8 / 1.7 dB——0.7 是拐点
/// - H.264 不变：发到哪个聊天软件、哪个系统都能播（HEVC 还能再小一些，兼容性没有把握，不动）
/// - 关键帧间隔不动（编码器默认 30 帧一个）：快剪的直通导出和拖动都靠它；调长还能再小一半以上，单独评估
enum V2RecordingVideoEncoding {

    /// 0…1，越高越清楚、越大
    static let quality = 0.7

    /// 给 `AVVideoCompressionPropertiesKey` 的字典。只放质量：码率键（平均码率 / 数据率上限）一出现，
    /// 编码器就不按恒定质量走了
    static var compressionProperties: [String: Any] {
        [AVVideoQualityKey: quality]
    }

    /// 画面这一路输入的 `outputSettings`（引擎直接用这一份，单测也拿它真写一段影片）
    static func outputSettings(pixelWidth: Int, pixelHeight: Int) -> [String: Any] {
        [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: pixelWidth,
            AVVideoHeightKey: pixelHeight,
            AVVideoCompressionPropertiesKey: compressionProperties,
        ]
    }
}
