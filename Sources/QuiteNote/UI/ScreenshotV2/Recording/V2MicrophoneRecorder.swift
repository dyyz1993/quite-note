import Foundation
import AVFoundation
import CoreMedia
import CoreAudio

/// 麦克风采集：AVAudioEngine tap（按设备的硬件格式）→ AVAudioConverter 转成 48kHz Float32 单声道 → CMSampleBuffer
///
/// 为什么不用 SCK：captureMicrophone 是 macOS 15+ 的 API，本项目最低支持 13，
/// 麦克风必须走 AVAudioEngine 独立采集、由引擎合流成第二条音轨（QuickRecorder 同款方案）。
///
/// **tap 只能按设备的硬件格式装**（#227）：采样率和设备不一样时 `installTap` 抛 ObjC 异常
/// （`required condition is false: format.sampleRate == hwFormat.sampleRate`；macOS 13 实测，内置麦克风是 44.1k）。
/// Swift 里接不住它——这段代码跑在主线程的任务里，异常一路穿到 run loop 被系统吞掉，
/// 后面「已开始采集 / 起录完成」全不执行：界面停在「准备录制…」，起流超时也不报（那个超时的任务排在它后面）。
///
/// 线程：tap 回调在音频实时线程上，只把这一包抛给 queue；算电平、转格式、转封装都在 queue 上做。
/// PTS 用 CMClock hostTimeClock 在 queue 上取样——与 SCK 视频帧同一时间域，
/// 引擎侧可与系统声/视频统一做暂停前移。
final class V2MicrophoneRecorder {

    /// 采集回调（在内部串行队列上回调，非音频线程）；失败时 error 为 nil 之外的情况
    var onBuffer: ((CMSampleBuffer) -> Void)?
    /// 实时电平回调（0...1，queue 上回调），控制条电平条用
    var onLevel: ((Float) -> Void)?
    /// 启动/停止失败等异常上报（主线程）
    var onError: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "com.quitenote.recording.mic")
    /// 硬件格式 → 48k 单声道。只在 queue 上用（采样率转换是有状态的）
    private var converter: AVAudioConverter?

    private(set) var isRunning = false

    func start() throws {
        let input = engine.inputNode
        let hardwareFormat = input.outputFormat(forBus: 0)
        guard hardwareFormat.sampleRate > 0 else {
            throw NSError(domain: "QuiteNote.Recording", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "找不到可用麦克风设备"])
        }

        // 目标格式固定 48k 单声道（和成片里的麦克风轨一致），从硬件格式转过来
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: false) else {
            throw NSError(domain: "QuiteNote.Recording", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建麦克风目标格式"])
        }
        guard let converter = AVAudioConverter(from: hardwareFormat, to: targetFormat) else {
            throw NSError(domain: "QuiteNote.Recording", code: 12,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建麦克风格式转换器（\(hardwareFormat.description)）"])
        }
        self.converter = converter

        input.installTap(onBus: 0, bufferSize: 2048, format: hardwareFormat) { [weak self] buffer, _ in
            guard let self else { return }
            self.queue.async {
                // 实时电平（在音频线程外计算）
                if let channel = buffer.floatChannelData?[0], let onLevel = self.onLevel {
                    let frames = Int(buffer.frameLength)
                    if frames > 0 {
                        var sum: Float = 0
                        var count = 0
                        var i = 0
                        while i < frames {
                            let v = channel[i]
                            sum += v * v
                            count += 1
                            i += 8 // 采样步进
                        }
                        let rms = sqrt(sum / Float(count))
                        onLevel(min(1, rms * 3))
                    }
                }
                guard let onBuffer = self.onBuffer,
                      let converted = Self.convert(buffer, using: converter),
                      let sample = Self.makeSampleBuffer(converted) else { return }
                onBuffer(sample)
            }
        }

        engine.prepare()
        try engine.start()
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        onBuffer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    // MARK: - 硬件格式 → 48k 单声道

    /// 设备给的那一包转成目标格式。格式本来就一样时原样返回。
    /// 只能在内部队列上调（converter 有状态）。转不出来返回 nil（丢这一包，不中断采集）。
    static func convert(_ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let target = converter.outputFormat
        guard buffer.frameLength > 0 else { return nil }
        guard buffer.format != target else { return buffer }

        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = UInt32((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            // 一包输入只喂一次：用完就告诉转换器「现在没有更多数据了」，它把已经能转的先吐出来
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error else {
            DiagnosticCenter.warning("Recording", "麦克风样本转换失败：\(error?.localizedDescription ?? "未知错误")")
            return nil
        }
        // 采样率不是整数倍时转换器要攒够下一包才吐得出尾巴：这一包没有输出是正常的，不算错
        return output.frameLength > 0 ? output : nil
    }

    // MARK: - AVAudioPCMBuffer → CMSampleBuffer

    /// PCM → CMSampleBuffer：字节拷贝进自有 CMBlockBuffer（tap 的缓冲会被引擎复用，不能直接引用）
    private static func makeSampleBuffer(_ pcm: AVAudioPCMBuffer) -> CMSampleBuffer? {
        guard let channelData = pcm.floatChannelData?[0] else { return nil }
        let formatDescription = pcm.format.formatDescription
        let frameCount = Int(pcm.frameLength)
        guard frameCount > 0 else { return nil }
        let byteCount = frameCount * MemoryLayout<Float>.size

        var blockBuffer: CMBlockBuffer?
        // 分配自有内存并立即拷贝（AssureMemoryNow），与 tap 缓冲生命周期解耦
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer)
        guard status == kCMBlockBufferNoErr, let block = blockBuffer else { return nil }

        status = CMBlockBufferReplaceDataBytes(
            with: channelData,
            blockBuffer: block,
            offsetIntoDestination: 0,
            dataLength: byteCount)
        guard status == kCMBlockBufferNoErr else { return nil }

        // PTS 与 SCK 视频同域（host clock），由引擎统一做暂停前移
        let pts = CMClockGetTime(CMClock.hostTimeClock)
        let duration = CMTime(value: CMTimeValue(frameCount), timescale: CMTimeScale(pcm.format.sampleRate))
        var timing = CMSampleTimingInfo(
            duration: duration,
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid)

        var sampleBuffer: CMSampleBuffer?
        let created = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer)
        return created == noErr ? sampleBuffer : nil
    }
}
