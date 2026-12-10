import AVFoundation
import CoreGraphics
import CoreMedia
import XCTest
@testable import QuiteNote

/// 快剪的素材分析分两轮发（#219）：第一轮是便宜的事实（时长 / 分辨率 / 大小 / 音轨清单），第二轮才是
/// 缩略图和波形包络。以前全等缩略图算完一起发，快剪打开后的头几秒总长一直是 1 秒的占位、音轨那一行要一两秒后才长出来。
final class RecordingAssetInfoTests: XCTestCase {

    private var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuiteNote-AssetInfoTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: work)
    }

    func testLoadPublishesLengthResolutionAndSizeOfTheMovie() async throws {
        let movie = try makeMovie(seconds: 1.2, rate: 12, width: 96, height: 64)
        let info = V2RecordingAssetInfo()
        await MainActor.run { info.load(fileURL: movie.url) }

        // 后台线程算、结果回主线程：轮询到时长出来为止
        let deadline = Date().addingTimeInterval(20)
        while (await MainActor.run { info.duration }) <= 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let basics = await MainActor.run { (info.duration, info.pixelText, info.fileSizeText, info.waveforms.count) }
        XCTAssertEqual(basics.0, movie.seconds, accuracy: 0.05)
        XCTAssertEqual(basics.1, "96×64")
        XCTAssertFalse(basics.2.isEmpty, "文件大小要有")
        XCTAssertEqual(basics.3, 0, "这段影片没有声音，不该长出音轨来")

        // 慢的那一轮照旧随后到：缩略图按 40 张采样
        while (await MainActor.run { info.thumbnails.count }) < 40, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let thumbnails = await MainActor.run { info.thumbnails }
        XCTAssertEqual(thumbnails.count, 40)
    }

    func testAudioLanesArriveWithTheLengthAsFlatLinesThenGetTheirEnvelope() async throws {
        // 一条单声道（麦克风）+ 一条双声道（系统声音），都是 440 赫的正弦波
        let movie = try makeMovie(seconds: 1.2, rate: 12, width: 96, height: 64, audioChannels: [1, 2])
        let info = V2RecordingAssetInfo()
        await MainActor.run { info.load(fileURL: movie.url) }

        let deadline = Date().addingTimeInterval(20)
        while (await MainActor.run { info.duration }) <= 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        // 第一轮：音轨清单和时长一起到——时间线有几行音轨靠它，等波形算完才有清单的话画面会跳一下。
        // 这时波形还是平线
        let first = await MainActor.run {
            (info.waveforms.map(\.label), info.waveforms.map(\.values), info.audioTracks.count, info.thumbnails.count)
        }
        XCTAssertEqual(first.0, ["麦克风", "系统声音"])
        XCTAssertEqual(first.2, 2)
        XCTAssertEqual(first.0.count, first.2, "波形和源音轨一一对应")
        for values in first.1 {
            XCTAssertEqual(values.count, 240)
            XCTAssertTrue(values.allSatisfy { $0 == 0 }, "第一轮给的是平线")
        }

        // 第二轮：波形填上了，行数和名字都没变
        while (await MainActor.run { info.thumbnails.count }) < 40, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let second = await MainActor.run { (info.waveforms, info.audioTracks.count) }
        XCTAssertEqual(second.0.map(\.label), ["麦克风", "系统声音"])
        XCTAssertEqual(second.1, 2)
        for lane in second.0 {
            XCTAssertEqual(lane.values.count, 240)
            XCTAssertGreaterThan(lane.values.max() ?? 0, 0.01, "\(lane.label)：一直响的正弦波，包络不该还是平线")
        }
    }

    func testLoadOfAMissingFileLeavesEverythingEmpty() async throws {
        let info = V2RecordingAssetInfo()
        await MainActor.run { info.load(fileURL: URL(fileURLWithPath: "/nonexistent/QuiteNoteTests/movie.mp4")) }
        try await Task.sleep(nanoseconds: 300_000_000)
        let state = await MainActor.run { (info.duration, info.thumbnails.count, info.waveforms.count) }
        XCTAssertEqual(state.0, 0)
        XCTAssertEqual(state.1, 0)
        XCTAssertEqual(state.2, 0)
    }

    // MARK: - 素材

    private struct MadeMovie { let url: URL; let seconds: Double }

    /// 造一段影片：深色底上一个从左走到右的橙色方块；`audioChannels` 每个元素一条音轨（几个声道），
    /// 内容是 440 赫的正弦波，和画面同时写进去
    private func makeMovie(seconds: Double, rate: Int32, width: Int, height: Int,
                           audioChannels: [Int] = [], file: String? = nil) throws -> MadeMovie {
        let url = work.appendingPathComponent(file ?? "movie-\(Int(seconds * 1000))-\(rate)-\(audioChannels.count).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        video.expectsMediaDataInRealTime = true
        writer.add(video)
        var audio: [(input: AVAssetWriterInput, channels: Int, nextSample: Int64)] = []
        for channels in audioChannels {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: channels,
                AVSampleRateKey: 48_000, AVEncoderBitRateKey: 96_000])
            input.expectsMediaDataInRealTime = true     // 不挂实时标记的输入会拖住别的输入的就绪
            writer.add(input)
            audio.append((input, channels, 0))
        }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let count = Int(seconds * Double(rate))
        let samplesPerFrame = Int64(48_000 / Int(rate))
        for index in 0..<count {
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixelBuffer)
            let buffer = try XCTUnwrap(pixelBuffer)
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = try XCTUnwrap(CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            context.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.2, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(CGColor(red: 0.9, green: 0.5, blue: 0.1, alpha: 1))
            context.fill(CGRect(x: Double(index) / Double(count) * Double(width - 20), y: 20, width: 16, height: 16))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            var description: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &description)
            let format = try XCTUnwrap(description)
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: rate),
                                            presentationTimeStamp: CMTime(value: CMTimeValue(index), timescale: rate),
                                            decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format,
                sampleTiming: &timing, sampleBufferOut: &sample)
            try awaitReady(video)
            video.append(try XCTUnwrap(sample))

            // 声音一路填到这一帧的末尾
            let until = Int64(index + 1) * samplesPerFrame
            for i in audio.indices {
                while audio[i].nextSample < until {
                    try awaitReady(audio[i].input)
                    audio[i].input.append(try audioBuffer(frames: Int(samplesPerFrame), channels: audio[i].channels,
                                                         startingAt: audio[i].nextSample))
                    audio[i].nextSample += samplesPerFrame
                }
            }
        }
        video.markAsFinished()
        for entry in audio { entry.input.markAsFinished() }
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count), timescale: rate))
        let finished = expectation(description: "finishWriting")
        writer.finishWriting { finished.fulfill() }
        wait(for: [finished], timeout: 20)
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
        return MadeMovie(url: url, seconds: Double(count) / Double(rate))
    }

    private func awaitReady(_ input: AVAssetWriterInput) throws {
        let readyBy = Date().addingTimeInterval(10)
        while !input.isReadyForMoreMediaData {
            guard Date() < readyBy else {
                throw NSError(domain: "QuiteNoteTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "编码器 10 秒都没就绪"])
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.002))
        }
    }

    /// 一包交错 16 位 PCM：440 赫正弦波，幅度 8000
    private func audioBuffer(frames: Int, channels: Int, startingAt firstSample: Int64) throws -> CMSampleBuffer {
        let bytesPerFrame = 2 * channels
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(bytesPerFrame), mFramesPerPacket: 1, mBytesPerFrame: UInt32(bytesPerFrame),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &description, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                       formatDescriptionOut: &format)
        var pcm = [Int16](repeating: 0, count: frames * channels)
        for frame in 0..<frames {
            let value = Int16(8000 * sin(Double(firstSample + Int64(frame)) * 2 * Double.pi * 440 / 48_000))
            for channel in 0..<channels { pcm[frame * channels + channel] = value }
        }
        let byteCount = pcm.count * MemoryLayout<Int16>.size
        var block: CMBlockBuffer?
        let created: OSStatus = pcm.withUnsafeBytes { raw in
            let status = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                offsetToData: 0, dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &block)
            guard status == kCMBlockBufferNoErr, let block, let base = raw.baseAddress else { return status }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
        }
        XCTAssertEqual(created, kCMBlockBufferNoErr)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                        presentationTimeStamp: CMTime(value: firstSample, timescale: 48_000),
                                        decodeTimeStamp: .invalid)
        var buffer: CMSampleBuffer?
        CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: try XCTUnwrap(block), formatDescription: try XCTUnwrap(format),
            sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &buffer)
        return try XCTUnwrap(buffer)
    }
}
