import AVFoundation
import CoreMedia

/// 一条音轨的写入进度（有效 PTS：已经扣掉暂停空洞）
struct RecordingAudioTrack {
    let input: AVAssetWriterInput
    var lastPTS = CMTime.invalid
    var lastDuration = CMTime.zero
}

/// 音轨连续性（#201）：一条音轨只要写过东西，就从会话起点到最后一包保持连续，没声音的时段写静音。
///
/// 为什么这么管（2026-12-10 用 AVAssetWriter 探针在本机实测，场景与结论见 AGENTS-screenshot-recording.md）：
/// - 音轨中间留空洞，AVAssetWriter 不写编辑段，直接把后面的声音往前挪——断 2 秒，之后的声音全部提前 2 秒，声画错位
/// - AVAssetWriter 一旦开始写就不能再加输入（`add` 抛 Objective-C 异常）——想中途开麦，麦克风轨必须在起录时就建好；
///   建了但一直没数据的输入不会在成片里留下空轨
/// 所以：两条音轨起录时都建好；每追加一包之前，先看它和上一包之间断了多久，断了就先补静音再写它。
enum RecordingAudioContinuity {

    /// 断开多久才需要补静音（正常相邻两包 21~43 毫秒，暂停前移法恢复时的零头不到 100 毫秒）
    static let gapThreshold = CMTime(seconds: 0.25, preferredTimescale: 48_000)
    /// 一包静音最长几秒（再长内存占得多，也没必要）
    static let chunkLength = CMTime(seconds: 5, preferredTimescale: 48_000)
    /// 一次追加最多补多少秒：补不完的留给下一包继续补，别在引擎的锁里干太久（实测 30 秒静音 12~48 毫秒）
    static let budget = CMTime(seconds: 20, preferredTimescale: 48_000)

    struct Outcome: Equatable {
        /// 这一包写进去了没
        let appended: Bool
        /// 这次补了多少秒静音
        let silenceSeconds: Double
    }

    static let dropped = Outcome(appended: false, silenceSeconds: 0)

    /// 这一包之前要补的静音区间；nil = 和上一包是连着的，不用补
    static func gap(before pts: CMTime, track: RecordingAudioTrack, sessionStart: CMTime) -> CMTimeRange? {
        guard sessionStart.isValid else { return nil }
        let from = track.lastPTS.isValid ? CMTimeAdd(track.lastPTS, track.lastDuration) : sessionStart
        let length = CMTimeSubtract(pts, from)
        guard CMTimeCompare(length, gapThreshold) > 0 else { return nil }
        return CMTimeRange(start: from, duration: length)
    }

    /// 这一轮该补的一段：最多 `budget` 那么长；settled = 这一段补完债就还清了
    static func installment(of gap: CMTimeRange) -> (range: CMTimeRange, settled: Bool) {
        let withinBudget = CMTimeCompare(gap.duration, budget) <= 0
        let length = withinBudget ? gap.duration : budget
        return (CMTimeRange(start: gap.start, duration: length), withinBudget)
    }

    /// 把一段静音按 `chunkLength` 切成若干包
    static func chunks(in range: CMTimeRange) -> [CMTimeRange] {
        var pieces: [CMTimeRange] = []
        var cursor = range.start
        let end = CMTimeAdd(range.start, range.duration)
        while CMTimeCompare(cursor, end) < 0 {
            var length = CMTimeSubtract(end, cursor)
            if CMTimeCompare(length, chunkLength) > 0 { length = chunkLength }
            pieces.append(CMTimeRange(start: cursor, duration: length))
            cursor = CMTimeAdd(cursor, length)
        }
        return pieces
    }

    /// 一包音频在时间轴上占多长：采样数 ÷ 采样率。
    /// 不用 `CMSampleBufferGetDuration`：它按「采样数 × CMSampleTimingInfo.duration」算，而那个 duration 指的是
    /// **每个采样**的时长——麦克风采集器往里填的是整包的时长（V2MicrophoneRecorder），读出来会大出几个数量级。
    static func duration(of sample: CMSampleBuffer) -> CMTime {
        if let format = CMSampleBufferGetFormatDescription(sample),
           let raw = CMAudioFormatDescriptionGetStreamBasicDescription(format) {
            let asbd = raw.withMemoryRebound(to: AudioStreamBasicDescription.self, capacity: 1) { $0.pointee }
            if asbd.mSampleRate > 0 {
                return CMTime(value: CMTimeValue(CMSampleBufferGetNumSamples(sample)),
                              timescale: CMTimeScale(asbd.mSampleRate))
            }
        }
        return CMSampleBufferGetDuration(sample)
    }

    /// 照着一包真实样本造一包静音（同样的格式描述；每采样的字节数按真实样本的数据块长度算——
    /// `CMSampleBufferGetTotalSampleSize` 对这类样本恒为 0，不能用它）
    static func silence(matching sample: CMSampleBuffer, range: CMTimeRange) -> CMSampleBuffer? {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let raw = CMAudioFormatDescriptionGetStreamBasicDescription(format) else { return nil }
        let asbd = raw.withMemoryRebound(to: AudioStreamBasicDescription.self, capacity: 1) { $0.pointee }
        guard let data = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let perSample = CMBlockBufferGetDataLength(data) / max(1, CMSampleBufferGetNumSamples(sample))
        guard asbd.mSampleRate > 0, perSample > 0 else { return nil }

        let frames = max(1, Int((range.duration.seconds * asbd.mSampleRate).rounded()))
        let byteCount = frames * perSample
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block) == kCMBlockBufferNoErr, let block else { return nil }
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        if CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                       dataPointerOut: &pointer) == noErr, let pointer {
            memset(pointer, 0, length)
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(asbd.mSampleRate)),
            presentationTimeStamp: range.start, decodeTimeStamp: .invalid)
        var silent: CMSampleBuffer?
        let status = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault, dataBuffer: block, dataReady: true,
            makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
            sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &silent)
        return status == noErr ? silent : nil
    }

    /// 追加一包：先把它和上一包之间的断口补上静音，再写它自己。
    /// 在引擎的状态锁里调用；实时录制不阻塞——编码器没就绪就丢这包（和补静音之前的做法一样）。
    static func append(_ sample: CMSampleBuffer, to track: inout RecordingAudioTrack,
                       sessionStart: CMTime) -> Outcome {
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        // 乱序 / 重复的包不写（AVAssetWriter 要求 PTS 单调递增）
        guard pts.isValid, !track.lastPTS.isValid || CMTimeCompare(pts, track.lastPTS) > 0 else { return dropped }
        guard track.input.isReadyForMoreMediaData else { return dropped }
        var filled = 0.0
        if let gap = gap(before: pts, track: track, sessionStart: sessionStart) {
            let plan = installment(of: gap)
            for piece in chunks(in: plan.range) {
                guard track.input.isReadyForMoreMediaData,
                      let buffer = silence(matching: sample, range: piece) else {
                    return Outcome(appended: false, silenceSeconds: filled)
                }
                track.input.append(buffer)
                track.lastPTS = piece.start
                track.lastDuration = piece.duration
                filled += piece.duration.seconds
            }
            // 债还没还完：这包真声音先不写，它那一段会被后续的静音盖掉
            guard plan.settled else { return Outcome(appended: false, silenceSeconds: filled) }
        }
        guard track.input.isReadyForMoreMediaData else { return Outcome(appended: false, silenceSeconds: filled) }
        track.input.append(sample)
        track.lastPTS = pts
        track.lastDuration = duration(of: sample)
        return Outcome(appended: true, silenceSeconds: filled)
    }
}
