import Foundation
import AppKit
import AVFoundation
import CoreMedia
import SwiftUI

/// 录屏资产分析器：缩略图 + 每条音轨的 RMS 波形（快剪时间线的数据源）
///
/// 性能口径：1 分钟 720p 缩略图 24 张 + 波形包络，秒级完成；缩略图用宽松容差
/// （直接取关键帧，跳过完整解码）。全部在后台线程跑，@Published 结果回主线程。
final class V2RecordingAssetInfo: ObservableObject {
    struct WaveformTrack {
        let label: String
        let values: [Float]
        let color: Color
    }

    @Published var thumbnails: [NSImage] = []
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

            // 时长 / 分辨率 / 文件大小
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
            guard !Task.isCancelled else { return }

            // 时长 / 分辨率 / 大小读到了就先发出去，不等后面的缩略图 / 波形 / 转场——那几步要把整段影片解码一遍
            // （测试机上 5 秒的片子 3.4 秒，越长越慢）。快剪的片段长度、成片循环、「分割」能不能用都靠真实时长：
            // 以前时长跟缩略图一起发，这期间时间线一直是 1 秒的占位片段，显示「0:01」、画面每播到 1 秒就跳回开头
            let knownDuration = duration
            let knownPixelText = pixelText
            let knownSizeText = sizeText
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.duration = knownDuration
                self.pixelText = knownPixelText
                self.fileSizeText = knownSizeText
            }

            // 缩略图：宽松容差 → 直接取最近关键帧，避免完整解码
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

            // 每条音轨一条波形：单声道→麦克风、双声道→系统声音（与录制写入顺序一致）
            var waves: [WaveformTrack] = []
            var sources: [AVAssetTrack] = []
            if let audioTracks = try? await asset.loadTracks(withMediaType: .audio) {
                for track in audioTracks {
                    if Task.isCancelled { break }
                    let channels = await Self.channelCount(of: track)
                    let label: String
                    if audioTracks.count > 1 {
                        label = channels == 1 ? "麦克风" : "系统声音"
                    } else {
                        label = channels == 1 ? "麦克风" : "音频"
                    }
                    let color = channels == 1 ? Color.themePurple400 : Color.themeBlue400
                    let trackDuration = (try? await track.load(.timeRange).duration.seconds) ?? duration
                    let sampleRate = await Self.sampleRate(of: track)
                    let values = Self.rmsEnvelope(asset: asset, track: track,
                                                  duration: trackDuration, buckets: 240,
                                                  sampleRate: sampleRate)
                    // 波形解析失败时仍保留音轨，避免“有录音但时间线没有轨道、导出时也丢音频”。
                    waves.append(WaveformTrack(
                        label: label,
                        values: values.isEmpty ? Array(repeating: Float.zero, count: 240) : values,
                        color: color))
                    sources.append(track)
                }
            }

            // 场景切换检测（帧差）：与缩略图并行
            var cuts: [Double] = []
            if duration > 0, let videoTrack = (try? await asset.loadTracks(withMediaType: .video))?.first {
                cuts = Self.detectSceneCuts(asset: asset, track: videoTrack)
            }

            // 冻结后台计算结果，避免把仍可变的局部变量跨到 MainActor。
            let loadedThumbs = thumbs
            let loadedWaves = waves
            let loadedSources = sources
            let loadedCuts = cuts

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.thumbnails = loadedThumbs
                self.waveforms = loadedWaves
                self.audioTracks = loadedSources
                self.sceneCuts = loadedCuts
                let trackDesc = loadedWaves.map { $0.label }.joined(separator: "+")
                DiagnosticCenter.info("Recording", "分析完成：缩略图 \(loadedThumbs.count)，音轨 \(loadedWaves.count)（\(trackDesc.isEmpty ? "无声" : trackDesc)），转场 \(loadedCuts.count)")
            }
        }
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
