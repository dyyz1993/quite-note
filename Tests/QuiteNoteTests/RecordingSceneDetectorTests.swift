import AVFoundation
import CoreGraphics
import CoreMedia
import XCTest
@testable import QuiteNote

final class RecordingSceneDetectorTests: XCTestCase {

    private var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuiteNote-SceneDetectorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: work)
    }

    /// 构造 64×36 32BGRA 帧：填充底色，并可选画一个实心矩形（模拟弹窗 / 局部区域切换）。
    private func makeFrame(bg: (UInt8, UInt8, UInt8),
                           rect: (x: Range<Int>, y: Range<Int>, color: (UInt8, UInt8, UInt8))? = nil) -> [UInt8] {
        let w = RecordingSceneDetector.sampleWidth
        let h = RecordingSceneDetector.sampleHeight
        let bpr = w * 4
        var buf = [UInt8](repeating: 0, count: h * bpr)
        for y in 0..<h {
            for x in 0..<w {
                let o = y * bpr + x * 4
                let c = (rect != nil && rect!.x.contains(x) && rect!.y.contains(y)) ? rect!.color : bg
                buf[o] = c.2     // B
                buf[o + 1] = c.1 // G
                buf[o + 2] = c.0 // R
                buf[o + 3] = 255
            }
        }
        return buf
    }

    func testCenteredModalPopupStillDetectedEvenWhenGlobalMeanIsBelowOldThreshold() {
        // 深色背景上弹出占 ~25% 屏幕面积的浅色居中弹窗：旧的「全图均值 > 0.14」漏检，新分块分值稳稳过线
        let before = makeFrame(bg: (30, 34, 44))
        let after = makeFrame(bg: (30, 34, 44), rect: (16..<48, 9..<27, (170, 178, 190)))

        let metrics = RecordingSceneDetector.frameDifference(
            prev: before, curr: after,
            width: RecordingSceneDetector.sampleWidth,
            height: RecordingSceneDetector.sampleHeight,
            bytesPerRow: RecordingSceneDetector.sampleWidth * 4
        )
        XCTAssertLessThan(metrics.meanDiff, 0.15, "全图均值很低，恰好对应旧 0.14 阈值容易漏检的场景")
        XCTAssertGreaterThan(metrics.topBlockDiff, 0.35, "弹窗所在块差异显著")
        XCTAssertGreaterThan(metrics.score, RecordingSceneDetector.defaultMinScore * 3)
    }

    func testDarkWindowSwitchScoresAboveDetectionThreshold() {
        // 深色主题之间切换（如终端切设置页，整体色差 ~24/255 ≈ 0.094）
        let term = makeFrame(bg: (20, 24, 32))
        let settings = makeFrame(bg: (44, 50, 66))

        let metrics = RecordingSceneDetector.frameDifference(
            prev: term, curr: settings,
            width: RecordingSceneDetector.sampleWidth,
            height: RecordingSceneDetector.sampleHeight,
            bytesPerRow: RecordingSceneDetector.sampleWidth * 4
        )
        XCTAssertLessThan(metrics.meanDiff, 0.14, "旧 0.14 阈值检不出深色主题切换")
        XCTAssertGreaterThan(metrics.score, RecordingSceneDetector.defaultMinScore)
    }

    func testTinyCursorBlinkIsIgnored() {
        let base = makeFrame(bg: (30, 35, 45))
        let blink = makeFrame(bg: (30, 35, 45), rect: (10..<12, 10..<12, (240, 240, 240)))

        let metrics = RecordingSceneDetector.frameDifference(
            prev: base, curr: blink,
            width: RecordingSceneDetector.sampleWidth,
            height: RecordingSceneDetector.sampleHeight,
            bytesPerRow: RecordingSceneDetector.sampleWidth * 4
        )
        XCTAssertLessThan(metrics.score, RecordingSceneDetector.defaultMinScore)
    }

    func testSteadyScrollDoesNotTriggerFalseSceneCuts() {
        // 连续 4 秒的匀速滚屏：每 0.1s 都有 0.08 的持续变化，但没有相对邻域突起
        let samples = (1...40).map { i in
            RecordingSceneDetector.Sample(time: Double(i) * 0.1, score: 0.08 + (i % 2 == 0 ? 0.005 : 0))
        }
        let cuts = RecordingSceneDetector.detectCuts(samples: samples)
        XCTAssertTrue(cuts.isEmpty, "连续匀速滚屏不应误报转场，实际：\(cuts)")
    }

    func testTwoClearCutsDetectedAndDoubleFrameFadeCollapsesToOne() {
        // 静止画面里 1.5s 有一处跨两帧的转场（0.18 + 0.32），3.2s 有一处单帧切页（0.25）
        var samples: [RecordingSceneDetector.Sample] = []
        for i in 1...45 {
            let t = Double(i) * 0.1
            var s = 0.004
            if i == 14 { s = 0.18 }
            if i == 15 { s = 0.32 }
            if i == 32 { s = 0.25 }
            samples.append(.init(time: t, score: s))
        }
        let cuts = RecordingSceneDetector.detectCuts(samples: samples)
        XCTAssertEqual(cuts.count, 2)
        XCTAssertEqual(cuts[0], 1.5, accuracy: 0.01, "跨两帧转场应取峰值那一帧且不重复打刀")
        XCTAssertEqual(cuts[1], 3.2, accuracy: 0.01)
    }

    func testMaxCountKeepsStrongestCutsSortedByTime() {
        var samples: [RecordingSceneDetector.Sample] = []
        for i in 0..<60 {
            let base = Double(i)
            samples.append(.init(time: base + 0.1, score: 0.002))
            samples.append(.init(time: base + 0.3, score: 0.002))
            // 越靠后的转场分数越高，测试超出 maxCount=5 时不会简单截断丢掉后面的强转场
            samples.append(.init(time: base + 0.5, score: 0.10 + Double(i) * 0.01))
            samples.append(.init(time: base + 0.7, score: 0.002))
        }
        let cuts = RecordingSceneDetector.detectCuts(samples: samples, maxCount: 5)
        XCTAssertEqual(cuts.count, 5)
        XCTAssertEqual(cuts, cuts.sorted(), "输出必须按时间升序")
        XCTAssertGreaterThan(cuts.first ?? 0, 50.0, "应保留最显著的后 5 个而不是前 5 个")
    }

    func testDetectOnRealSyntheticMovieFindsModalAndPageSwitch() async throws {
        // 真实 H.264 MP4：0–1.2s 深色界面，1.2–2.4s 居中白弹窗，2.4–3.6s 亮色网页
        let url = work.appendingPathComponent("scene-cuts.mp4")
        try makeSceneMovie(url: url, width: 160, height: 96, fps: 15)

        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(videoTracks.first)
        let cuts = RecordingSceneDetector.detect(asset: asset, track: track)

        XCTAssertEqual(cuts.count, 2, "应检出居中弹窗(1.2s)与切亮页(2.4s)两处转场，实际：\(cuts)")
        XCTAssertEqual(cuts[0], 1.2, accuracy: 0.25)
        XCTAssertEqual(cuts[1], 2.4, accuracy: 0.25)
    }

    private func makeSceneMovie(url: URL, width: Int, height: Int, fps: Int32) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let totalFrames = Int(3.6 * Double(fps))
        for frame in 0..<totalFrames {
            let t = Double(frame) / Double(fps)
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pb)
            let buffer = pb!
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let bpr = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height {
                for x in 0..<width {
                    let o = y * bpr + x * 4
                    let rgb: (UInt8, UInt8, UInt8)
                    if t < 1.2 {
                        rgb = (24, 28, 38)
                    } else if t < 2.4 {
                        let inModal = x >= width / 4 && x < width * 3 / 4 && y >= height / 4 && y < height * 3 / 4
                        rgb = inModal ? (230, 234, 240) : (24, 28, 38)
                    } else {
                        rgb = (245, 248, 252)
                    }
                    base[o] = rgb.2
                    base[o + 1] = rgb.1
                    base[o + 2] = rgb.0
                    base[o + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: fps))
        }
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        XCTAssertEqual(writer.status, .completed, "合成测试视频应成功：\(writer.error?.localizedDescription ?? "")")
    }
}
