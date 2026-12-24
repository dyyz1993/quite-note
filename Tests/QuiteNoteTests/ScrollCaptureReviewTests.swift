import XCTest
import CoreGraphics
@testable import QuiteNote

/// 2026-12-24 发布前独立代码审查（PR #259）交回的问题，逐条先红后绿。
/// 页面构造和 ScrollStitchTests 里的同类（那边是 private 的），这里自带一份
final class ScrollCaptureReviewTests: XCTestCase {

    private let width = 120
    private let frameHeight = 200

    // MARK: - 测试图的构造

    /// 非周期页面：每一行的像素由行号决定（行号的高低位混进亮度），方便定位「这一行是页面的第几行」
    private func makePage(width: Int, height: Int) -> GrayImage {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                // 背景 240 上下；每行一个 40 行周期的暗块（宽 30），行号高位调亮度——行行不同
                let block = ((y * 37 + x * 11) % 97 < 30) ? 70 : 0
                pixels[y * width + x] = UInt8(clamping: 225 + ((y >> 3) % 7) * 4 - block)
            }
        }
        return GrayImage(width: width, height: height, pixels: pixels)
    }

    private func crop(_ page: GrayImage, top: Int, height: Int) -> GrayImage {
        var out = [UInt8](repeating: 0, count: page.width * height)
        for row in 0..<height {
            for x in 0..<page.width {
                out[row * page.width + x] = page.pixels[(top + row) * page.width + x]
            }
        }
        return GrayImage(width: page.width, height: height, pixels: out)
    }

    /// 灰度图 → RGBA 字节（灰度复制到 R/G/B，alpha 255）
    private func rgba(_ image: GrayImage) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: image.width * image.height * 4)
        for i in 0..<(image.width * image.height) {
            out[i * 4] = image.pixels[i]; out[i * 4 + 1] = image.pixels[i]; out[i * 4 + 2] = image.pixels[i]
        }
        return out
    }

    private func rgbaBytes(of image: CGImage) -> [UInt8] {
        let w = image.width, h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buf
    }

    private func gray(_ rgba: [UInt8], x: Int, y: Int, width: Int) -> UInt8 {
        let i = (y * width + x) * 4
        return UInt8((Int(rgba[i]) * 299 + Int(rgba[i + 1]) * 587 + Int(rgba[i + 2]) * 114) / 1000)
    }

    /// 长图必须是页面 [firstRow, lastRow) 的逐像素拷贝。返回第一处对不上的位置
    private func firstMismatch(_ image: CGImage, page: GrayImage, firstRow: Int, lastRow: Int) -> (x: Int, y: Int, got: UInt8, want: UInt8)? {
        let bytes = rgbaBytes(of: image)
        XCTAssertEqual(image.height, lastRow - firstRow, "长图高度")
        for y in 0..<(lastRow - firstRow) where y < image.height {
            for x in stride(from: 0, to: page.width, by: 2) {
                let got = gray(bytes, x: x, y: y, width: page.width)
                let want = page.pixels[(firstRow + y) * page.width + x]
                if abs(Int(got) - Int(want)) > 2 { return (x, y, got, want) }
            }
        }
        return nil
    }

    /// 带吸底栏的帧：底部 footer 行是深色实心栏（不随内容滚动）
    private func withFooter(_ frame: GrayImage, footer: Int) -> GrayImage {
        var f = frame
        for y in (frameHeight - footer)..<frameHeight {
            for x in 0..<f.width { f.pixels[y * f.width + x] = 30 }
        }
        return f
    }

    // MARK: - 审查第 1 条：滚到起点上面再往下，接缝处重一段

    /// 不在页面顶端开始，往上滚过了起点（触控板惯性很容易冲过头），再往下。
    /// 以前把新顶点钳到 0，可锚点已经是「起点上方」的那一帧——再往下时接上的是当前帧的最后 d 行，
    /// 和长图末尾重复，之后一直错位。长图必须还是页面的一段连续内容
    func testScrollingAboveTheStartThenDownDoesNotDuplicateRows() {
        let page = makePage(width: width, height: 900)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        // 起点 300；上 40、上 60（回到起点）、上 50（到起点上面）、下 50、下 100、下 40
        let tops = [300, 260, 200, 150, 200, 300, 340]
        for top in tops {
            _ = stitcher.push(gray: crop(page, top: top, height: frameHeight), colorBytes: rgba(crop(page, top: top, height: frameHeight)))
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图") }
        // 现在的画面是页面的 [340, 540)：从它往上滚回去的内容也要都在（起点跟着上移到 150）
        XCTAssertNil(firstMismatch(image, page: page, firstRow: 150, lastRow: 540),
                     "滚到起点上方再往下，长图必须是页面 [150, 540) 的连续内容")
    }

    /// 在页面顶端起、往下滚了一段再回到顶端：长图还是从页面第 0 行开始的那一段
    func testScrollingBackUpToTheStartKeepsTheTop() {
        let page = makePage(width: width, height: 900)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        for top in [0, 40, 90, 150, 100, 40, 0, 30] {
            _ = stitcher.push(gray: crop(page, top: top, height: frameHeight), colorBytes: rgba(crop(page, top: top, height: frameHeight)))
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图") }
        XCTAssertNil(firstMismatch(image, page: page, firstRow: 0, lastRow: 230), "回到顶端再往下 30")
    }

    // MARK: - 审查第 6 条里「滚动后才出现的底栏」

    /// 第一帧没有吸底栏，滚起来才出现：第一帧末尾不能按「这一帧量出来的栏高」去裁，那裁掉的是真内容
    func testFooterAppearingAfterTheFirstFrameDoesNotEatContent() {
        let page = makePage(width: width, height: 900)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        let first = crop(page, top: 0, height: frameHeight)
        _ = stitcher.push(gray: first, colorBytes: rgba(first))
        var frames = 0
        for top in stride(from: 40, through: 320, by: 40) {
            let f = withFooter(crop(page, top: top, height: frameHeight), footer: 40)
            _ = stitcher.push(gray: f, colorBytes: rgba(f))
            frames += 1
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图") }
        // 最后一帧：可见内容是页面 [320, 480)
        XCTAssertNil(firstMismatch(image, page: page, firstRow: 0, lastRow: 480), "共推了 \(frames) 帧带底栏的帧")
    }

    // MARK: - 审查没提到、写测试时推演出来的：一大块纯色经过选区底边

    /// 页面中间有一大块纯色（深色大图、整块色块都这样）。它经过选区底边的那几帧，两帧底部若干行
    /// 恰好相同，被「底栏从 0 长出来无条件认」当成了吸底栏——那几行内容被重复拼进去
    func testSolidBlockPassingTheBottomEdgeIsNotMistakenForAFooter() {
        var pixels = [UInt8](repeating: 255, count: width * 1200)
        for y in 0..<1200 {
            for x in 0..<width {
                // 白底上每 30 行一条文字一样的细纹；第 500~800 行是一整块深色
                let text = ((y % 30) < 8 && (x * 7 + y * 3) % 11 < 5) ? 60 : 255
                pixels[y * width + x] = (500..<800).contains(y) ? UInt8(30 + (y - 500) % 3) : UInt8(text)
            }
        }
        let page = GrayImage(width: width, height: 1200, pixels: pixels)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        for top in stride(from: 0, through: 600, by: 40) {
            let f = crop(page, top: top, height: frameHeight)
            _ = stitcher.push(gray: f, colorBytes: rgba(f))
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图") }
        XCTAssertNil(firstMismatch(image, page: page, firstRow: 0, lastRow: 800),
                     "纯色大块经过底边时被当成了吸底栏")
    }
}

// MARK: - 帧处理器（审查第 2、13 条）

final class ScrollFrameProcessorTests: XCTestCase {

    /// 假的帧源：往里塞帧，处理器来取
    private final class FakeFrameSource: ScrollFrameSource {
        var frames: [CGImage] = []
        var takes = 0
        func takeLatestFrame() -> CGImage? { takes += 1; return frames.isEmpty ? nil : frames.removeFirst() }
        func dumpRecentFrames(reason: String) {}
    }

    private let width = 120
    private let frameHeight = 200

    private func cgImage(_ pixels: [UInt8], width: Int, height: Int) -> CGImage {
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) { rgba[i * 4] = pixels[i]; rgba[i * 4 + 1] = pixels[i]; rgba[i * 4 + 2] = pixels[i] }
        let ctx = CGContext(data: &rgba, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    /// 一帧的像素：每一行由（页面上这一行的行号）经乘法散列决定，行行不同、没有周期。
    /// （原来用的 (行号×37) 公式 200 行一周期，隔一帧高的内容也能「对上」）
    private func pagePixels(top: Int) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: width * frameHeight)
        for y in 0..<frameHeight {
            let row = UInt32(truncatingIfNeeded: top + y) &* 2_654_435_761
            let rowValue = UInt8(truncatingIfNeeded: (row >> 13) % 200 + 30)
            for x in 0..<width {
                p[y * width + x] = rowValue ^ UInt8(truncatingIfNeeded: x &* 7)
            }
        }
        return p
    }

    /// 没有帧的时候不许回调「空了」：以前取不到帧也回调，控制器立刻再喂，整个会话都在空转
    func testNoFrameMeansNoIdleCallback() {
        let processor = ScrollFrameProcessor()
        let source = FakeFrameSource()
        processor.prepare(width: width, frameHeight: frameHeight)
        let prepared = expectation(description: "prepare")
        processor.onIdle = { prepared.fulfill() }
        wait(for: [prepared], timeout: 5)

        var snapshots = 0
        var idleAfterFrames = 0
        var frameProcessed = false
        let done = expectation(description: "the real frame's onIdle")
        processor.onSnapshot = { _ in snapshots += 1; frameProcessed = true }
        processor.onIdle = {
            idleAfterFrames += 1
            if frameProcessed { done.fulfill() }
        }
        processor.processNext(from: source)       // 没帧
        processor.processNext(from: source)       // 还是没帧
        source.frames = [cgImage(pagePixels(top: 0), width: width, height: frameHeight)]
        processor.processNext(from: source)       // 真有一帧
        wait(for: [done], timeout: 5)
        XCTAssertEqual(snapshots, 1, "没帧的两次不该出快照")
        XCTAssertEqual(source.takes, 3)
        // 没帧的两次不许回调 onIdle（否则控制器立刻再喂、整个会话空转）；
        // 真正处理完那一帧回调一次，留给控制器再喂
        XCTAssertEqual(idleAfterFrames, 1, "取不到帧时也回调了 onIdle：\(idleAfterFrames) 次")
    }

    /// 绿框要 3 帧迟滞：偶发一帧对不上不算丢，连续 3 帧才算。以前一帧对不上绿框就闪掉
    func testLostNeedsThreeConsecutiveFrames() {
        let processor = ScrollFrameProcessor()
        let source = FakeFrameSource()
        processor.prepare(width: width, frameHeight: frameHeight)
        let prepared = expectation(description: "prepare")
        processor.onIdle = { prepared.fulfill() }
        wait(for: [prepared], timeout: 5)

        var lostFlags: [Bool] = []
        let allDone = expectation(description: "4 frames")
        allDone.assertForOverFulfill = false
        var remaining = 4
        processor.onSnapshot = { snapshot in
            lostFlags.append(snapshot.isLost)
            remaining -= 1
            if remaining == 0 { allDone.fulfill() }
        }
        // 第一帧正常，然后三帧「对不上」：和第一帧没有重叠（隔了整整一帧高）
        source.frames = [cgImage(pagePixels(top: 0), width: width, height: frameHeight)]
        for _ in 0..<3 { source.frames.append(cgImage(pagePixels(top: 9000 + Int.random(in: 0..<50)), width: width, height: frameHeight)) }
        for _ in 0..<4 { processor.processNext(from: source) }
        wait(for: [allDone], timeout: 10)
        XCTAssertEqual(lostFlags.count, 4)
        XCTAssertEqual(lostFlags.first, false, "第一帧正常")
        // 第 2、3 帧：连续对不上 1 次、2 次——不算丢；第 4 帧：3 次，算丢
        XCTAssertEqual(lostFlags.dropFirst().filter { !$0 }.count, 2, "前两帧对不上不算丢：\(lostFlags)")
        XCTAssertEqual(lostFlags.last, true, "连续第三帧对不上才算丢：\(lostFlags)")
    }
}
