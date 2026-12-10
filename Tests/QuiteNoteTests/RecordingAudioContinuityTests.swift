import XCTest
import AVFoundation
import CoreMedia
@testable import QuiteNote

/// 音轨连续性（#201）：断口补静音的时间轴纯函数 + 真写一个 MP4 核对「声音还在原来的时间点上」
///
/// 这组用例钉的是两条实测结论（2026-12-10，AVAssetWriter 探针）：
/// - 音轨中间留空洞，AVAssetWriter 会把后面的声音往前挪（声画错位）——所以断口必须补静音
/// - 开始写以后不能再加输入——所以音轨要起录时就建好，没数据的不会留下空轨
private func at(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 48_000) }

final class RecordingAudioContinuityTests: XCTestCase {

    /// 一条「上一包写到 10 秒、长 0.5 秒」的轨（输入不挂 writer，只拿来算时间）
    private func track(lastPTS: CMTime, lastDuration: CMTime = CMTime(seconds: 0.5, preferredTimescale: 48_000)) -> RecordingAudioTrack {
        var track = RecordingAudioTrack(input: Self.audioInput(channels: 1))
        track.lastPTS = lastPTS
        track.lastDuration = lastDuration
        return track
    }

    private static func audioInput(channels: Int) -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: channels])
        input.expectsMediaDataInRealTime = true
        return input
    }

    // MARK: - 断口怎么算

    func testContiguousSamplesNeedNoSilence() {
        let track = track(lastPTS: at(10))
        XCTAssertNil(RecordingAudioContinuity.gap(before: at(10.5), track: track, sessionStart: at(5)))
        XCTAssertNil(RecordingAudioContinuity.gap(before: at(10.51), track: track, sessionStart: at(5)))
    }

    func testFirstSampleIsBackfilledFromSessionStart() {
        // 这一路起录时是关的：第一次写它之前，要从会话起点一路补过来
        let fresh = RecordingAudioTrack(input: Self.audioInput(channels: 1))
        let gap = RecordingAudioContinuity.gap(before: at(103), track: fresh, sessionStart: at(100))
        XCTAssertEqual(gap?.start.seconds, 100)
        XCTAssertEqual(gap?.duration.seconds ?? 0, 3, accuracy: 0.001)
    }

    func testLeaveAfterResumeIsNotBackfilled() {
        // 暂停前移法：恢复后第一包和暂停前最后一包之间有不到 100 毫秒的零头，属于正常，不补
        let track = track(lastPTS: at(10), lastDuration: at(0.0427))
        XCTAssertNil(RecordingAudioContinuity.gap(before: at(10.09), track: track, sessionStart: at(5)))
        // 真断了（这一路被关掉了一会儿）才补
        let gap = RecordingAudioContinuity.gap(before: at(10.3), track: track, sessionStart: at(5))
        XCTAssertEqual(gap?.start.seconds ?? 0, 10.0427, accuracy: 0.0005)
        XCTAssertEqual(gap?.duration.seconds ?? 0, 0.2573, accuracy: 0.0005)
    }

    func testNothingIsBackfilledBeforeTheSessionStarts() {
        let fresh = RecordingAudioTrack(input: Self.audioInput(channels: 1))
        XCTAssertNil(RecordingAudioContinuity.gap(before: at(103), track: fresh, sessionStart: .invalid))
    }

    // MARK: - 长断口分几次补

    func testLongGapIsSettledInInstallments() {
        let gap = CMTimeRange(start: at(10), duration: at(65))
        let first = RecordingAudioContinuity.installment(of: gap)
        XCTAssertEqual(first.range.start.seconds, 10)
        XCTAssertEqual(first.range.duration.seconds, 20, accuracy: 0.001)
        XCTAssertFalse(first.settled, "65 秒的断口一次补不完")

        // 第二轮从上一轮结束的地方接着补
        let rest = CMTimeRange(start: at(30), duration: at(45))
        let second = RecordingAudioContinuity.installment(of: rest)
        XCTAssertEqual(second.range.start.seconds, 30)
        XCTAssertEqual(second.range.duration.seconds, 20, accuracy: 0.001)
        XCTAssertFalse(second.settled)

        let last = RecordingAudioContinuity.installment(of: CMTimeRange(start: at(50), duration: at(25)))
        XCTAssertEqual(last.range.duration.seconds, 20, accuracy: 0.001)
        let final = RecordingAudioContinuity.installment(of: CMTimeRange(start: at(70), duration: at(5)))
        XCTAssertTrue(final.settled)
        XCTAssertEqual(final.range.duration.seconds, 5, accuracy: 0.001)
    }

    func testChunksAreAtMostFiveSeconds() {
        let pieces = RecordingAudioContinuity.chunks(in: CMTimeRange(start: at(100), duration: at(12)))
        XCTAssertEqual(pieces.map { $0.duration.seconds }, [5, 5, 2])
        XCTAssertEqual(pieces.map { $0.start.seconds }, [100, 105, 110])
        // 短断口就一包
        XCTAssertEqual(RecordingAudioContinuity.chunks(in: CMTimeRange(start: at(100), duration: at(0.3))).count, 1)
    }

    // MARK: - 一包占多长

    func testDurationIsFramesOverSampleRate() {
        // 麦克风采集器往 CMSampleTimingInfo.duration 里填的是整包的时长（那个字段其实指「每个采样」），
        // CMSampleBufferGetDuration 因此会大出好几个数量级——时长得按采样数 ÷ 采样率自己算
        let sample = Self.pcmSample(channels: 1, frames: 2048, start: at(100), wholeBufferDuration: true)!
        XCTAssertGreaterThan(CMSampleBufferGetDuration(sample).seconds, 80)
        XCTAssertEqual(RecordingAudioContinuity.duration(of: sample).seconds, 2048.0 / 48_000.0, accuracy: 0.00001)
    }

    func testSilenceMatchesTheSampleItReplaces() {
        let sample = Self.pcmSample(channels: 2, frames: 1024, start: at(100))!
        let silent = RecordingAudioContinuity.silence(matching: sample, range: CMTimeRange(start: at(200), duration: at(5)))
        XCTAssertNotNil(silent)
        XCTAssertEqual(CMSampleBufferGetNumSamples(silent!), 240_000)
        XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(silent!), at(200))
        // 同样的格式、同样的每采样字节数，数据全是 0
        XCTAssertEqual(CMSampleBufferGetFormatDescription(silent!), CMSampleBufferGetFormatDescription(sample))
        let bytes = Self.bytes(of: silent!)
        XCTAssertEqual(bytes.count, 240_000 * 8)
        XCTAssertTrue(bytes.allSatisfy { $0 == 0 })
    }

    // MARK: - 真写一个 MP4

    private var outputURL: URL!

    override func setUpWithError() throws {
        outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuiteNote-ContinuityTests-\(UUID().uuidString).mp4")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: outputURL)
    }

    /// 9 秒素材：系统声 0~3 开、3~6 关（一包都不写）、6~9 再开；麦克风到第 5 秒才有；第三路从头到尾没数据。
    /// 成片里两条音轨都得是 9 秒（和画面一样长），声音只出现在开着的时段，第三路不留下空轨
    func testTrackStaysContinuousAndSoundStaysWhereItWas() throws {
        let base = 100.0          // host clock 不是从 0 开始的，PTS 加个底
        let duration = 9.0
        let sampleRate = 48000.0

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let system = Self.audioInput(channels: 2)
        let microphone = Self.audioInput(channels: 1)
        let unused = Self.audioInput(channels: 1)
        [video, system, microphone, unused].forEach { writer.add($0) }
        writer.startWriting()
        writer.startSession(atSourceTime: at(base))

        var systemTrack = RecordingAudioTrack(input: system)
        var microphoneTrack = RecordingAudioTrack(input: microphone)
        var systemTime = 0.0
        var microphoneTime = 5.0
        var fills: [Double] = []

        for frame in 0..<Int(duration * 30) {
            let t = Double(frame) / 30.0
            try Self.waitUntilReady(video)
            video.append(Self.videoSample(start: at(base + t)))

            // 系统声：[3, 6) 关着——这期间的包直接不写
            while systemTime <= t + 1.0, systemTime < duration {
                let off = systemTime >= 3.0 && systemTime < 6.0
                if !off, let sample = Self.pcmSample(channels: 2, frames: 1024, start: at(base + systemTime),
                                                     loud: true, frequency: 440) {
                    try Self.waitUntilReady(system)
                    let outcome = RecordingAudioContinuity.append(sample, to: &systemTrack, sessionStart: at(base))
                    XCTAssertTrue(outcome.appended)
                    if outcome.silenceSeconds > 0 { fills.append(outcome.silenceSeconds) }
                }
                systemTime += 1024 / sampleRate
            }
            // 麦克风：第 5 秒才开始有样本（中途才打开）
            if t >= microphoneTime {
                while microphoneTime <= min(duration, t + 1.0) {
                    if let sample = Self.pcmSample(channels: 1, frames: 2048, start: at(base + microphoneTime),
                                                   loud: true, frequency: 880) {
                        try Self.waitUntilReady(microphone)
                        XCTAssertTrue(RecordingAudioContinuity.append(
                            sample, to: &microphoneTrack, sessionStart: at(base)).appended)
                    }
                    microphoneTime += 2048 / sampleRate
                }
            }
        }
        // 乱序 / 重复的包不写：成片不会因为一包时间戳倒退的样本报废
        let stale = Self.pcmSample(channels: 2, frames: 1024, start: at(base + 1.0), loud: true, frequency: 440)!
        XCTAssertFalse(RecordingAudioContinuity.append(stale, to: &systemTrack, sessionStart: at(base)).appended)

        writer.endSession(atSourceTime: at(base + duration))
        [video, system, microphone, unused].forEach { $0.markAsFinished() }
        let finished = expectation(description: "finishWriting")
        writer.finishWriting { finished.fulfill() }
        wait(for: [finished], timeout: 20)
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")

        XCTAssertEqual(fills.count, 1, "系统声只断过一次（3~6 秒）")
        XCTAssertEqual(fills[0], 3.0, accuracy: 0.05, "补的静音就是断掉的那 3 秒")

        let asset = AVURLAsset(url: outputURL)
        let tracks = asset.tracks
        XCTAssertEqual(tracks.count, 3, "画面 + 系统声 + 麦克风；从头到尾没数据的那一路不该留下空轨")
        XCTAssertEqual(tracks[0].mediaType, .video)
        XCTAssertEqual(tracks[0].timeRange.duration.seconds, 9.0, accuracy: 0.1)
        for audio in tracks where audio.mediaType == .audio {
            XCTAssertEqual(audio.timeRange.start.seconds, 0, accuracy: 0.001)
            XCTAssertEqual(audio.timeRange.duration.seconds, 9.0, accuracy: 0.1,
                           "用过的音轨要从头到尾都在（没录的时段是静音），不能比画面短、也不能留编辑段")
            XCTAssertEqual(audio.segments.count, 1, "断口靠静音补齐，不靠编辑段——有的播放器不认编辑段")
            XCTAssertFalse(audio.segments[0].isEmpty)
        }

        let systemLoud = try Self.loudHalfSeconds(of: asset, audioIndex: 0)
        let microphoneLoud = try Self.loudHalfSeconds(of: asset, audioIndex: 1)
        // 每格半秒；3.5~5.5 这段系统声必须是静音，6 秒之后要重新响；麦克风 5.5 秒之前静音、之后响
        XCTAssertEqual(systemLoud, "######......######", "系统声：0~3 响、3~6 静音、6~9 响")
        XCTAssertEqual(microphoneLoud, "..........########", "麦克风：5 秒之前静音、之后响")
    }

    // MARK: - 素材与读取

    private static let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    private static let mono = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!

    private static func pcmSample(channels: Int, frames: Int, start: CMTime, loud: Bool = true,
                                  frequency: Double = 440, wholeBufferDuration: Bool = false) -> CMSampleBuffer? {
        let format = channels == 2 ? stereo : mono
        let byteCount = frames * 4 * channels
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == kCMBlockBufferNoErr,
              let block else { return nil }
        var samples = [Float](repeating: 0, count: frames * channels)
        let firstFrame = Int(start.seconds * 48_000)
        if loud {
            for i in 0..<frames {
                let value = Float(sin(Double(firstFrame + i) * 2 * Double.pi * frequency / 48_000)) * 0.4
                for channel in 0..<channels { samples[i * channels + channel] = value }
            }
        }
        guard samples.withUnsafeBytes({ raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: byteCount)
        }) == kCMBlockBufferNoErr else { return nil }
        let perSample: CMTime = wholeBufferDuration
            ? CMTime(value: CMTimeValue(frames), timescale: 48_000)      // 麦克风采集器的写法（口径是错的，但一直这么写）
            : CMTime(value: 1, timescale: 48_000)
        var timing = CMSampleTimingInfo(duration: perSample, presentationTimeStamp: start, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        let status = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault, dataBuffer: block, dataReady: true,
            makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
            sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
        return status == noErr ? sample : nil
    }

    private static func videoSample(start: CMTime) -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixelBuffer)
        var description: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer!, formatDescriptionOut: &description)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: start, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer!, formatDescription: description!,
            sampleTiming: &timing, sampleBufferOut: &sample)
        return sample!
    }

    private static func waitUntilReady(_ input: AVAssetWriterInput) throws {
        let deadline = Date().addingTimeInterval(10)
        while !input.isReadyForMoreMediaData {
            guard Date() < deadline else {
                throw NSError(domain: "QuiteNoteTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "编码器 10 秒都没就绪"])
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.002))
        }
    }

    private static func bytes(of sample: CMSampleBuffer) -> [UInt8] {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return [] }
        let count = CMBlockBufferGetDataLength(block)
        var data = [UInt8](repeating: 0, count: count)
        data.withUnsafeMutableBytes { raw in
            _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: raw.baseAddress!)
        }
        return data
    }

    /// 把一条音轨解码，按半秒一格给出「响 / 不响」。
    /// 每格只看正中间那 0.2 秒：格子的两头挨着开关的切换点（最后一包会伸进去二十来毫秒），看两头会被带偏
    private static func loudHalfSeconds(of asset: AVURLAsset, audioIndex: Int) throws -> String {
        let audioTracks = asset.tracks.filter { $0.mediaType == .audio }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: audioTracks[audioIndex], outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        XCTAssertTrue(reader.startReading(), "\(String(describing: reader.error))")

        // 按采样点摊到时间轴上（音轨是连续的，第 n 个采样就在第 n ÷ 48000 秒）——不看解码器怎么分包
        var energy = [Double](repeating: 0, count: 18)
        var counts = [Int](repeating: 0, count: 18)
        var framesSoFar = 0
        while let sample = output.copyNextSampleBuffer() {
            let data = bytes(of: sample)
            guard !data.isEmpty else { continue }
            let frames = max(1, Int(CMSampleBufferGetNumSamples(sample)))
            let channels = data.count / 2 / frames
            for frame in 0..<frames {
                let time = Double(framesSoFar + frame) / 48_000
                let cell = Int(time * 2)
                let position = time - Double(cell) / 2
                guard cell < 18, position >= 0.15, position < 0.35 else { continue }
                for channel in 0..<channels {
                    let low = UInt16(data[(frame * channels + channel) * 2])
                    let high = UInt16(data[(frame * channels + channel) * 2 + 1])
                    let value = Double(Int16(bitPattern: low | (high << 8)))
                    energy[cell] += value * value
                    counts[cell] += 1
                }
            }
            framesSoFar += frames
        }
        XCTAssertEqual(reader.status, .completed, "\(String(describing: reader.error))")

        return (0..<18).map { cell in
            XCTAssertTrue(counts[cell] > 0, "第 \(cell) 格里一个采样都没有")
            let rms = counts[cell] > 0 ? sqrt(energy[cell] / Double(counts[cell])) / 32768 : 0
            return rms > 0.05 ? "#" : "."
        }.joined()
    }
}
