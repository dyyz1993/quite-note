import AVFoundation
import CoreGraphics
import CoreMedia
import XCTest
@testable import QuiteNote

/// 快剪的素材分析：时长 / 分辨率 / 大小要先发出去，缩略图 / 波形随后（#219）。
/// 以前四样等缩略图全算完一起发，快剪打开后的头几秒总长一直是 1 秒的占位。
final class RecordingAssetInfoTests: XCTestCase {

    func testLoadPublishesLengthResolutionAndSizeOfTheMovie() async throws {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuiteNote-AssetInfoTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let movie = try makeMovie(seconds: 1.2, rate: 12, width: 96, height: 64, in: work)

        let info = V2RecordingAssetInfo()
        await MainActor.run { info.load(fileURL: movie.url) }

        // 后台线程算、结果回主线程：轮询到时长出来为止
        let deadline = Date().addingTimeInterval(20)
        while (await MainActor.run { info.duration }) <= 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let basics = await MainActor.run { (info.duration, info.pixelText, info.fileSizeText) }
        XCTAssertEqual(basics.0, movie.seconds, accuracy: 0.05)
        XCTAssertEqual(basics.1, "96×64")
        XCTAssertFalse(basics.2.isEmpty, "文件大小要有（footer 上显示）")

        // 慢的那一半照旧随后到：缩略图按 40 张采样
        while (await MainActor.run { info.thumbnails.count }) < 40, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let thumbnails = await MainActor.run { info.thumbnails }
        XCTAssertEqual(thumbnails.count, 40)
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

    /// 造一段影片：深色底上一个从左走到右的橙色方块
    private struct MadeMovie { let url: URL; let seconds: Double }

    private func makeMovie(seconds: Double, rate: Int32, width: Int, height: Int, in work: URL) throws -> MadeMovie {
        let url = work.appendingPathComponent("movie-\(Int(seconds * 1000))-\(rate).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let count = Int(seconds * Double(rate))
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
            let readyBy = Date().addingTimeInterval(10)
            while !input.isReadyForMoreMediaData {
                guard Date() < readyBy else {
                    throw NSError(domain: "QuiteNoteTests", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "编码器 10 秒都没就绪"])
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.002))
            }
            input.append(try XCTUnwrap(sample))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count), timescale: rate))
        let finished = expectation(description: "finishWriting")
        writer.finishWriting { finished.fulfill() }
        wait(for: [finished], timeout: 20)
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
        return MadeMovie(url: url, seconds: Double(count) / Double(rate))
    }
}
