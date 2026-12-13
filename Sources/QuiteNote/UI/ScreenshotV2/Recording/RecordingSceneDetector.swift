import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// 画面转场检测（#240）：双特征（全帧均值 + 局部显著变化块）加局部自适应峰值。
///
/// 以前用全帧像素均差固定阈值 `> 0.14`：录屏里切换深色窗口、弹居中弹窗或切换标签页时，
/// 整屏平均 RGB 差往往只有 0.04–0.11，导致大量真实录屏检出 `转场 0`。
/// 改用「全帧均值 + 4×4 分块前 4 块均差 + 显著变化像素占比」组合分数，再对照 ±1 秒邻域中位数判峰：
/// 切页 / 弹窗稳稳检出，连续缓慢滚屏和小光标抖动不误报。
enum RecordingSceneDetector {
    struct FrameMetrics: Equatable {
        let meanDiff: Double
        let changedRatio: Double
        let topBlockDiff: Double

        var score: Double {
            max(meanDiff, changedRatio * 0.45 + topBlockDiff * 0.55)
        }
    }

    struct Sample: Equatable {
        let time: Double
        let score: Double
    }

    static let sampleWidth = 64
    static let sampleHeight = 36
    static let sampleInterval: Double = 0.09
    static let defaultMinScore: Double = 0.065
    static let defaultMinGap: Double = 0.8
    static let defaultMaxCount: Int = 30

    /// 计算两帧 32BGRA 降采样图之间的差异特征（纯函数，单测直接测合成帧）。
    static func frameDifference(
        prev: [UInt8],
        curr: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> FrameMetrics {
        guard width > 0, height > 0, bytesPerRow >= width * 4,
              prev.count >= height * bytesPerRow,
              curr.count >= height * bytesPerRow else {
            return FrameMetrics(meanDiff: 0, changedRatio: 0, topBlockDiff: 0)
        }

        let gridCols = 4
        let gridRows = 4
        let blockCount = gridCols * gridRows
        var blockDiff = [Double](repeating: 0, count: blockCount)
        var blockPixels = [Int](repeating: 0, count: blockCount)

        var totalDiff = 0.0
        var changedPixels = 0
        let totalPixels = width * height
        // 单像素 3 通道平均差超过 ~20/255（0.08）视为显著变化，过滤 H.264 压缩噪点
        let pixelThreshold = 20.0 * 3.0

        for y in 0..<height {
            let row = y * bytesPerRow
            let by = min(gridRows - 1, y * gridRows / height)
            for x in 0..<width {
                let offset = row + x * 4
                let db = abs(Int(curr[offset]) - Int(prev[offset]))
                let dg = abs(Int(curr[offset + 1]) - Int(prev[offset + 1]))
                let dr = abs(Int(curr[offset + 2]) - Int(prev[offset + 2]))
                let sum = Double(db + dg + dr)
                totalDiff += sum
                if sum >= pixelThreshold {
                    changedPixels += 1
                }
                let bx = min(gridCols - 1, x * gridCols / width)
                let bi = by * gridCols + bx
                blockDiff[bi] += sum
                blockPixels[bi] += 1
            }
        }

        let meanDiff = totalDiff / (Double(totalPixels) * 3.0 * 255.0)
        let changedRatio = Double(changedPixels) / Double(totalPixels)

        var blockMeans: [Double] = []
        blockMeans.reserveCapacity(blockCount)
        for i in 0..<blockCount where blockPixels[i] > 0 {
            blockMeans.append(blockDiff[i] / (Double(blockPixels[i]) * 3.0 * 255.0))
        }
        blockMeans.sort(by: >)
        let topK = min(4, blockMeans.count)
        let topBlockDiff = topK > 0
            ? blockMeans.prefix(topK).reduce(0, +) / Double(topK)
            : 0

        return FrameMetrics(
            meanDiff: meanDiff,
            changedRatio: changedRatio,
            topBlockDiff: topBlockDiff
        )
    }

    /// 从按时间升序排列的帧差序列里挑出转场时刻（纯函数）。
    ///
    /// - 绝对底线 `minScore` 滤掉静止画面里的小动效 / 光标抖动；
    /// - 相对邻域（±1s 中位数）显著突起，滤掉连续缓慢滚屏 / 匀速拖拽；
    /// - ±0.35s 局部最大避免跨两帧的转场打两刀；
    /// - 相邻小于 `minGap` 时保留分数更高的那一处；超出 `maxCount` 时保留最显著的前 `maxCount` 处再按时间排序。
    static func detectCuts(
        samples: [Sample],
        minScore: Double = defaultMinScore,
        minGap: Double = defaultMinGap,
        maxCount: Int = defaultMaxCount
    ) -> [Double] {
        guard !samples.isEmpty, maxCount > 0 else { return [] }
        let ordered = samples.sorted { $0.time < $1.time }

        var peaks: [Sample] = []
        for i in ordered.indices {
            let cur = ordered[i]
            guard cur.score >= minScore else { continue }

            // ±0.35s 局部最大（同分取更早那一帧）
            var isLocalMax = true
            for j in ordered.indices where j != i {
                let dt = ordered[j].time - cur.time
                if dt < -0.35 { continue }
                if dt > 0.35 { break }
                if ordered[j].score > cur.score || (ordered[j].score == cur.score && j < i) {
                    isLocalMax = false
                    break
                }
            }
            guard isLocalMax else { continue }

            // ±1.0s 邻域基线中位数（排除自己）
            var neighbors: [Double] = []
            for j in ordered.indices where j != i {
                let dt = ordered[j].time - cur.time
                if dt < -1.0 { continue }
                if dt > 1.0 { break }
                neighbors.append(ordered[j].score)
            }
            let baseline: Double
            if neighbors.isEmpty {
                baseline = 0
            } else {
                neighbors.sort()
                baseline = neighbors[neighbors.count / 2]
            }

            if cur.score >= baseline * 2.4 + 0.035 {
                peaks.append(cur)
            }
        }

        // 小于 minGap 的相邻峰只保留分数更高的一处
        var merged: [Sample] = []
        for peak in peaks {
            if let last = merged.last, peak.time - last.time < minGap {
                if peak.score > last.score {
                    merged[merged.count - 1] = peak
                }
            } else {
                merged.append(peak)
            }
        }

        if merged.count > maxCount {
            merged = Array(merged.sorted { $0.score > $1.score }.prefix(maxCount))
                .sorted { $0.time < $1.time }
        }
        return merged.map(\.time)
    }

    /// 解码资产视频轨并输出转场时刻（秒）。
    static func detect(asset: AVURLAsset, track: AVAssetTrack) -> [Double] {
        guard let reader = try? AVAssetReader(asset: asset) else { return [] }
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: sampleWidth,
            kCVPixelBufferHeightKey as String: sampleHeight,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { return [] }

        var previous: [UInt8]?
        var lastSampleTime = -10.0
        var samples: [Sample] = []

        while let sampleBuffer = output.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            guard pts.isFinite else { continue }
            if previous != nil && pts - lastSampleTime < sampleInterval { continue }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { continue }

            CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { continue }

            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            var current = [UInt8](repeating: 0, count: height * bytesPerRow)
            current.withUnsafeMutableBytes { raw in
                _ = raw.baseAddress.map { memcpy($0, base, height * bytesPerRow) }
            }

            if let prev = previous {
                let metrics = frameDifference(
                    prev: prev,
                    curr: current,
                    width: width,
                    height: height,
                    bytesPerRow: bytesPerRow
                )
                samples.append(Sample(time: pts, score: metrics.score))
            }
            previous = current
            lastSampleTime = pts
        }

        return detectCuts(samples: samples)
    }
}
