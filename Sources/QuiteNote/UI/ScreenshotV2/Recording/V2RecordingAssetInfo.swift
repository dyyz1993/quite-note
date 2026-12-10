import Foundation
import AppKit
import AVFoundation
import CoreMedia
import SwiftUI

/// 录屏资产分析器：缩略图 + 每条音轨的 RMS 波形（快剪时间线的数据源）
///
/// 分两轮发（都从后台线程发，@Published 结果回主线程）：
/// 1. 便宜的事实——时长 / 分辨率 / 文件大小 + 音轨清单（几条、单声道还是双声道；波形先给平线）。只读元数据，几十毫秒。
///    快剪一打开就要靠它们定时间线的长度和行数
/// 2. 贵的——缩略图（40 张，宽松容差取关键帧，跳过完整解码）、每条音轨的波形包络、转场检测。要把整段影片解码一遍，
///    测试机上 5 秒的片子 3.4 秒，越长越慢；只往已有的格子里填内容，不改时间线的长度和行数
final class V2RecordingAssetInfo: ObservableObject {
    struct WaveformTrack {
        let label: String
        let values: [Float]
        let color: Color
    }

    @Published var thumbnails: [NSImage] = []
    /// 第一轮就有几条（波形是平线），第二轮换成真包络；条数和顺序始终和 `audioTracks` 一致
    @Published var waveforms: [WaveformTrack] = []
    /// 与 waveforms 一一对应的源音轨（合成导出用）
    @Published var audioTracks: [AVAssetTrack] = []
    /// 场景切换时刻（秒）：帧差检测的画面突变点，时间线上标 ◆ 并供修剪吸附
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

            // 第一轮：便宜的事实——时长 / 分辨率 / 文件大小，加上有几条音轨、各是单声道还是双声道（都只读元数据）。
            // 快剪的片段长度、成片循环、「分割」能不能用都靠真实时长，时间线有几行音轨靠音轨清单。
            // 这些以前跟缩略图 / 波形一起发，而那两步要把整段影片解码一遍（测试机上 5 秒的片子 3.4 秒，越长越慢）：
            // 期间时间线一直是 1 秒的占位片段——显示「0:01」、画面每播到 1 秒就跳回开头；音轨那一行也要等一两秒才长出来，
            // 整个画面跟着跳一下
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
            // 音轨清单：单声道→麦克风、双声道→系统声音（与录制写入顺序一致）。波形先给一条平的，第二轮再填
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

            // 第二轮：缩略图（宽松容差 → 直接取最近关键帧，避免完整解码）、每条音轨的波形、转场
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
                let values = Self.rmsEnvelope(asset: asset, track: track,
                                              duration: trackDuration, buckets: 240,
                                              sampleRate: sampleRate)
                if !values.isEmpty {
                    waves[index] = WaveformTrack(label: lanes[index].label, values: values, color: lanes[index].color)
                }
            }
            guard !Task.isCancelled else { return }

            // 场景切换检测（帧差）：与缩略图并行
            var cuts: [Double] = []
            if duration > 0, let videoTrack = (try? await asset.loadTracks(withMediaType: .video))?.first {
                cuts = Self.detectSceneCuts(asset: asset, track: videoTrack)
            }
            guard !Task.isCancelled else { return }

            // 冻结后台计算结果，避免把仍可变的局部变量跨到 MainActor。
            let loadedThumbs = thumbs
            let loadedWaves = waves
            let loadedCuts = cuts

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.thumbnails = loadedThumbs
                self.waveforms = loadedWaves
                self.sceneCuts = loadedCuts
                let trackDesc = loadedWaves.map { $0.label }.joined(separator: "+")
                DiagnosticCenter.info("Recording", "分析完成：缩略图 \(loadedThumbs.count)，音轨 \(loadedWaves.count)（\(trackDesc.isEmpty ? "无声" : trackDesc)），转场 \(loadedCuts.count)")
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

    /// 场景切换：降采样（64×36）逐帧差分（每 3 帧比一次），均差超阈值且距上一刀 > 1 秒记一处
    private static func detectSceneCuts(asset: AVURLAsset, track: AVAssetTrack) -> [Double] {
        guard let reader = try? AVAssetReader(asset: asset) else { return [] }
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 36,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { return [] }

        var previous: [UInt8]?
        var cuts: [Double] = []
        var lastCut = -10.0
        var frameIndex = 0

        while let sample = output.copyNextSampleBuffer() {
            frameIndex += 1
            guard frameIndex % 3 == 0,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }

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
                var difference = 0
                var channels = 0
                for y in 0..<height {
                    let row = y * bytesPerRow
                    for x in 0..<width {
                        let offset = row + x * 4
                        difference += abs(Int(current[offset]) - Int(prev[offset]))
                        difference += abs(Int(current[offset + 1]) - Int(prev[offset + 1]))
                        difference += abs(Int(current[offset + 2]) - Int(prev[offset + 2]))
                        channels += 3
                    }
                }
                let normalized = Double(difference) / Double(max(1, channels)) / 255.0
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if normalized > 0.14, time - lastCut > 1.0 {
                    cuts.append(time)
                    lastCut = time
                }
            }
            previous = current
        }
        return Array(cuts.prefix(30))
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

    /// PCM 能量包络：AVAssetReader 顺序读取 → 分桶 RMS → 归一化
    private static func rmsEnvelope(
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

        var rms: [Float] = []
        rms.reserveCapacity(buckets)
        var peak = 0.0001
        var raw: [Double] = []
        for i in 0..<buckets {
            let r = counts[i] == 0 ? 0 : sqrt(sums[i] / Double(counts[i]))
            raw.append(r)
        }

        // 用 95 分位而不是单个峰值归一化，避免一次爆音把整条轨道压成细线；
        // 再用轻微 gamma 提升人声/低音量录音，让高低起伏更接近剪辑软件的波形。
        let sorted = raw.sorted()
        let percentileIndex = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * 0.95)))
        peak = max(0.04, sorted.isEmpty ? 0 : sorted[percentileIndex])
        for r in raw {
            let normalized = min(1, r / peak)
            rms.append(Float(pow(normalized, 0.78)))
        }
        return rms
    }
}
