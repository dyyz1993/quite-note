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
        // 拆成三步写：一行里连乘连加，Swift 6.3 的编译器「无法在合理时间内完成类型检查」（托管 macos-26 上实锤）
        let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
        return UInt8((r * 299 + g * 587 + b * 114) / 1000)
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

    // MARK: - 结果窗口（审查第 7 条：大图别整张交给界面去画）

    /// 成品可以到几千万像素，整张交给界面渲染要把几百 MB 的位图传给 GPU、还会超过纹理上限。
    /// 窗口里只显示缩到 400 万像素以内的一份，等比；本来就小的原样显示
    func testResultWindowDisplayThumbnailCapsPixelsAndKeepsAspectRatio() throws {
        XCTAssertNil(ScrollCaptureResultPanelController.displaySize(width: 2400, height: 1600, maxPixels: 4_000_000), "不到上限的不缩")
        let thumb = try XCTUnwrap(ScrollCaptureResultPanelController.displaySize(width: 2400, height: 20_000, maxPixels: 4_000_000))
        XCTAssertLessThanOrEqual(thumb.width * thumb.height, 4_000_000 + thumb.width + thumb.height, "缩完的总像素要落在上限附近（只差取整）")
        XCTAssertEqual(Double(thumb.width) / Double(thumb.height), 0.12, accuracy: 0.002, "等比")
        XCTAssertGreaterThan(thumb.width, 500, "别缩成一条线")
    }

    func testResultWindowDownsampleProducesTheRequestedSizeAndContent() throws {
        // 左半深、右半浅的一张 200×100
        let ctx = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 800,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        ctx.setFillColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1)
        ctx.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
        let source = ctx.makeImage()!
        let out = try XCTUnwrap(ScrollCaptureResultPanelController.downsample(source, to: (width: 50, height: 25)))
        XCTAssertEqual(out.width, 50)
        XCTAssertEqual(out.height, 25)
        let bytes = rgbaBytes(of: out)
        XCTAssertLessThan(gray(bytes, x: 5, y: 12, width: 50), 80, "左边还是深色")
        XCTAssertGreaterThan(gray(bytes, x: 45, y: 12, width: 50), 180, "右边还是浅色")
    }

    // MARK: - 页面中间一大块图经过选区底边（审查没提到、写测试时推演出来的）

    /// 带纹理的大图（照片都这样）：第 500~800 行，每一行、每个像素都不一样
    private func blockPage(textured: Bool) -> GrayImage {
        var pixels = [UInt8](repeating: 255, count: width * 1200)
        for y in 0..<1200 {
            for x in 0..<width {
                // 白底上每 30 行一条文字一样的细纹
                let text = ((y % 30) < 8 && (x * 7 + y * 3) % 11 < 5) ? 60 : 255
                let texture = UInt8(((x * 7919 + y * 104729) % 231) + 20)
                pixels[y * width + x] = (500..<800).contains(y) ? (textured ? texture : UInt8(30 + (y - 500) % 3)) : UInt8(text)
            }
        }
        return GrayImage(width: width, height: 1200, pixels: pixels)
    }

    private func push(_ stitcher: inout ScrollStitcher, _ frame: GrayImage) -> ScrollStitcher.Outcome {
        stitcher.push(gray: frame, colorBytes: rgba(frame))
    }

    /// 带纹理的大图经过底边：整段必须逐像素拼对，有没有吸底栏都一样。
    /// 以前「页面背景色」数的是整段的直方图众数——纹理的直方图是一把散开的梳子，众数只是碰巧多中两次的值，
    /// 有一对帧它落在 35，深色底栏是 30，差 5 < 阈值 6，底栏不算栏了；真偏移被底栏行扣掉四分之一错配，
    /// 输给了隔 43 行只差 2 个灰度的假偏移（这个纹理是伪周期的，正好戳中），长图少了 86 行
    func testTexturedBlockStitchesExactlyWithOrWithoutAFooter() {
        let page = blockPage(textured: true)
        for footer in [0, 40] {
            var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
            for top in stride(from: 0, through: 600, by: 40) {
                let frame = crop(page, top: top, height: frameHeight)
                _ = push(&stitcher, footer > 0 ? withFooter(frame, footer: footer) : frame)
            }
            guard let image = stitcher.makeImage() else { return XCTFail("没拼出图") }
            // 最后一帧可见内容是页面 [600, 800 − 底栏)
            XCTAssertNil(firstMismatch(image, page: page, firstRow: 0, lastRow: 800 - footer),
                         "带纹理的大图，底栏 \(footer)：长图必须是页面 [0, \(800 - footer)) 的连续内容")
        }
    }

    /// 一大块纯色（深色大图、整块色块）经过底边：里面没有可对的纹理，帧对不上是必然的（跟丢）；
    /// 但长图不许可拼坏——跟丢之前的那些帧拼出来的部分必须逐像素对，也不能被当成吸底栏裁掉。
    /// 以前「底栏从 0 长出来第一次量到就认」，这一块被当成底栏、吃掉 160 行
    func testSolidBlockGetsLostButNeverCorruptsTheImage() {
        let page = blockPage(textured: false)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        var lost = 0
        for top in stride(from: 0, through: 600, by: 40) {
            if case .lost = push(&stitcher, crop(page, top: top, height: frameHeight)) { lost += 1 }
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图") }
        XCTAssertGreaterThan(lost, 0, "纯色块里没有可对的纹理，本来就该跟丢")
        // 进块之前最后一帧对得上的是第 440 行那一帧（上面还有 60 行文字）：长图到 640
        XCTAssertEqual(stitcher.stitchedHeight, 640, "长图高度")
        XCTAssertNil(firstMismatch(image, page: page, firstRow: 0, lastRow: 640), "跟丢前拼出来的部分必须是页面 [0, 640) 的连续内容")
    }

    // MARK: - 底栏 / 吸顶栏的各种出现方式（本地推演出来的场景，逐条钉住）

    /// 橡皮筋回弹：内容整体往下挪 pull 行，上面露出来的是白色背景
    private func pulledDown(_ frame: GrayImage, rows pull: Int, value: UInt8 = 255) -> GrayImage {
        var f = frame
        for y in stride(from: frameHeight - 1, through: pull, by: -1) {
            for x in 0..<f.width { f.pixels[y * f.width + x] = f.pixels[(y - pull) * f.width + x] }
        }
        for y in 0..<pull { for x in 0..<f.width { f.pixels[y * f.width + x] = value } }
        return f
    }

    private func withHeader(_ frame: GrayImage, header: Int) -> GrayImage {
        var f = frame
        for y in 0..<header {
            for x in 0..<f.width { f.pixels[y * f.width + x] = 20 }
        }
        return f
    }

    /// 吸底栏不一定开场就在（往下滚才浮出来），也不一定矮。底栏第 `footerFrom` 帧才出现：
    /// 长图 = 页面 [起点, 最后一帧的顶 + 帧高 − 底栏)，一行不多不少
    private func assertFooterAppearingLater(step: Int, footer: Int, footerFrom: Int,
                                            file: StaticString = #filePath, line: UInt = #line) {
        let page = makePage(width: width, height: 900)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        let tops = Array(stride(from: 0, through: 180, by: step))
        for (i, top) in tops.enumerated() {
            let frame = crop(page, top: top, height: frameHeight)
            _ = push(&stitcher, i >= footerFrom ? withFooter(frame, footer: footer) : frame)
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图", file: file, line: line) }
        XCTAssertNil(firstMismatch(image, page: page, firstRow: 0, lastRow: tops.last! + frameHeight - footer),
                     "步长 \(step)、底栏 \(footer) 行、第 \(footerFrom) 帧才出现", file: file, line: line)
    }

    func testFooterAppearingLaterFastScroll() { assertFooterAppearingLater(step: 40, footer: 40, footerFrom: 1) }
    func testFooterAppearingLaterSlowScroll() { assertFooterAppearingLater(step: 3, footer: 40, footerFrom: 1) }
    /// 60 行高的底栏比「跳过新冒出来的栏」的封顶还高时，真偏移照样要对
    func testTallFooterAppearingLaterSlowScroll() { assertFooterAppearingLater(step: 3, footer: 60, footerFrom: 1) }
    func testFooterAppearingAfterNineFrames() { assertFooterAppearingLater(step: 3, footer: 40, footerFrom: 9) }

    /// 吸顶栏盖住页面最上面 header 行：长图 = 吸顶栏 + 页面 [header, 最后一帧的顶 + 帧高 − 底栏)。
    /// 吸顶栏占的正是被它盖住的那些页面行，所以总高还是「最后一帧的顶 + 帧高 − 底栏」
    private func assertHeaderAndFooter(_ tops: [Int], file: StaticString = #filePath, line: UInt = #line) {
        let page = makePage(width: width, height: 900)
        let header = 60, footer = 40
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        for top in tops {
            _ = push(&stitcher, withFooter(withHeader(crop(page, top: top, height: frameHeight), header: header), footer: footer))
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图", file: file, line: line) }
        // 吸顶栏那 60 行在长图的最上面，不算页面的行；页面的部分从第 60 行比起
        XCTAssertEqual(image.height, tops.last! + frameHeight - footer, "长图高度", file: file, line: line)
        let bytes = rgbaBytes(of: image)
        for y in 60..<image.height {
            for x in stride(from: 0, to: width, by: 2) {
                let got = gray(bytes, x: x, y: y, width: width), want = page.pixels[(tops.first! + y) * width + x]
                if abs(Int(got) - Int(want)) > 2 {
                    return XCTFail("第 \(y) 行第 \(x) 列：拼出来 \(got)，页面第 \(tops.first! + y) 行是 \(want)",
                                   file: file, line: line)
                }
            }
        }
    }

    func testHeaderAndFooterIrregularScrollWithBackAndForth() {
        assertHeaderAndFooter([0, 40, 80, 87, 110, 150, 110, 97, 137, 177, 195])
    }
    func testHeaderAndFooterSlowScroll() { assertHeaderAndFooter(Array(stride(from: 0, through: 120, by: 3))) }
    func testHeaderAndFooterIdleStartThenBackAndForth() { assertHeaderAndFooter([0, 0, 0, 30, 60, 90, 45, 75, 110, 140]) }

    /// 页面顶端的橡皮筋回弹：内容上方露出来的是一片背景，长图不许多出空白行，也不许重新开始
    func testRubberBandBounceAtTheTopAddsNoBlankRows() {
        let page = makePage(width: width, height: 900)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        var restarted = false
        for top in [0, 40, 80, 40, 0, -30, -60, -30, 0, 30] {
            // 负的顶 = 页面被往下拉：内容整体下移，上面露出来 30 / 60 行白色背景
            let frame = crop(page, top: max(0, top), height: frameHeight)
            if case .restarted = push(&stitcher, top >= 0 ? frame : pulledDown(frame, rows: -top)) { restarted = true }
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图") }
        XCTAssertFalse(restarted, "回弹不是滚到了起点上面")
        XCTAssertNil(firstMismatch(image, page: page, firstRow: 0, lastRow: 230), "回弹之后往下 30：长图是页面 [0, 230)")
    }
}

// MARK: - 帧处理器（审查第 2、13 条）

final class ScrollFrameProcessorTests: XCTestCase {

    /// 假的帧源：往里塞帧，处理器来取
    private final class FakeFrameSource: ScrollFrameSource {
        var frames: [CGImage] = []
        /// takeLatestFrame 被调了几次（包括没取到帧的）
        var takes = 0
        /// 真正交出去几帧
        var served = 0
        func takeLatestFrame() -> CGImage? {
            takes += 1
            guard !frames.isEmpty else { return nil }
            served += 1
            return frames.removeFirst()
        }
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
        processor.onIdle = {}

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

    /// 跟丢之后降频：对不上的时候每次都是全量搜，很贵，连着来会把处理队列打满（2026-12-24 云机实锤：
    /// 选区下面有动画，Dev 包一个核被吃满）。跟丢期间没到点之前不碰帧源——帧留在槽里；到点了照常取
    func testLostStitcherBacksOffBeforeTouchingTheFrameSource() {
        let processor = ScrollFrameProcessor()
        let source = FakeFrameSource()
        var clock: CFAbsoluteTime = 1000
        processor.now = { clock }
        processor.prepare(width: width, frameHeight: frameHeight)
        let prepared = expectation(description: "prepare")
        processor.onIdle = { prepared.fulfill() }
        wait(for: [prepared], timeout: 5)
        processor.onIdle = {}

        // 第一帧正常，再三帧对不上 → 跟丢
        let four = expectation(description: "4 frames")
        four.expectedFulfillmentCount = 4
        let fifth = expectation(description: "5th frame")
        var processed = 0
        // 一个回调从头数到底（中途换回调会漏数）
        processor.onSnapshot = { _ in
            processed += 1
            if processed <= 4 { four.fulfill() }
            if processed == 5 { fifth.fulfill() }
        }
        source.frames = [cgImage(pagePixels(top: 0), width: width, height: frameHeight)]
        for _ in 0..<3 { source.frames.append(cgImage(pagePixels(top: 9000 + Int.random(in: 0..<50)), width: width, height: frameHeight)) }
        for _ in 0..<4 { processor.processNext(from: source) }
        wait(for: [four], timeout: 10)
        XCTAssertEqual(source.takes, 4)

        // 没到点：处理器不取帧（同一个串行队列上排在它后面的一块跑完时再数，顺序是确定的）
        func servedAfterQueueDrains() -> Int {
            var served = 0
            let drained = expectation(description: "queue drained")
            processor.preview(maxHeight: 10) { _ in served = source.served; drained.fulfill() }
            wait(for: [drained], timeout: 5)
            return served
        }
        source.frames = [cgImage(pagePixels(top: 40), width: width, height: frameHeight)]
        processor.processNext(from: source)
        XCTAssertEqual(servedAfterQueueDrains(), 4, "跟丢期间没到点就去取帧了")

        // 到点了：照常取、照常处理，而且这一帧只交出来一次
        clock += 1
        processor.processNext(from: source)
        wait(for: [fifth], timeout: 10)
        XCTAssertEqual(servedAfterQueueDrains(), 5, "到点后第 5 帧应该恰好交出来一次")
    }
}
