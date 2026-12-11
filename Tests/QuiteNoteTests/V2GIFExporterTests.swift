import AVFoundation
import CoreGraphics
import CoreMedia
import ImageIO
import XCTest
@testable import QuiteNote

/// 录屏 → GIF（#202）。纯函数 + 真转一段小影片再按 GIF 文件格式解析。
///
/// 选型实测（2026-12-10）：ImageIO 给整段 GIF 只算一张全局调色板、逐帧没有局部调色板；文字清晰；
/// 真实成片 8.9 秒 → 0.65 MB。GIF 的帧时长只能是最小 10 毫秒的整数倍，所以 15fps 要 60 / 70 交替着写。
final class V2GIFExporterTests: XCTestCase {

    private var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuiteNote-GIFTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: work)
    }

    // MARK: - 每帧时长

    func testFifteenFramesPerSecondAlternatesSixtyAndSeventyMilliseconds() {
        let delays = V2GIFExporter.frameDelays(framesPerSecond: 15, count: 150)
        XCTAssertEqual(delays.count, 150)
        // 全写成 70 毫秒的话 10 秒会变成 10.5 秒
        XCTAssertEqual(delays.reduce(0, +), 10.0, accuracy: 0.0001)
        XCTAssertEqual(delays[0], 0.07, accuracy: 0.0001)
        XCTAssertEqual(delays[1], 0.06, accuracy: 0.0001)
    }

    func testEveryFrameDelayIsAMultipleOfTenMilliseconds() {
        for rate in [10.0, 15.0] {
            for delay in V2GIFExporter.frameDelays(framesPerSecond: rate, count: 400) {
                XCTAssertEqual(delay * 100, (delay * 100).rounded(), accuracy: 0.0001, "\(rate)fps：\(delay)")
                XCTAssertGreaterThanOrEqual(delay, 0.01)
            }
        }
    }

    func testTenFramesPerSecondIsExactlyOneHundredMilliseconds() {
        XCTAssertTrue(V2GIFExporter.frameDelays(framesPerSecond: 10, count: 30).allSatisfy { abs($0 - 0.1) < 0.0001 })
    }

    func testNoFramesNoDelays() {
        XCTAssertTrue(V2GIFExporter.frameDelays(framesPerSecond: 15, count: 0).isEmpty)
        XCTAssertTrue(V2GIFExporter.frameDelays(framesPerSecond: 0, count: 10).isEmpty)
    }

    // MARK: - 输出尺寸

    func testWideMovieIsScaledDownToTheMaximumWidth() {
        let size = V2GIFExporter.outputSize(natural: CGSize(width: 2000, height: 1200), maxWidth: 640)
        XCTAssertEqual(size, CGSize(width: 640, height: 384))
    }

    func testNarrowMovieIsNeverUpscaled() {
        // 高跟着等比、向下取偶数（333 → 332）
        let size = V2GIFExporter.outputSize(natural: CGSize(width: 500, height: 333), maxWidth: 640)
        XCTAssertEqual(size, CGSize(width: 500, height: 332))
    }

    func testMissingDimensionsGiveNoSize() {
        XCTAssertEqual(V2GIFExporter.outputSize(natural: .zero, maxWidth: 640), .zero)
        XCTAssertEqual(V2GIFExporter.outputSize(natural: CGSize(width: 100, height: 50), maxWidth: 0), .zero)
    }

    // MARK: - 降档

    func testReducingLowersTheFrameRateFirstThenTheWidth() {
        let first = V2GIFExporter.reduced(.standard)
        XCTAssertEqual(first, V2GIFExporter.Options(framesPerSecond: 10, maxWidth: 640))
        let second = first.flatMap { V2GIFExporter.reduced($0) }
        XCTAssertEqual(second, V2GIFExporter.Options(framesPerSecond: 10, maxWidth: 480))
        XCTAssertNil(second.flatMap { V2GIFExporter.reduced($0) }, "已经最低，没有再低的档")
    }

    func testQualityCoversEveryFrameRateAndWidthCombination() {
        XCTAssertEqual(V2GIFQuality.allCases.count, 4)
        XCTAssertEqual(V2GIFQuality.smooth.options, .standard)
        for quality in V2GIFQuality.allCases {
            XCTAssertEqual(V2GIFQuality.matching(quality.options), quality, "\(quality) 要能从参数认回来")
            XCTAssertTrue(V2GIFExporter.frameRates.contains(quality.options.framesPerSecond))
            XCTAssertTrue(V2GIFExporter.maxWidths.contains(quality.options.maxWidth))
        }
        XCTAssertNil(V2GIFQuality.matching(.init(framesPerSecond: 12, maxWidth: 300)), "不认识的组合不当成一档")
        XCTAssertEqual(V2GIFQuality.smooth.localizedName, "流畅 · 15 帧 / 640px")
    }

    func testGIFIsNamedAfterTheMovieInTheGivenDirectory() {
        let movie = URL(fileURLWithPath: "/tmp/exports/录屏 2026-12-10 23.23.21.mp4")
        let gif = V2GIFExportController.gifURL(for: movie, in: URL(fileURLWithPath: "/tmp/gifs"))
        XCTAssertEqual(gif.path, "/tmp/gifs/录屏 2026-12-10 23.23.21.gif")
    }

    func testGIFOfAnEditedVersionIsNamedLikeTheEditedMovie() {
        let source = URL(fileURLWithPath: "/tmp/exports/录屏 2026-12-10 23.23.21.mp4")
        let directory = work.appendingPathComponent("gif-dir-\(UUID().uuidString)", isDirectory: true)
        // 重名加 -2、-3：先造一个同名的占位
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let first = V2GIFExportController.editedGIFURL(for: source, in: directory)
        XCTAssertEqual(first.lastPathComponent, "录屏 2026-12-10 23.23.21 - 剪辑版.gif")
        XCTAssertTrue(FileManager.default.createFile(atPath: first.path, contents: Data()))
        XCTAssertEqual(V2GIFExportController.editedGIFURL(for: source, in: directory).lastPathComponent,
                       "录屏 2026-12-10 23.23.21 - 剪辑版-2.gif")
        // 源文件自己就是剪辑版时（快剪开着剪辑版再导一次），不叠后缀
        XCTAssertEqual(V2GIFExportController.editedGIFURL(
            for: URL(fileURLWithPath: "/tmp/exports/录屏 2026-12-10 23.23.21 - 剪辑版.mp4"),
            in: URL(fileURLWithPath: "/tmp/elsewhere")).lastPathComponent, "录屏 2026-12-10 23.23.21 - 剪辑版.gif")
    }

    // MARK: - 真转

    func testExportWritesAStandardGIF() async throws {
        let movie = try makeMovie(seconds: 1.2, rate: 12, width: 96, height: 64)
        let gif = work.appendingPathComponent("tiny.gif")
        let progress = ProgressLog()
        let landed = try await V2GIFExporter.export(
            from: movie, to: gif, options: .init(framesPerSecond: 10, maxWidth: 80)) { progress.append($0) }

        XCTAssertEqual(landed, gif)
        let summary = Self.summarize(gif: gif)
        let movieSeconds = CMTimeGetSeconds(try await AVURLAsset(url: movie).load(.duration))
        let wantedFrames = Int((movieSeconds * 10).rounded(.down))       // 影片 14 帧 ÷ 12 = 1.167 秒 → 11 帧
        XCTAssertEqual(summary.width, 80)
        XCTAssertEqual(summary.height, 52, "96×64 等比缩到 80 宽，向下取偶数")
        XCTAssertEqual(summary.frames, wantedFrames)
        XCTAssertEqual(summary.totalDelay, Double(wantedFrames) / 10, accuracy: 0.001, "总时长 = 帧数 ÷ 帧率")
        XCTAssertGreaterThan(summary.globalColors, 0, "要有一张全局调色板")
        XCTAssertEqual(summary.localTables, 0, "逐帧不该各带一张局部调色板——那样帧与帧之间会闪")
        XCTAssertTrue(summary.loops, "循环播放")
        XCTAssertEqual(progress.all.count, summary.frames, "进度每帧回调一次")
        XCTAssertEqual(progress.all.last ?? 0, 1, accuracy: 0.0001)
    }

    func testExportRefusesMoviesLongerThanTheLimit() async throws {
        let movie = try makeMovie(seconds: 61, rate: 2, width: 64, height: 48)
        let gif = work.appendingPathComponent("long.gif")
        do {
            _ = try await V2GIFExporter.export(from: movie, to: gif, options: .standard)
            XCTFail("61 秒的影片不该被转成 GIF")
        } catch let error as V2GIFExporter.GIFError {
            XCTAssertEqual(error, .tooLong(seconds: 61))
            XCTAssertTrue(error.errorDescription?.contains("60 秒") == true, "\(String(describing: error.errorDescription))")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: gif.path), "拒绝时不留半截文件")
    }

    func testExportOfAMovieWithoutVideoFails() async throws {
        let empty = work.appendingPathComponent("empty.mp4")
        XCTAssertTrue(FileManager.default.createFile(atPath: empty.path, contents: Data()))
        let gif = work.appendingPathComponent("empty.gif")
        do {
            _ = try await V2GIFExporter.export(from: empty, to: gif, options: .standard)
            XCTFail("空文件不该转出东西")
        } catch {
            // AVFoundation 对空文件抛的是它自己的读盘错误，或者我们的 noVideo——都算对
            XCTAssertFalse(FileManager.default.fileExists(atPath: gif.path))
        }
    }

    // MARK: - 素材与解析

    /// 进度回调在后台线程上，收集起来要加锁
    private final class ProgressLog: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Double] = []
        func append(_ value: Double) {
            lock.lock()
            values.append(value)
            lock.unlock()
        }
        var all: [Double] {
            lock.lock()
            defer { lock.unlock() }
            return values
        }
    }

    /// 造一段影片：一个从左走到右的橙色方块（每帧都和上一帧不同）
    private func makeMovie(seconds: Double, rate: Int32, width: Int, height: Int) throws -> URL {
        let url = work.appendingPathComponent("movie-\(Int(seconds))-\(rate).mp4")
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
            let deadline = Date().addingTimeInterval(10)
            while !input.isReadyForMoreMediaData {
                guard Date() < deadline else { throw NSError(domain: "QuiteNoteTests", code: 1,
                                                             userInfo: [NSLocalizedDescriptionKey: "编码器 10 秒都没就绪"]) }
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
        return url
    }

    private struct GIFSummary {
        var width = 0, height = 0, globalColors = 0, frames = 0, localTables = 0, loops = false
        var delays: [Double] = []
        var totalDelay: Double { delays.reduce(0, +) }
    }

    /// 按 GIF 文件格式走一遍：头、全局调色板、扩展块、图像描述符
    private static func summarize(gif url: URL) -> GIFSummary {
        let data = [UInt8](try! Data(contentsOf: url))
        var summary = GIFSummary()
        guard data.count > 13 else { return summary }
        func word(_ offset: Int) -> Int { Int(data[offset]) | Int(data[offset + 1]) << 8 }
        summary.width = word(6)
        summary.height = word(8)
        if data[10] & 0x80 != 0 { summary.globalColors = 2 << Int(data[10] & 7) }
        var cursor = 13 + summary.globalColors * 3
        while cursor + 1 < data.count {
            if data[cursor] == 0x21 {                         // 扩展块
                let label = data[cursor + 1]
                cursor += 2
                if label == 0xF9 {                            // 图形控制扩展：时长，10 毫秒为单位
                    summary.delays.append(Double(word(cursor + 2)) / 100)
                } else if label == 0xFF, cursor + 12 <= data.count {
                    // 应用扩展：循环播放写在 NETSCAPE2.0 里
                    summary.loops = data[cursor] == 11
                        && String(bytes: data[(cursor + 1)..<(cursor + 12)], encoding: .ascii) == "NETSCAPE2.0"
                }
                while cursor < data.count && data[cursor] != 0 { cursor += Int(data[cursor]) + 1 }
                cursor += 1
            } else if data[cursor] == 0x2C {                  // 图像描述符
                summary.frames += 1
                if data[cursor + 9] & 0x80 != 0 {
                    summary.localTables += 1
                    cursor += (2 << Int(data[cursor + 9] & 7)) * 3
                }
                cursor += 11                                 // 描述符 10 字节 + LZW 最小码长 1 字节
                while cursor < data.count && data[cursor] != 0 { cursor += Int(data[cursor]) + 1 }
                cursor += 1
            } else {
                break                                        // 0x3B 结束
            }
        }
        return summary
    }
}
