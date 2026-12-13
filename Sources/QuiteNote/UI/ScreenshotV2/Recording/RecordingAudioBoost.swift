import AVFoundation
import CoreMedia
import Foundation
import MediaToolbox

/// 快剪音频分析、开口/停顿检测、一键调响增益与软限幅处理器（#240）。
///
/// 职责：
/// 1. 保留真实电平包络（不再被 95 分位强行拉满，大小声一眼可见，放大时波形随增益实时变化）；
/// 2. 识别有声段与静音段，提取「开口 / 停顿」时刻供时间线刻度展示与全手势吸附；
/// 3. 计算一键调响推荐增益（目标有效人声 95 分位 0.85，范围 1.0–4.0×）；
/// 4. 用 `MTAudioProcessingTap` 为 >100% 音量提供预览与导出一致的增益 + `tanh` 软限幅防破音。
enum RecordingAudioBoost {
    static let maxVolume: Double = 4.0
    static let targetLevel: Double = 0.85
    // 软限幅天花板留出约 0.5 dB 余量，吸收 AAC 有损压缩重建时的 True Peak 过冲（实测 0.98 编码后可达 0.995）
    static let softLimitKnee: Float = 0.78
    static let softLimitCeiling: Float = 0.94

    struct VoiceMarker: Identifiable, Equatable {
        enum Kind: Equatable {
            case start
            case end

            var label: String {
                switch self {
                case .start: return "开口"
                case .end: return "停顿"
                }
            }
        }

        let time: Double
        let kind: Kind

        var id: String { "\(kind == .start ? "s" : "e")-\(Int((time * 1000).rounded()))" }
    }

    struct AnalysisResult: Equatable {
        /// 真实电平 RMS 包络（0...1），不再强行拉满
        let rawValues: [Float]
        /// 有效声音段的 95 分位电平
        let p95Level: Float
        /// 一键调响推荐增益（1.0...4.0，保留 2 位小数即整百分比）
        let recommendedBoostGain: Double
        /// 识别出的有声时间段（秒）
        let speechRanges: [ClosedRange<Double>]
        /// 开口 / 停顿边界标记（秒）
        let voiceMarkers: [VoiceMarker]

        static func flat(buckets: Int = 240) -> AnalysisResult {
            AnalysisResult(
                rawValues: Array(repeating: 0, count: buckets),
                p95Level: 0,
                recommendedBoostGain: 1.0,
                speechRanges: [],
                voiceMarkers: []
            )
        }
    }

    /// 分析真实电平 RMS 桶序列，输出有声区间、开口/停顿刻度与推荐调响倍数（纯函数）。
    static func analyze(
        bucketRMS: [Float],
        duration: Double,
        minBoost: Double = 1.0,
        maxBoost: Double = maxVolume
    ) -> AnalysisResult {
        guard !bucketRMS.isEmpty, duration > 0 else {
            return .flat(buckets: bucketRMS.count)
        }
        let raw = bucketRMS.map { max(Float(0), min(Float(1), $0)) }
        let sorted = raw.sorted()
        let p20 = percentile(sorted, 0.20)
        let p95All = percentile(sorted, 0.95)

        // 几乎全程无声（纯底噪）：不标人声段，也不盲目放大底噪
        guard p95All >= 0.005 else {
            return AnalysisResult(
                rawValues: raw,
                p95Level: p95All,
                recommendedBoostGain: 1.0,
                speechRanges: [],
                voiceMarkers: []
            )
        }

        let bucketDuration = duration / Double(raw.count)
        let threshold = max(Float(0.018), p20 * 2.8, p95All * 0.18)

        // 1. 超过阈值的连续桶合并为候选区间
        var candidates: [ClosedRange<Double>] = []
        var openStart: Int?
        for i in raw.indices {
            if raw[i] >= threshold {
                if openStart == nil { openStart = i }
            } else if let start = openStart {
                candidates.append((Double(start) * bucketDuration)...(Double(i) * bucketDuration))
                openStart = nil
            }
        }
        if let start = openStart {
            candidates.append((Double(start) * bucketDuration)...duration)
        }

        // 2. 短于 0.25s 的间隙并回同一段（说话换气不算静音）
        var merged: [ClosedRange<Double>] = []
        for range in candidates {
            if let last = merged.last, range.lowerBound - last.upperBound < 0.25 {
                merged[merged.count - 1] = last.lowerBound...range.upperBound
            } else {
                merged.append(range)
            }
        }

        // 3. 滤掉短于 0.15s 的单次敲键 / 爆音杂点
        let speechRanges = merged.filter { $0.upperBound - $0.lowerBound >= 0.15 }

        // 4. 只有静音占比 >= 8% 时才输出开口/停顿刻度（连续背景音乐轨不打满假刻度）
        let voicedDuration = speechRanges.reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
        let silenceRatio = max(0, 1.0 - voicedDuration / duration)
        var markers: [VoiceMarker] = []
        if silenceRatio >= 0.08 {
            let edgeGuard = min(0.15, duration * 0.05)
            for range in speechRanges {
                if range.lowerBound > edgeGuard && range.lowerBound < duration - edgeGuard {
                    markers.append(VoiceMarker(time: range.lowerBound, kind: .start))
                }
                if range.upperBound > edgeGuard && range.upperBound < duration - edgeGuard {
                    markers.append(VoiceMarker(time: range.upperBound, kind: .end))
                }
            }
        }

        // 5. 按有声段内（若有）的 95 分位电平算一键调响推荐倍率
        var activeSamples: [Float] = []
        if !speechRanges.isEmpty {
            for i in raw.indices {
                let mid = (Double(i) + 0.5) * bucketDuration
                if speechRanges.contains(where: { mid >= $0.lowerBound && mid <= $0.upperBound }) {
                    activeSamples.append(raw[i])
                }
            }
        }
        let voiceSorted = (activeSamples.isEmpty ? sorted : activeSamples.sorted())
        let p95Voice = percentile(voiceSorted, 0.95)
        let rawGain = p95Voice > 0.005 ? (targetLevel / Double(p95Voice)) : 1.0
        let clampedGain = min(maxBoost, max(minBoost, (rawGain * 100).rounded() / 100))

        return AnalysisResult(
            rawValues: raw,
            p95Level: p95Voice,
            recommendedBoostGain: clampedGain,
            speechRanges: speechRanges,
            voiceMarkers: markers
        )
    }

    /// 软限幅函数：`knee`（0.80）以下完全线性不失真，以上经 `tanh` 平滑逼近 `ceiling`（0.98）绝不破音。
    static func softLimit(_ sample: Float, knee: Float = softLimitKnee, ceiling: Float = softLimitCeiling) -> Float {
        let ax = abs(sample)
        guard ax > knee else { return sample }
        let headroom = max(0.01, ceiling - knee)
        let compressed = knee + headroom * Foundation.tanh((ax - knee) / headroom)
        return sample >= 0 ? compressed : -compressed
    }

    /// 为单条音轨生成 `AVMutableAudioMixInputParameters`。
    /// - `volume ≈ 1.0` 返回 `nil`，确保导出保持直通不重编码；
    /// - `volume < 1.0` 走系统 `setVolumeRamp` 衰减；
    /// - `volume > 1.0` 挂 `MTAudioProcessingTap` 做真实增益（可选软限幅），预览与导出行为一致。
    static func makeAudioMixParameters(
        track: AVCompositionTrack,
        volume: Double,
        softLimiter: Bool,
        duration: Double
    ) -> AVMutableAudioMixInputParameters? {
        let clamped = min(maxVolume, max(0, volume))
        guard abs(clamped - 1.0) > 0.01 else { return nil }

        let params = AVMutableAudioMixInputParameters(track: track)
        if clamped < 1.0 {
            let full = CMTimeRange(start: .zero, duration: CMTime(seconds: max(0.01, duration), preferredTimescale: 600))
            params.setVolumeRamp(fromStartVolume: Float(clamped), toEndVolume: Float(clamped), timeRange: full)
            return params
        }

        if let tap = makeGainTap(gain: Float(clamped), softLimit: softLimiter) {
            params.audioTapProcessor = tap
            return params
        }

        // 兜底：若 tap 创建失败则退回 volumeRamp
        let full = CMTimeRange(start: .zero, duration: CMTime(seconds: max(0.01, duration), preferredTimescale: 600))
        params.setVolumeRamp(fromStartVolume: Float(clamped), toEndVolume: Float(clamped), timeRange: full)
        return params
    }

    /// 检查给定时刻是否落在有声区间内（供波形绘制压暗静音段用）。
    static func isVoiced(at time: Double, in speechRanges: [ClosedRange<Double>]) -> Bool {
        guard !speechRanges.isEmpty else { return true }
        return speechRanges.contains { time >= $0.lowerBound && time <= $0.upperBound }
    }

    // MARK: - 内部实现

    private static func percentile(_ sorted: [Float], _ q: Double) -> Float {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * q)))
        return sorted[idx]
    }

    private final class GainTapContext {
        let gain: Float
        let softLimit: Bool
        var isFloat32: Bool = true

        init(gain: Float, softLimit: Bool) {
            self.gain = gain
            self.softLimit = softLimit
        }
    }

    private static func makeGainTap(gain: Float, softLimit: Bool) -> MTAudioProcessingTap? {
        let box = Unmanaged.passRetained(GainTapContext(gain: gain, softLimit: softLimit))
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: box.toOpaque(),
            init: { _, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let storage = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<GainTapContext>.fromOpaque(storage).release()
            },
            prepare: { tap, _, processingFormat in
                let ctx = Unmanaged<GainTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let asbd = processingFormat.pointee
                let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                ctx.isFloat32 = isFloat && asbd.mBitsPerChannel == 32
            },
            unprepare: nil,
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut)
                guard status == noErr else { return }
                let ctx = Unmanaged<GainTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                guard ctx.isFloat32 else { return }

                let gain = ctx.gain
                let useLimit = ctx.softLimit
                let knee = RecordingAudioBoost.softLimitKnee
                let ceiling = RecordingAudioBoost.softLimitCeiling
                let headroom = ceiling - knee
                let abl = UnsafeMutableAudioBufferListPointer(bufferListInOut)

                for buf in abl {
                    guard let data = buf.mData else { continue }
                    let count = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
                    let ptr = data.bindMemory(to: Float.self, capacity: count)
                    for i in 0..<count {
                        let x = ptr[i] * gain
                        if useLimit {
                            let ax = abs(x)
                            if ax > knee {
                                let compressed = knee + headroom * Foundation.tanh((ax - knee) / headroom)
                                ptr[i] = x >= 0 ? compressed : -compressed
                            } else {
                                ptr[i] = x
                            }
                        } else {
                            ptr[i] = max(-1.0, min(1.0, x))
                        }
                    }
                }
            }
        )

        let (err, tap) = createTap(using: MTAudioProcessingTapCreate, callbacks: &callbacks)
        guard err == noErr, let created = tap else {
            box.release()
            return nil
        }
        return created
    }

    // macOS 26 SDK 将 MTAudioProcessingTapCreate 的出参桥接为 MTAudioProcessingTap?，
    // 而发版 / 托管 CI 用的 macOS 15 SDK 仍是 Unmanaged<MTAudioProcessingTap>?。
    // 用重载按实际 C 函数签名自动分派，兼容两代 SDK 且不依赖自定义宏。
    private static func createTap(
        using fn: (
            CFAllocator?,
            UnsafePointer<MTAudioProcessingTapCallbacks>,
            MTAudioProcessingTapCreationFlags,
            UnsafeMutablePointer<MTAudioProcessingTap?>
        ) -> OSStatus,
        callbacks: inout MTAudioProcessingTapCallbacks
    ) -> (OSStatus, MTAudioProcessingTap?) {
        var tap: MTAudioProcessingTap?
        let err = fn(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        return (err, tap)
    }

    private static func createTap(
        using fn: (
            CFAllocator?,
            UnsafePointer<MTAudioProcessingTapCallbacks>,
            MTAudioProcessingTapCreationFlags,
            UnsafeMutablePointer<Unmanaged<MTAudioProcessingTap>?>
        ) -> OSStatus,
        callbacks: inout MTAudioProcessingTapCallbacks
    ) -> (OSStatus, MTAudioProcessingTap?) {
        var tap: Unmanaged<MTAudioProcessingTap>?
        let err = fn(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        return (err, tap?.takeRetainedValue())
    }
}
