import AVFoundation
import CoreGraphics
import CoreMedia
import XCTest
@testable import QuiteNote

/// 录屏画面的编码设置（#223）：恒定质量，不是平均码率。
/// 以前是「像素 × 帧率 × 0.22、钳 2M–20M」的平均码率——在这种实时录屏的用法下像预算上限，
/// 画面几乎不动也会把码率花掉（大选区每分钟 116 MB）。
final class RecordingVideoEncodingTests: XCTestCase {

    func testSettingsAskForConstantQualityAndNoBitRate() {
        let properties = V2RecordingVideoEncoding.compressionProperties
        XCTAssertEqual(properties[AVVideoQualityKey] as? Double, 0.7)
        // 码率键（平均码率、数据率上限）一出现，编码器就不按恒定质量走了——字典里只许有质量这一个键
        XCTAssertEqual(properties.count, 1)
        XCTAssertNil(properties[AVVideoAverageBitRateKey], "平均码率：静止画面也会把预算花掉")
    }

    func testQualityStaysAtTheMeasuredSweetSpot() {
        // 0.6 和 0.7 之间质量差一大截（PSNR 差 5 dB）；0.75 / 0.8 体积大 26% / 83%、PSNR 只多 0.8 / 1.7 dB。
        // 要调这个数先重跑 tools/bitrate-probe（issue #223 有数字）
        XCTAssertEqual(V2RecordingVideoEncoding.quality, 0.7, accuracy: 0.0001)
    }

    func testOutputSettingsAreH264AtTheRequestedSize() {
        let settings = V2RecordingVideoEncoding.outputSettings(pixelWidth: 2800, pixelHeight: 1680)
        XCTAssertEqual(settings[AVVideoCodecKey] as? AVVideoCodecType, .h264, "发到哪个聊天软件都能播，不换编码")
        XCTAssertEqual(settings[AVVideoWidthKey] as? Int, 2800)
        XCTAssertEqual(settings[AVVideoHeightKey] as? Int, 1680)
        let properties = settings[AVVideoCompressionPropertiesKey] as? [String: Any]
        XCTAssertEqual(properties?[AVVideoQualityKey] as? Double, 0.7)
        // 关键帧间隔不动：快剪的直通导出和拖动都靠它
        XCTAssertNil(properties?[AVVideoMaxKeyFrameIntervalKey])
    }

    /// 真按这份设置写一段影片：写入器收下了，读得回来，帧数、尺寸都对
    func testWriterAcceptsTheSettingsAndTheMoviePlaysBack() async throws {
        let width = 96, height = 64, rate: Int32 = 12, frames = 8
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuiteNote-VideoEncodingTests-\(UUID().uuidString).mp4")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video,
                                       outputSettings: V2RecordingVideoEncoding.outputSettings(pixelWidth: width, pixelHeight: height))
        input.expectsMediaDataInRealTime = true          // 引擎也这么挂
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for index in 0..<frames {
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
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))     // 整块先铺满：像素缓冲里是没初始化过的内存
            context.setFillColor(CGColor(red: 0.9, green: 0.5, blue: 0.1, alpha: 1))
            context.fill(CGRect(x: index * 8, y: 20, width: 16, height: 16))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            var description: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &description)
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: rate),
                                            presentationTimeStamp: CMTime(value: CMTimeValue(index), timescale: rate),
                                            decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: try XCTUnwrap(description),
                sampleTiming: &timing, sampleBufferOut: &sample)
            let readyBy = Date().addingTimeInterval(10)
            while !input.isReadyForMoreMediaData {
                guard Date() < readyBy else { throw NSError(domain: "QuiteNoteTests", code: 1,
                                                             userInfo: [NSLocalizedDescriptionKey: "编码器 10 秒都没就绪"]) }
                RunLoop.current.run(until: Date().addingTimeInterval(0.002))
            }
            input.append(try XCTUnwrap(sample))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: rate))
        let finished = expectation(description: "finishWriting")
        writer.finishWriting { finished.fulfill() }
        await fulfillment(of: [finished], timeout: 20)
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")

        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(Int(size.width), width)
        XCTAssertEqual(Int(size.height), height)
        // 数帧要解成像素再数：只要压缩数据（outputSettings 为 nil）的话，读取器会把剪辑表两头的 0 字节标记也当成样本吐出来
        // （实测 8 帧的片子数出 12「帧」；媒体的计时还整体晚了 2 帧、靠剪辑表补回来）
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetImageBuffer(sample) != nil { count += 1 }
        }
        XCTAssertEqual(count, frames, "写进去几帧就读回几帧")
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, Double(frames) / Double(rate), accuracy: 0.05, "时长按显示时间算（剪辑表把编码器晚的那 2 帧补回来了）")
    }
}
