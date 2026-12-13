import Foundation
import AppKit
import AVFoundation
import CoreMedia
import SwiftUI

/// 录屏资产分析器：缩略图 + 每条音轨的真实电平波形与开口/停顿区间 + 画面转场（快剪时间线的数据源）
///
/// 分两轮发（都从后台线程发，@Published 结果回主线程）：
/// 1. 便宜的事实——时长 / 分辨率 / 文件大小 + 音轨清单（几条、单声道还是双声道；波形先给平线）。只读元数据，几十毫秒。
///    快剪一打开就要靠它们定时间线的长度和行数
/// 2. 贵的——缩略图（40 张，宽松容差取关键帧，跳过完整解码）、每条音轨的真实电平包络与有声/静音区间、画面转场检测。
///    只往已有的格子里填内容，不改时间线的长度和行数
final class V2RecordingAssetInfo: ObservableObject {
    struct WaveformTrack {
        let label: String
        /// 真实电平 RMS 包络（0...1）；绘制时直接乘以当前音量，不再被 95 分位拉满抹平大小声（#240）
        let values: [Float]
        let color: Color
        /// 有效声音段的 95 分位电平
        let p95Level: Float
        /// 一键调响推荐增益（1.0...4.0）
        let recommendedBoostGain: Double
        /// 识别出的有声时间段（用于压暗静音段波形）
        let speechRanges: [ClosedRange<Double>]
        /// 开口 / 停顿边界（用于音轨刻度与全手势吸附）
        let voiceMarkers: [RecordingAudioBoost.VoiceMarker]

        init(
            label: String,
            values: [Float],
            color: Color,
            p95Level: Float = 0,
            recommendedBoostGain: Double = 1.0,
            speechRanges: [ClosedRange<Double>] = [],
            voiceMarkers: [RecordingAudioBoost.VoiceMarker] = []
        ) {
            self.label = label
            self.values = values
            self.color = color
            self.p95Level = p95Level
            self.recommendedBoostGain = recommendedBoostGain
            self.speechRanges = speechRanges
            self.voiceMarkers = voiceMarkers
        }
    }

    @Published var thumbnails: [NSImage] = []
    /// 第一轮就有几条（波形是平线），第二轮换成真包络与有声/静音区间；条数和顺序始终和 `audioTracks` 一致
    @Published var waveforms: [WaveformTrack] = []
    /// 与 waveforms 一一对应的源音轨（合成导出用）
    @Published var audioTracks: [AVAssetTrack] = []
    /// 场景切换时刻（秒）：双特征自适应峰值检测的画面转场点，时间线上标标记带/贯穿线并供全手势吸附
    @Published var sceneCuts: [Double] = []
    @Published var duration: Double = 0
    @Published var pixelText: String = ""
    @Published var fileSizeText: String = ""

    private var loadTask: Task<Void, Never>?

    func load(fileURL: URL) {
        loadTask?.cancel()
        loadTask = Task.detached(priority: .userInitiated) { [weak self] in
            let asset = AVURLAsset(url: fileURL)
            guard !Task.isCancelled else { return }

            // 第一轮：便宜的事实——时长 / 分辨率 / 文件大小 + 音轨清单（都只读元数据）
            var duration = 0.0
            var pixelText = ""
            if let d = try? await asset.load(.duration), CMTIME_IS_NUMERIC(d) {
                duration = d.seconds
            }
            if let videoTrack = (try? await asset.loadTracks(withMediaType: .video))?.first,
               let size = try? await videoTrack.load(.naturalSize) {
                pixelText = "\(Int(size.width))×\(Int(size.height))"
            }
            var sizeText = ""
            if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
               let bytes = attrs[.size] as? Int64 {
                sizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            }
            // 音轨清单：单声道→麦克风、双声道→系统声音（与录制写入顺序一致）。波形先给平线，第二轮再填
            let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            var lanes: [WaveformTrack] = []
            for track in audioTracks {
                let channels = await Self.channelCount(of: track)
                lanes.append(WaveformTrack(
                    label: Self.laneLabel(channels: channels, among: audioTracks.count),
                    values: Array(repeating: Float.zero, count: 240),
                    color: Self.laneColor(channels: channels)))
            }
            guard !Task.isCancelled else { return }

            let knownDuration = duration
            let knownPixelText = pixelText
            let knownSizeText = sizeText
            let knownLanes = lanes
            let knownSources = audioTracks
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.duration = knownDuration
                self.pixelText = knownPixelText
                self.fileSizeText = knownSizeText
                self.waveforms = knownLanes
                self.audioTracks = knownSources
            }

            // 第二轮：缩略图（宽松容差取关键帧）、每条音轨的真实电平与有声区间、画面转场检测
            var thumbs: [NSImage] = []
            let thumbCount = 40 // 时间线放大后平铺仍清晰（就近取样复用）
            if duration > 0 {
                let gen = AVAssetImageGenerator(asset: asset)
                gen.maximumSize = CGSize(width: 240, height: 140)
                gen.requestedTimeToleranceBefore = CMTime(seconds: 0.6, preferredTimescale: 600)
                gen.requestedTimeToleranceAfter = CMTime(seconds: 0.6, preferredTimescale: 600)
                for i in 0..<thumbCount {
                    if Task.isCancelled { break }
                    let t = duration * (Double(i) + 0.5) / Double(thumbCount)
                    if let cg = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) {
                        thumbs.append(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                    }
                }
            }
            guard !Task.isCancelled else { return }

            // 波形解析失败的那条音轨留着第一轮给的平线：时间线上照样有这一行、导出时也不丢音频
            var waves = lanes
            for (index, track) in audioTracks.enumerated() {
                if Task.isCancelled { break }
                let trackDuration = (try? await track.load(.timeRange).duration.seconds) ?? duration
                let sampleRate = await Self.sampleRate(of: track)
                let rawBuckets = Self.rawBucketRMS(
                    asset: asset,
                    track: track,
                    duration: trackDuration,
                    buckets: 240,
                    sampleRate: sampleRate
                )
                if !rawBuckets.isEmpty {
                    let analysis = RecordingAudioBoost.analyze(bucketRMS: rawBuckets, duration: trackDuration)
                    waves[index] = WaveformTrack(
                        label: lanes[index].label,
                        values: analysis.rawValues,
                        color: lanes[index].color,
                        p95Level: analysis.p95Level,
                        recommendedBoostGain: analysis.recommendedBoostGain,
                        speechRanges: analysis.speechRanges,
                        voiceMarkers: analysis.voiceMarkers
                    )
                }
            }
            guard !Task.isCancelled else { return }

            // 场景切换检测（双特征 + 自适应峰值，#240）
            var cuts: [Double] = []
            if duration > 0, let videoTrack = (try? await asset.loadTracks(withMediaType: .video))?.first {
                cuts = RecordingSceneDetector.detect(asset: asset, track: videoTrack)
            }
            guard !Task.isCancelled else { return }

            let loadedThumbs = thumbs
            let loadedWaves = waves
            let loadedCuts = cuts

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.thumbnails = loadedThumbs
                self.waveforms = loadedWaves
                self.sceneCuts = loadedCuts
                let trackDesc = loadedWaves.map { $0.label }.joined(separator: "+")
                let voiceCount = loadedWaves.reduce(0) { $0 + $1.voiceMarkers.count }
                DiagnosticCenter.info(
                    "Recording",
                    "分析完成：缩略图 \(loadedThumbs.count)，音轨 \(loadedWaves.count)（\(trackDesc.isEmpty ? "无声" : trackDesc)），转场 \(loadedCuts.count)，开口/停顿 \(voiceCount)"
                )
            }
        }
    }

    /// 音轨在轨头上的名字：单声道→麦克风、双声道→系统声音（与录制写入顺序一致）；只有一条时不区分，叫「音频」
    private static func laneLabel(channels: Int, among trackCount: Int) -> String {
        if trackCount > 1 {
            return channels == 1 ? "麦克风" : "系统声音"
        }
        return channels == 1 ? "麦克风" : "音频"
    }

    private static func laneColor(channels: Int) -> Color {
        channels == 1 ? Color.themePurple400 : Color.themeBlue400
    }

    /// 从音频格式描述读取声道数（区分麦克风/系统声的依据）。
    private static func channelCount(of track: AVAssetTrack) async -> Int {
        guard let desc = (try? await track.load(.formatDescriptions))?.first,
              CMFormatDescriptionGetMediaType(desc) == kCMMediaType_Audio,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else { return 0 }
        return Int(asbd.mChannelsPerFrame)
    }

    private static func sampleRate(of track: AVAssetTrack) async -> Double {
        guard let desc = (try? await track.load(.formatDescriptions))?.first,
              CMFormatDescriptionGetMediaType(desc) == kCMMediaType_Audio,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
              asbd.mSampleRate > 0 else { return 48_000 }
        return asbd.mSampleRate
    }

    /// 原始 PCM 能量包络（真实 RMS 0...1，不拉满）：AVAssetReader 顺序读取 → 分桶 RMS。
    private static func rawBucketRMS(
        asset: AVAsset,
        track: AVAssetTrack,
        duration: Double,
        buckets: Int,
        sampleRate: Double
    ) -> [Float] {
        guard duration > 0, buckets > 0,
              let reader = try? AVAssetReader(asset: asset) else { return [] }

        let pcm: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVNumberOfChannelsKey: 1, // 混为单声道，包络只需能量
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: pcm)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { return [] }

        var sums = [Double](repeating: 0, count: buckets)
        var counts = [Int](repeating: 0, count: buckets)
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 0 else { continue }
            var data = Data(count: length)
            let copied = data.withUnsafeMutableBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return kCMBlockBufferStructureAllocationFailedErr }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
            }
            guard copied == kCMBlockBufferNoErr else { continue }

            let startSeconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let decodedFrames = CMSampleBufferGetNumSamples(sample)
            let frames = min(decodedFrames, length / MemoryLayout<Int16>.size)

            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                let ints = raw.bindMemory(to: Int16.self)
                // 每 4 帧采 1 个即可（包络不需要逐样本）
                var i = 0
                while i < frames {
                    let tt = startSeconds + Double(i) / sampleRate
                    let bucket = min(buckets - 1, max(0, Int(tt / duration * Double(buckets))))
                    let v = Double(abs(Int(ints[i]))) / 32768.0
                    sums[bucket] += v * v
                    counts[bucket] += 1
                    i += 4
                }
            }
        }

        var raw: [Float] = []
        raw.reserveCapacity(buckets)
        for i in 0..<buckets {
            let r = counts[i] == 0 ? 0 : sqrt(sums[i] / Double(counts[i]))
            raw.append(Float(min(1.0, r)))
        }
        return raw
    }
}
