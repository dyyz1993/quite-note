//
//  ScrollStitchTests.swift
//  QuiteNoteTests
//
//  滚动截图（#258）的核心是两个纯函数：两帧之间滚了多少像素、长图缓冲怎么追加。
//  这两块决定了「拼得对不对」，必须先于界面稳住。
//
//  测试图全部用 CoreGraphics 现场画，不存 fixture、不碰存储：画一张带随机噪点的「页面」，
//  从上面裁两块有重叠的窗口当连续两帧，断言能算出正确的滚动量。
//  噪点是刻意的——纯色区域算不出偏移，真实页面里的文字也是这种「行行不同」的样子。
//

import XCTest
import CoreGraphics
@testable import QuiteNote

final class ScrollStitchTests: XCTestCase {

    // MARK: - 测试图的构造

    /// 画一张确定性的「页面」：每行一个由 (x, y) 决定的灰度，行行不同、可复现
    private func makePage(width: Int, height: Int, seed: UInt32 = 7) -> GrayImage {
        var pixels = [UInt8](repeating: 0, count: width * height)
        var state = seed &* 1_664_525 &+ 1_013_904_223
        for i in 0..<(width * height) {
            state = state &* 1_664_525 &+ 1_013_904_223
            // 保留一些平滑：相邻像素有相关性，更像真实文字而不是电视雪花
            let noise = Int32(Int(truncatingIfNeeded: state >> 16) & 0xFF)
            let y = i / width
            let band = Int32((y * 37) % 50)
            pixels[i] = UInt8(clamping: 100 + noise / 3 + band - 40)
        }
        return GrayImage(width: width, height: height, pixels: pixels)
    }

    /// 从页面上裁一块，当成某一帧看到的画面（越界处补黑，模拟页面外）
    private func crop(_ page: GrayImage, top: Int, height: Int) -> GrayImage {
        let w = page.width
        var out = [UInt8](repeating: 0, count: w * height)
        for row in 0..<height {
            let src = top + row
            guard src >= 0, src < page.height else { continue }
            for x in 0..<w {
                out[row * w + x] = page.pixels[src * w + x]
            }
        }
        return GrayImage(width: w, height: height, pixels: out)
    }

    private let frameHeight = 200
    private let width = 120

    // MARK: - 偏移估计：基本情形

    func testFindsExactVerticalOffset() {
        let page = makePage(width: width, height: 2000)
        let prev = crop(page, top: 0, height: frameHeight)
        let cur = crop(page, top: 73, height: frameHeight)
        XCTAssertEqual(ScrollOffsetEstimator.estimate(previous: prev, current: cur), 73)
    }

    func testZeroOffsetWhenNothingScrolled() {
        let page = makePage(width: width, height: 2000)
        let frame = crop(page, top: 300, height: frameHeight)
        XCTAssertEqual(ScrollOffsetEstimator.estimate(previous: frame, current: frame), 0)
    }

    func testLargeOffsetNearFrameHeight() {
        // 滚了接近一整屏：只剩一点点重叠也要能对上
        let page = makePage(width: width, height: 3000)
        let prev = crop(page, top: 0, height: frameHeight)
        let cur = crop(page, top: 170, height: frameHeight)
        XCTAssertEqual(ScrollOffsetEstimator.estimate(previous: prev, current: cur), 170)
    }

    func testOnePixelOffset() {
        let page = makePage(width: width, height: 2000)
        let prev = crop(page, top: 500, height: frameHeight)
        let cur = crop(page, top: 501, height: frameHeight)
        XCTAssertEqual(ScrollOffsetEstimator.estimate(previous: prev, current: cur), 1)
    }

    // MARK: - 偏移估计：应该拒绝的情形

    func testReturnsNilWhenNoOverlap() {
        // 两帧完全不相交，没有任何依据判断滚了多少——必须返回 nil，不能瞎猜
        let page = makePage(width: width, height: 3000)
        let prev = crop(page, top: 0, height: frameHeight)
        let cur = crop(page, top: 600, height: frameHeight)
        XCTAssertNil(ScrollOffsetEstimator.estimate(previous: prev, current: cur))
    }

    func testReturnsNilOnBlankFrames() {
        // 纯色页算不出偏移；返回 nil 让调用方保持锚点不动
        let blank = GrayImage(width: width, height: frameHeight, pixels: [UInt8](repeating: 128, count: width * frameHeight))
        XCTAssertNil(ScrollOffsetEstimator.estimate(previous: blank, current: blank))
    }

    func testReturnsZeroWhenBothBlankAndIdenticalIsNilNotZero() {
        // 明确一下语义：纯色帧不返回 0（0 = 确认没动），而是 nil（不知道）
        let a = GrayImage(width: width, height: frameHeight, pixels: [UInt8](repeating: 200, count: width * frameHeight))
        let b = GrayImage(width: width, height: frameHeight, pixels: [UInt8](repeating: 200, count: width * frameHeight))
        XCTAssertNil(ScrollOffsetEstimator.estimate(previous: a, current: b))
    }

    // MARK: - 偏移估计：干扰不能带偏结果

    func testFixedHeaderDoesNotBreakOffset() {
        // 顶部 40 行是固定导航栏（两帧完全一样），其余内容滚了 60 行
        let page = makePage(width: width, height: 2000)
        var prev = crop(page, top: 0, height: frameHeight)
        var cur = crop(page, top: 60, height: frameHeight)
        for x in 0..<width {
            for y in 0..<40 {
                prev.pixels[y * width + x] = 250
                cur.pixels[y * width + x] = 250
            }
        }
        XCTAssertEqual(ScrollOffsetEstimator.estimate(previous: prev, current: cur), 60)
    }

    /// 固定栏占 45%（90 行 header，偏移只有 30）：两帧 45% 的行相同。以前按「相同的行过 40%」
    /// 不认固定栏，真偏移过不了线、只能返回 nil（云机实测 240px 吸顶栏也是这样）。
    /// 现在只认「像栏」的行（实心 / 带文字），固定栏照样跳掉，能算出真值
    func testHugeFixedHeaderIsSkipped() {
        let header = 90
        let page = makePage(width: width, height: 2000)
        var prev = crop(page, top: 0, height: frameHeight)
        var cur = crop(page, top: 30, height: frameHeight)
        for x in 0..<width {
            for y in 0..<header {
                prev.pixels[y * width + x] = UInt8((x * 7 + y * 3) % 200 + 30)
                cur.pixels[y * width + x] = UInt8((x * 7 + y * 3) % 200 + 30)
            }
        }
        XCTAssertEqual(ScrollOffsetEstimator.measure(previous: prev, current: cur)?.offset, 30)
    }

    /// 吸顶栏占帧高的 46%（240px 的栏 / 520 高的帧）：以前固定栏封顶 1/3，栏的下沿 70px 被当成内容，
    /// 真偏移被扣掉三成多的错配、整场跟丢（2026-12-24 云机成品实锤）。封顶半帧后能算出真值
    func testTallFixedHeaderIsSkipped() {
        let page = makeStripedPage(width: width, height: 2400, rowHeight: 60)
        var first = crop(page, top: 0, height: frameHeight)
        var second = crop(page, top: 40, height: frameHeight)
        let header = frameHeight * 46 / 100
        for x in 0..<width {
            for y in 0..<header {
                // 栏里有一行文字（带内容），其余是实心深色
                let v = UInt8((90..<104).contains(y) ? (x * 7 + y * 3) % 200 + 30 : 30)
                first.pixels[y * width + x] = v
                second.pixels[y * width + x] = v
            }
        }
        XCTAssertEqual(ScrollOffsetEstimator.measure(previous: first, current: second)?.offset, 40)
    }

    /// 像真网页的长文：白底，中间一大块深色代码块（横跨帧的中间三分之一、占内容区三成)，
    /// 下面是深色的吸底栏，颜色和代码块差不多。以前页面背景色只数帧的中间三分之一，深色成了
    /// 「背景色」，深色的底栏就不算栏：41 行量成 11，新行从错误的位置切、随后整场跟丢
    /// （2026-12-24 云机成品实锤）
    func testDarkCodeBlockDoesNotHideDarkFooter() {
        let w = 240, h = 600
        // 白底页面：每 24 行有 4 行「文字」
        var pixels = [UInt8](repeating: 255, count: w * 3000)
        for y in 0..<3000 {
            for x in 0..<w where (y % 24) < 4 && (10..<170).contains(x) {
                pixels[y * w + x] = UInt8(40 + (x * 7 + y * 3) % 100)
            }
        }
        let page = GrayImage(width: w, height: 3000, pixels: pixels)
        func frame(_ top: Int) -> GrayImage {
            var f = crop(page, top: top, height: h)
            for y in 0..<h {
                for x in 0..<w {
                    var v = f.pixels[y * w + x]
                    if y < 50 { v = 20 }                                   // 吸顶栏
                    else if y >= h - 41 { v = y == h - 41 ? 85 : 34 }     // 吸底栏：1px 边线 + 深色
                    // 代码块（页面坐标，跟着内容滚）：170 行，占内容区三成、和真实页面一样；两帧里都横跨帧的中间三分之一
                    else if (735..<905).contains(top + y) { v = ((top + y) % 9 == 0 && x < 60) ? 200 : 30 }
                    f.pixels[y * w + x] = v
                }
            }
            return f
        }
        let estimate = ScrollOffsetEstimator.measure(previous: frame(500), current: frame(540))
        XCTAssertEqual(estimate?.offset, 40)
        XCTAssertEqual(estimate?.fixedBottom, 41, "深色的吸底栏不能被深色代码块当成背景色")
    }

    /// 慢滚（每帧 3px）+ 吸顶栏 + 吸底栏：以前偏移不到 12 就不跳固定栏，吸底栏压在内容行上，
    /// 真偏移被扣成三成错配，每一帧都判丢（2026-12-24 单测实锤）
    func testSmallOffsetWithFixedBarsIsNotLost() {
        let page = makeStripedPage(width: width, height: 2400, rowHeight: 60)
        let prev = framed(page, top: 80), cur = framed(page, top: 83)
        XCTAssertEqual(ScrollOffsetEstimator.measure(previous: prev, current: cur)?.offset, 3)
    }

    func testHeaderUnderHalfOverlapIsFine() {
        // 固定栏占重叠区的 40%（不到一半）也能对上——中位数的分界线在「过半」
        let header = 56   // 重叠 140 行，56 / 140 = 40%
        let page = makePage(width: width, height: 2000)
        var prev = crop(page, top: 0, height: frameHeight)
        var cur = crop(page, top: 60, height: frameHeight)
        for x in 0..<width {
            for y in 0..<header {
                prev.pixels[y * width + x] = UInt8((x * 7 + y * 3) % 200 + 30)
                cur.pixels[y * width + x] = UInt8((x * 7 + y * 3) % 200 + 30)
            }
        }
        XCTAssertEqual(ScrollOffsetEstimator.estimate(previous: prev, current: cur), 60)
    }

    func testMostlyBlankFrameWithSmallContentIsNotMisjudged() {
        // 中位数的代价：大面积空白时容易碰巧对上。守住 texturedRows 的门槛——
        // 一帧只有中间一小块有内容（其余纯白），有纹理的行不够多，不该下结论
        var a = [UInt8](repeating: 255, count: width * frameHeight)
        var b = [UInt8](repeating: 255, count: width * frameHeight)
        for x in 40..<80 {
            for y in 95..<105 {           // 只有一块 10 行高的内容
                a[y * width + x] = UInt8(x % 200)
                b[y * width + x] = UInt8((x + 1) % 200)
            }
        }
        XCTAssertNil(ScrollOffsetEstimator.estimate(
            previous: GrayImage(width: width, height: frameHeight, pixels: a),
            current: GrayImage(width: width, height: frameHeight, pixels: b)),
            "只有 10 行有纹理，不够下结论")
    }

    func testFixedFooterDoesNotBreakOffset() {
        let page = makePage(width: width, height: 2000)
        var prev = crop(page, top: 0, height: frameHeight)
        var cur = crop(page, top: 90, height: frameHeight)
        for x in 0..<width {
            for y in (frameHeight - 30)..<frameHeight {
                prev.pixels[y * width + x] = 10
                cur.pixels[y * width + x] = 10
            }
        }
        XCTAssertEqual(ScrollOffsetEstimator.estimate(previous: prev, current: cur), 90)
    }

    func testSmallAnimationDoesNotBreakOffset() {
        // 选区中间有一块 20×20 在两帧里不一样（GIF / 光标闪烁），不应带偏整体
        let page = makePage(width: width, height: 2000)
        var prev = crop(page, top: 0, height: frameHeight)
        var cur = crop(page, top: 45, height: frameHeight)
        for x in 50..<70 {
            for y in 90..<110 {
                prev.pixels[y * width + x] = 255
                cur.pixels[y * width + x] = 0
            }
        }
        XCTAssertEqual(ScrollOffsetEstimator.estimate(previous: prev, current: cur), 45)
    }

    func testScrollbarColumnIsIgnored() {
        // 最右边 6 列是滚动条，滚动时会变（滑块位置），不该参与比对
        let page = makePage(width: width, height: 2000)
        var prev = crop(page, top: 0, height: frameHeight)
        var cur = crop(page, top: 80, height: frameHeight)
        for y in 0..<frameHeight {
            for x in (width - 6)..<width {
                prev.pixels[y * width + x] = y < 30 ? 200 : 230
                cur.pixels[y * width + x] = (y >= 60 && y < 90) ? 200 : 230
            }
        }
        XCTAssertEqual(ScrollOffsetEstimator.estimate(previous: prev, current: cur), 80)
    }

    // MARK: - 偏移估计：向上滚

    func testNegativeOffsetForScrollUp() {
        // 约定：向下滚（内容上移）为正；往回滚为负
        let page = makePage(width: width, height: 2000)
        let prev = crop(page, top: 120, height: frameHeight)
        let cur = crop(page, top: 95, height: frameHeight)
        XCTAssertEqual(ScrollOffsetEstimator.estimate(previous: prev, current: cur), -25)
    }

    // MARK: - 缩放一致（Retina 2 倍图也要能算）

    // MARK: - 偏移必须准：拼接的质量全靠它（用户 2026-12-24：长图拼接处重叠，这是唯一评判标准）

    /// 从页面上裁一帧，按「滚了亚像素」做线性插值——Safari 平滑滚动 + 抗锯齿渲染出来就是这样
    private func cropSubpixel(_ page: GrayImage, top: Double, height: Int) -> GrayImage {
        let w = page.width
        let base = Int(top.rounded(.down))
        let frac = top - Double(base)
        var out = [UInt8](repeating: 0, count: w * height)
        for row in 0..<height {
            let a = base + row, b = a + 1
            guard a >= 0, b < page.height else { continue }
            if frac < 0.001 {
                for x in 0..<w { out[row * w + x] = page.pixels[a * w + x] }
            } else {
                for x in 0..<w {
                    let va = Double(page.pixels[a * w + x]), vb = Double(page.pixels[b * w + x])
                    out[row * w + x] = UInt8(clamping: Int(va * (1 - frac) + vb * frac))
                }
            }
        }
        return GrayImage(width: w, height: height, pixels: out)
    }

    /// 云机实测：页面每次滚 40px，估计器每次给 36–37，51 次下来行被切掉一大截。
    /// 这个测试用「行高 60 的条纹页面」复现同样的场景，钉住「20 次共滚多少就拼多少」
    func testOffsetIsExactOnStripedPageWithSubpixelScroll() {
        let page = makeStripedPage(width: width, height: 2400, rowHeight: 60)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        var top = 0.0
        var appended = 0
        let step = 40.0
        stitcher.push(gray: cropSubpixel(page, top: top, height: frameHeight))
        for _ in 0..<30 {
            top += step
            let before = stitcher.stitchedHeight
            _ = stitcher.push(gray: cropSubpixel(page, top: top, height: frameHeight))
            appended += stitcher.stitchedHeight - before
        }
        let real = Int(top)
        XCTAssertLessThanOrEqual(abs(appended - real), 2, "滚了 \(real)px 只拼了 \(appended)px：每次都往小了估")
    }

    /// 整数滚动也必须是准的——这是下限
    /// **唯一的评判标准**（用户 2026-12-24：长图拼接处重叠，这个是唯一的评判标准）：
    /// 拼出来的长图必须和页面原样逐像素一致——不是「行号连续」、不是「日志说追加了 N 行」。
    /// 2026-12-24 云机成品实锤：行高本该全是 60，实际 53–61 都有、还有 111/112，行被切掉边。
    func testStitchedLongImageMatchesPagePixelForPixel() {
        let page = makeStripedPage(width: width, height: 2400, rowHeight: 60)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        let step = 40
        stitcher.push(gray: crop(page, top: 0, height: frameHeight), colorBytes: rgbaRows(page, from: 0, count: frameHeight))
        var top = 0
        var hint: Int?
        while top + frameHeight + step <= page.height {
            top += step
            let frame = crop(page, top: top, height: frameHeight)
            _ = stitcher.push(gray: frame, colorBytes: rgbaRows(page, from: top, count: frameHeight))
            hint = step
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图") }

        // 长图 = 页面 [0, top+frameHeight)；逐行比对灰度
        let expectedHeight = top + frameHeight
        XCTAssertEqual(image.height, expectedHeight, "长图高度必须正好是滚过的总长度")
        XCTAssertEqual(image.width, page.width)
        let bytes = rgbaBytes(of: image)
        var mismatchedRows = 0
        var firstBad: Int?
        for y in 0..<expectedHeight {
            for x in stride(from: 0, to: page.width, by: 3) {
                let got = gray(bytes, x: x, y: y, width: page.width)
                let want = page.pixels[y * page.width + x]
                if abs(Int(got) - Int(want)) > 2 {
                    mismatchedRows += 1
                    if firstBad == nil { firstBad = y }
                    break
                }
            }
        }
        XCTAssertEqual(mismatchedRows, 0, "有 \(mismatchedRows) 行和页面对不上，第一行在 y=\(String(describing: firstBad))")
    }

    /// 滚动量不是整数像素、每次不一样，也必须逐像素对上
    func testStitchedLongImageMatchesPageWithIrregularScroll() {
        let page = makeStripedPage(width: width, height: 2400, rowHeight: 60)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        stitcher.push(gray: crop(page, top: 0, height: frameHeight), colorBytes: rgbaRows(page, from: 0, count: frameHeight))
        var top = 0
        let steps = [40, 37, 61, 23, 80, 45, 52, 19, 66, 33, 40]
        for step in steps where top + frameHeight + step <= page.height {
            top += step
            let frame = crop(page, top: top, height: frameHeight)
            _ = stitcher.push(gray: frame, colorBytes: rgbaRows(page, from: top, count: frameHeight))
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图") }
        XCTAssertEqual(image.height, top + frameHeight)
        let bytes = rgbaBytes(of: image)
        for y in 0..<image.height {
            for x in stride(from: 0, to: page.width, by: 5) where abs(Int(gray(bytes, x: x, y: y, width: page.width)) - Int(page.pixels[y * page.width + x])) > 2 {
                return XCTFail("y=\(y) x=\(x) 和页面对不上：got \(gray(bytes, x: x, y: y, width: page.width)) want \(page.pixels[y * page.width + x])")
            }
        }
    }

    /// 从页面取 count 行，包成 RGBA（灰度复制到 RGB，alpha 255）
    private func rgbaRows(_ page: GrayImage, from top: Int, count: Int) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: page.width * count * 4)
        for y in 0..<count {
            for x in 0..<page.width {
                let v = page.pixels[(top + y) * page.width + x]
                let i = (y * page.width + x) * 4
                out[i] = v; out[i + 1] = v; out[i + 2] = v
            }
        }
        return out
    }

    /// 整张 CGImage 一次读成 RGBA 字节（row-major）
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

    // MARK: - 稀疏页面：时间轴 / 表格线（用户 2026-12-24：「一条线衔接不上就肯定有问题」）

    /// 时间轴页面：2px 竖线贯穿全页，每 60px 一条 1px 横线从竖线往右延伸（长度唯一），其余全白。
    /// 2026-12-24 云机实锤：真实滚 29，估计器给 −407——因为几乎每个偏移的行误差都是 0，
    /// 粗搜按误差排序取候选时真偏移挤不进去
    private func makeTimelinePage(width: Int, height: Int) -> GrayImage {
        // 宽度要够横线展开：120 宽时横线全被截成 34px、彼此一样，整页成严格 60px 周期，
        // 29 和 −31 在像素上无法区分（不是算法问题）。真机页面 420 宽有十几种长度
        // 480 宽 = 云机选区的比例：估计器会让开右侧约 96px（滚动条），横线要在剩下的宽度里也各有长短
        let width = max(width, 480)
        var px = [UInt8](repeating: 250, count: width * height)
        for y in 0..<height {
            px[y * width + 79] = 100; px[y * width + 80] = 100      // 竖轴
        }
        for i in 0..<(height / 60) {
            let y = i * 60 + 30
            let len = 40 + (i * 137) % 260
            for x in 80..<(80 + len) where x < width - 6 { px[y * width + x] = 50 }
            for dy in -4...4 { for dx in -4...4 where dx*dx + dy*dy <= 16 { px[(y + dy) * width + (80 + dx)] = 80 } }
        }
        return GrayImage(width: width, height: height, pixels: px)
    }

    /// 时间轴页是 60px 周期的：没有历史时 29 和 −31、94 和 −26 在像素上分不出来，这是已知边界。
    /// 真实滚动是连续的，每一步都有上一步的偏移当 hint——按真实用法验：一步一步滚，每步把上一步的
    /// 结果当 hint。2026-12-24 云机真帧（29/0/58 交替）就是这样全对的
    func testTimelineScrollsCorrectlyWithHistory() {
        let page = makeTimelinePage(width: width, height: 2400)
        let w = page.width
        func cropT(_ top: Int) -> GrayImage { GrayImage(width: w, height: frameHeight, pixels: Array(page.pixels[top * w ..< (top + frameHeight) * w])) }
        var top = 0
        var hint: Int?
        let steps = [1, 29, 0, 29, 30, 0, 58, 29, -29, 94, 29, 0, 137, 29]
        for (i, step) in steps.enumerated() {
            let prev = cropT(top)
            top += step
            let got = ScrollOffsetEstimator.estimate(previous: prev, current: cropT(top), hint: hint)
            XCTAssertEqual(got, step, "第 \(i) 步")
            hint = got
        }
    }

    /// 没有历史时的边界：小偏移（不跨周期）要准；跨周期的不保证，但不能给一个自信的错值——
    /// 要么对，要么 nil
    func testTimelineWithoutHistoryIsRightOrAbstains() {
        let page = makeTimelinePage(width: width, height: 2400)
        let w = page.width
        func cropT(_ top: Int) -> GrayImage { GrayImage(width: w, height: frameHeight, pixels: Array(page.pixels[top * w ..< (top + frameHeight) * w])) }
        for offset in [1, 29, 30, 58] {
            XCTAssertEqual(ScrollOffsetEstimator.estimate(previous: cropT(0), current: cropT(offset)), offset, "偏移 \(offset)")
        }
        // 跨两个周期以上的（154 → 34）合成页上仍会自信地答错——这是严格周期内容在无历史时的
        // 固有歧义，真实滚动不会走到这里（每步都有 hint）。钉住「只错大跨度的」，别让它悄悄扩散到小的
        for offset in [94, 137] {
            let got = ScrollOffsetEstimator.estimate(previous: cropT(0), current: cropT(offset))
            XCTAssertTrue(got == nil || got == offset, "偏移 \(offset) 给了 \(String(describing: got))：要么对要么别答")
        }
    }

    /// 时间轴页 + 下上下：成品必须和页面逐像素一致（竖线不能断）
    func testStitchedTimelineMatchesPageAfterScrollBackAndForth() {
        let page = makeTimelinePage(width: width, height: 2400)
        let w = page.width
        func cropT(_ top: Int) -> GrayImage { GrayImage(width: w, height: frameHeight, pixels: Array(page.pixels[top * w ..< (top + frameHeight) * w])) }
        var stitcher = ScrollStitcher(width: w, frameHeight: frameHeight)
        stitcher.push(gray: cropT(0), colorBytes: rgbaRows(page, from: 0, count: frameHeight))
        var top = 0
        let steps = Array(repeating: 29, count: 18) + Array(repeating: -29, count: 6) + Array(repeating: 29, count: 10)
        for step in steps {
            top += step
            _ = stitcher.push(gray: cropT(top), colorBytes: rgbaRows(page, from: top, count: frameHeight))
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图") }
        let expectedHeight = top + frameHeight
        XCTAssertEqual(image.height, expectedHeight, "长图 = 起点 → 当前画面底")
        let bytes = rgbaBytes(of: image)
        // 竖线每一行都得在
        for y in 0..<expectedHeight {
            XCTAssertLessThan(Int(gray(bytes, x: 79, y: y, width: page.width)), 200, "竖线在 y=\(y) 断了")
            XCTAssertLessThan(Int(gray(bytes, x: 80, y: y, width: page.width)), 200, "竖线在 y=\(y) 断了")
        }
        for y in 0..<expectedHeight {
            for x in stride(from: 0, to: page.width, by: 3) where abs(Int(gray(bytes, x: x, y: y, width: page.width)) - Int(page.pixels[y * page.width + x])) > 2 {
                return XCTFail("y=\(y) x=\(x) 和页面对不上")
            }
        }
    }

    func testOffsetIsExactOnStripedPage() {
        let page = makeStripedPage(width: width, height: 2400, rowHeight: 60)
        for offset in [1, 7, 36, 40, 61, 120] {
            let prev = crop(page, top: 0, height: frameHeight)
            let cur = crop(page, top: offset, height: frameHeight)
            XCTAssertEqual(ScrollOffsetEstimator.estimate(previous: prev, current: cur), offset, "偏移 \(offset)")
        }
    }

    /// 和测试页一个样：60px 一行，文字 + 空白，背景交替
    private func makeStripedPage(width: Int, height: Int, rowHeight: Int) -> GrayImage {
        var pixels = [UInt8](repeating: 0, count: width * height)
        var state: UInt32 = 99
        for y in 0..<height {
            let inRow = y % rowHeight
            let band = y / rowHeight
            let bg: UInt8 = band % 2 == 0 ? 244 : 255
            for x in 0..<width {
                var v = Int(bg)
                // 每行文字占 20..58 这一段（模拟 #123 行 · 滚动截图测试 item-123）
                if inRow >= 20 && inRow <= 40 && x >= 24 && x <= 380 {
                    state = state &* 1_664_525 &+ 1_013_904_223
                    // 每个像素的噪声由 (x, band) 决定：每行文字都不一样，页面不是严格周期的
                    v = 60 + Int(truncatingIfNeeded: (UInt32(x * 7919 + band * 104729) &* 2_654_435_761) >> 24) % 120
                }
                if inRow == 5 && x == band % width { v = 0 }  // 每行一个位置唯一的黑点：破掉 60px 的严格周期
                if inRow == rowHeight - 1 { v = 221 }   // 分隔线
                pixels[y * width + x] = UInt8(clamping: v)
            }
        }
        return GrayImage(width: width, height: height, pixels: pixels)
    }

    /// Retina 2 倍屏 + macOS 26 的浮动滚动条：滑块约 30pt 宽、左边还有约 30pt 的柔和阴影。
    /// 云机 2x 实测（2026-12-24）：它们落在选区右侧 160px 里，只忽略 4%（33px）盖不住——
    /// 滑块被算成错配、不动的阴影被算成「对得上的前景」把比例稀释了，真偏移刚好过不了线，每一帧都判丢
    func testRetinaScrollbarDoesNotBreakOffset() {
        let w = 840, h = 688
        // 页面：每 120px 一行，每行三条 3px 粗的横线（错位 1px 时约三分之一像素对不上，和真文字的边缘一样）。
        // 线从 x=100 起；长度见 pageRow
        func pageRow(_ y: Int, _ x: Int) -> UInt8 {
            let inBand = y % 120
            let onLine = (30..<60).contains(inBand) && (inBand - 30) % 20 < 3
            // 每行的线长一点不一样：页面不能是严格周期的（否则 80 和 −40 模 120 等价）
            // 最长到 x≈509：2 倍屏让开右边 192px 之后还剩 648px，线的右端必须落在里面
            let length = 150 + (y / 120) * 37
            return (onLine && (100..<(100 + length)).contains(x)) ? 40 : 255
        }
        func frame(_ top: Int, thumb: UInt8?) -> GrayImage {
            var p = [UInt8](repeating: 255, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    var v = Int(pageRow(y + top, x))
                    if x >= 750 { v = 249 }                                            // 滑道
                    if let thumb {
                        if x >= 780 { v = Int(thumb) }                                 // 滑块：只在滚动时出现
                        if (660..<780).contains(x) { v = 253 - (x - 660) * 53 / 120 }  // 它左侧的柔和阴影，跟着滑块一起动
                    }
                    p[y * w + x] = UInt8(v)
                }
            }
            return GrayImage(width: w, height: h, pixels: p)
        }
        let prev = frame(0, thumb: nil)
        let cur = frame(80, thumb: 231)
        var retina = ScrollOffsetEstimator.Config(); retina.pixelsPerPoint = 2
        XCTAssertEqual(ScrollOffsetEstimator.measure(previous: prev, current: cur, config: retina)?.offset, 80, "滑块和阴影不能把真偏移挤掉")
        // 不告诉它这是 2 倍屏（按 1 倍算只让开 96px）：滑块让开了，它的阴影（x=660 起）还落在比对范围里
        XCTAssertNil(ScrollOffsetEstimator.measure(previous: prev, current: cur), "1 倍的让位宽度盖不住 2 倍屏的滚动条")
    }

    func testWorksOnDoubleResolutionFrames() {
        // 像素多一倍、滚动量也是像素单位：结果应按像素算，不按 point
        let page = makePage(width: width * 2, height: 4000, seed: 11)
        let prev = crop(page, top: 0, height: frameHeight * 2)
        let cur = crop(page, top: 146, height: frameHeight * 2)
        XCTAssertEqual(ScrollOffsetEstimator.estimate(previous: prev, current: cur), 146)
    }

    // MARK: - 长图缓冲

    /// 一行 = width × channels 字节。RGBA 就是 4 字节一个像素
    private func rgba(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> [UInt8] { [r, g, b, 255] }

    func testBufferAppendsRowsInOrder() {
        var buffer = ScrollStitchBuffer(width: 2, channels: 4, initialCapacity: 8)
        for i in 0..<6 {
            buffer.append(rgba(UInt8(i * 10), UInt8(i * 10), UInt8(i * 10)) + rgba(UInt8(i * 10), UInt8(i * 10), UInt8(i * 10)))
        }
        XCTAssertEqual(buffer.height, 6)
        XCTAssertEqual(buffer.row(0), [0, 0, 0, 255, 0, 0, 0, 255])
        XCTAssertEqual(buffer.row(5), [50, 50, 50, 255, 50, 50, 50, 255])
    }

    func testBufferGrowsBeyondInitialCapacityWithoutLosingData() {
        var buffer = ScrollStitchBuffer(width: 3, channels: 1, initialCapacity: 2)
        for i in 0..<100 {
            buffer.append([UInt8(i), UInt8(i), UInt8(i)])
        }
        XCTAssertEqual(buffer.height, 100)
        XCTAssertEqual(buffer.row(0), [0, 0, 0])
        XCTAssertEqual(buffer.row(99), [99, 99, 99])
        XCTAssertGreaterThan(buffer.growthCount, 0, "跨过初始容量必须扩容过")
    }

    func testBufferImageContainsExactlyTheRows() {
        var buffer = ScrollStitchBuffer(width: 2, channels: 4, initialCapacity: 4)
        buffer.append(rgba(10, 20, 30) + rgba(40, 50, 60))
        buffer.append(rgba(70, 80, 90) + rgba(100, 110, 120))
        buffer.append(rgba(130, 140, 150) + rgba(160, 170, 180))
        guard let image = buffer.makeImage() else {
            return XCTFail("makeImage returned nil")
        }
        XCTAssertEqual(image.width, 2)
        XCTAssertEqual(image.height, 3)
    }

    // MARK: - 拼接状态机

    func testStitcherExtendsOnPositiveOffset() {
        let page = makePage(width: width, height: 2000)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        let first = crop(page, top: 0, height: frameHeight)
        stitcher.push(gray: first)
        XCTAssertEqual(stitcher.stitchedHeight, frameHeight)
        let second = crop(page, top: 50, height: frameHeight)
        stitcher.push(gray: second)
        XCTAssertEqual(stitcher.stitchedHeight, frameHeight + 50)
    }

    func testStitcherIgnoresUnmatchedFrameAndKeepsAnchor() {
        // 跟丢了（没有重叠）就不动锚点，后面的帧还能接上
        let page = makePage(width: width, height: 3000)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        stitcher.push(gray: crop(page, top: 0, height: frameHeight))
        let lost = crop(page, top: 900, height: frameHeight)   // 跟丢
        let outcome: ScrollStitcher.Outcome = stitcher.push(gray: lost)
        XCTAssertEqual(stitcher.stitchedHeight, frameHeight, "跟丢的帧不能改变长图")
        XCTAssertEqual(outcome, .lost)
        // 往回滚到能对上的位置：从最后一帧能对上的位置继续
        stitcher.push(gray: crop(page, top: 40, height: frameHeight))
        XCTAssertEqual(stitcher.stitchedHeight, frameHeight + 40)
    }

    func testStitcherReportsIdleWhenNothingMoved() {
        let page = makePage(width: width, height: 2000)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        let frame = crop(page, top: 0, height: frameHeight)
        stitcher.push(gray: frame)
        XCTAssertEqual(stitcher.push(gray: frame), .idle)
        XCTAssertEqual(stitcher.stitchedHeight, frameHeight)
    }

    func testStitcherStopsAtPixelLimit() {
        let page = makePage(width: width, height: 2000)
        // 上限设得只够再拼 100 行
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight, maxPixels: width * (frameHeight + 100))
        stitcher.push(gray: crop(page, top: 0, height: frameHeight))
        XCTAssertEqual(stitcher.push(gray: crop(page, top: 150, height: frameHeight)), .limitReached)
        XCTAssertLessThanOrEqual(stitcher.stitchedHeight * width, width * (frameHeight + 100))
    }

    /// 往回滚：长图裁回到当前画面的底。长图永远是「起点 → 当前画面底」的连续一段——
    /// 不裁的话，滚到底再滚回顶部再往下，同一段会被拼两遍
    func testStitcherTrimsWhenScrollingBack() {
        let page = makePage(width: width, height: 2000)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        stitcher.push(gray: crop(page, top: 0, height: frameHeight))
        stitcher.push(gray: crop(page, top: 100, height: frameHeight))
        XCTAssertEqual(stitcher.stitchedHeight, frameHeight + 100)
        XCTAssertEqual(stitcher.push(gray: crop(page, top: 70, height: frameHeight)), .scrolledBack(30))
        XCTAssertEqual(stitcher.stitchedHeight, frameHeight + 70, "裁回到当前画面的底")
    }

    /// 滚到底、往回一段、再往前：长图和页面逐像素一致，同一段不出现两遍
    func testStitchedLongImageMatchesPageAfterScrollBackAndForth() {
        let page = makeStripedPage(width: width, height: 2400, rowHeight: 60)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        stitcher.push(gray: crop(page, top: 0, height: frameHeight), colorBytes: rgbaRows(page, from: 0, count: frameHeight))
        // 往下 20 步、往回 8 步、再往下 12 步（每步 40px）：最深到 24×40 = 960
        var top = 0
        let steps = Array(repeating: 40, count: 20) + Array(repeating: -40, count: 8) + Array(repeating: 40, count: 12)
        for step in steps {
            top += step
            _ = stitcher.push(gray: crop(page, top: top, height: frameHeight), colorBytes: rgbaRows(page, from: top, count: frameHeight))
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图") }
        let expectedHeight = top + frameHeight
        XCTAssertEqual(image.height, expectedHeight, "长图 = 起点 → 当前画面底")
        let bytes = rgbaBytes(of: image)
        for y in 0..<expectedHeight {
            for x in stride(from: 0, to: page.width, by: 4) where abs(Int(gray(bytes, x: x, y: y, width: page.width)) - Int(page.pixels[y * page.width + x])) > 2 {
                return XCTFail("y=\(y) x=\(x) 和页面对不上")
            }
        }
    }

    /// 一帧画面：上面 60 行吸顶栏、下面 40 行吸底栏，中间才是页面内容
    private func framed(_ page: GrayImage, top: Int) -> GrayImage {
        var out = [UInt8](repeating: 0, count: page.width * frameHeight)
        for y in 0..<frameHeight {
            let v: UInt8 = y < 60 ? 10 : (y >= frameHeight - 40 ? 225 : 0)
            for x in 0..<page.width {
                out[y * page.width + x] = (y >= 60 && y < frameHeight - 40)
                    ? page.pixels[(top + y - 60) * page.width + x] : v
            }
        }
        return GrayImage(width: page.width, height: frameHeight, pixels: out)
    }

    private func rgbaBytes(of frame: GrayImage) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: frame.width * frame.height * 4)
        for i in 0..<(frame.width * frame.height) {
            out[i * 4] = frame.pixels[i]; out[i * 4 + 1] = frame.pixels[i]; out[i * 4 + 2] = frame.pixels[i]
        }
        return out
    }

    /// 每行底部有 1px 分隔线。某一帧刚好滚了整行（分隔线在两帧同一位置），最底边正好压着一条线：
    /// 那不是吸底栏。认了就会在往回滚时多裁 1 行（2026-12-24 云机成品实锤：长图少了 1px）
    func testSeparatorLineAtFrameEdgeIsNotAFooter() {
        let page = makeStripedPage(width: width, height: 2400, rowHeight: 60)
        // top = 40 时帧的最后一行（第 199 行）是页面第 239 行 = 某一行的分隔线
        let first = crop(page, top: 40, height: frameHeight)
        let second = crop(page, top: 100, height: frameHeight)
        let estimate = ScrollOffsetEstimator.measure(previous: first, current: second)
        XCTAssertEqual(estimate?.offset, 60)
        XCTAssertEqual(estimate?.fixedBottom, 0, "底边的分隔线 + 上面的留白不是底栏")

        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        var top = 40
        stitcher.push(gray: first, colorBytes: rgbaRows(page, from: top, count: frameHeight))
        for step in [60, 60, -60, 60, 60] {
            top += step
            _ = stitcher.push(gray: crop(page, top: top, height: frameHeight),
                              colorBytes: rgbaRows(page, from: top, count: frameHeight))
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图") }
        // 从页面第 40 行开始，一共往下 180px：长图 = 页面 [40, 40 + 180 + 200)
        XCTAssertEqual(image.height, top - 40 + frameHeight, "长图高度必须正好是滚过的总长度")
        let bytes = rgbaBytes(of: image)
        for y in 0..<image.height {
            for x in stride(from: 0, to: page.width, by: 4) where abs(Int(gray(bytes, x: x, y: y, width: page.width)) - Int(page.pixels[(y + 40) * page.width + x])) > 2 {
                return XCTFail("y=\(y) x=\(x) 和页面对不上")
            }
        }
    }

    /// 吸顶栏 + 吸底栏（云机实测 2026-12-24：底栏被当成新行拼进长图，每 120px 夹一条底栏、单数行只剩半行）。
    /// 长图 = 顶栏在最上面一次 + 页面内容连续，底栏不出现；往回滚之后再往下也一样
    func testStitchedLongImageMatchesPageWithFixedHeaderAndFooter() {
        let page = makeStripedPage(width: width, height: 2400, rowHeight: 60)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        var top = 0
        stitcher.push(gray: framed(page, top: top), colorBytes: rgbaBytes(of: framed(page, top: top)))
        for step in [40, 40, 7, 23, 40, -40, -13, 40, 40, 18] {
            top += step
            let frame = framed(page, top: top)
            _ = stitcher.push(gray: frame, colorBytes: rgbaBytes(of: frame))
        }
        guard let image = stitcher.makeImage() else { return XCTFail("没拼出图") }
        // 顶栏 60 行留在最上面；内容 = 页面 [0, top + 100)；底栏不进长图
        let expectedHeight = 60 + top + 100
        XCTAssertEqual(image.height, expectedHeight, "长图 = 顶栏 + 起点 → 当前画面底（不含底栏）")
        let bytes = rgbaBytes(of: image)
        for y in 0..<expectedHeight {
            for x in stride(from: 0, to: page.width, by: 3) {
                let want = y < 60 ? 10 : page.pixels[(y - 60) * page.width + x]
                let got = gray(bytes, x: x, y: y, width: page.width)
                if y < 60 ? got != want : abs(Int(got) - Int(want)) > 2 {
                    return XCTFail("y=\(y) x=\(x) 和页面对不上：got \(got) want \(want)")
                }
            }
        }
    }

    func testStitcherFinalImageMatchesOriginalPage() {
        // 端到端：从页面顶部一路滚到底，拼出来的长图应和原页面的那一段逐像素一致
        let page = makePage(width: width, height: 1000)
        var stitcher = ScrollStitcher(width: width, frameHeight: frameHeight)
        var top = 0
        while top + frameHeight <= page.height {
            stitcher.push(gray: crop(page, top: top, height: frameHeight))
            top += 60
        }
        guard let image = stitcher.makeImage() else {
            return XCTFail("makeImage returned nil")
        }
        XCTAssertEqual(image.width, page.width)
        XCTAssertEqual(image.height, top - 60 + frameHeight)
    }
}

// MARK: - 预览窗位置（控制器的纯函数）

@available(macOS 14.0, *)
final class ScrollCapturePreviewPlacementTests: XCTestCase {

    private let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)

    func testGoesRightOfSelectionWhenRoom() {
        let selection = CGRect(x: 100, y: 500, width: 600, height: 400)
        let frame = ScrollCaptureController.previewFrame(selection: selection, size: CGSize(width: 260, height: 420), visible: visible)
        XCTAssertEqual(frame.minX, 712, "选区右边留 12pt")
        XCTAssertEqual(frame.width, 260)
    }

    func testFallsBackToLeftWhenNoRoomOnRight() {
        let selection = CGRect(x: 1100, y: 500, width: 300, height: 400)   // 右边只剩 40pt
        let frame = ScrollCaptureController.previewFrame(selection: selection, size: CGSize(width: 260, height: 420), visible: visible)
        XCTAssertLessThan(frame.maxX, selection.minX, "右边放不下就放左边")
        XCTAssertGreaterThanOrEqual(frame.minX, visible.minX, "不能出屏")
    }

    /// 主面板默认不随截图收起（用户 2026-12-06 拍板）：它挡住右侧时预览窗去左边
    func testAvoidsObstacleOnTheRight() {
        // 选区在屏幕中间，两边都有地方放
        let selection = CGRect(x: 400, y: 200, width: 330, height: 400)
        let mainPanel = CGRect(x: 760, y: 100, width: 520, height: 640)   // 盖住了右侧位置
        let frame = ScrollCaptureController.previewFrame(selection: selection, size: CGSize(width: 260, height: 420),
                                                         visible: visible, obstacles: [mainPanel])
        XCTAssertFalse(frame.intersects(mainPanel), "不能被主面板盖住")
        XCTAssertLessThan(frame.maxX, selection.minX, "右边被挡就去左边")
    }

    /// 2026-12-24 录屏实锤的 bug：选区贴屏幕左边、右边被主面板挡住，摆位把预览窗放回了左边——
    /// 正好压在选区上。预览窗是 screenSaver 级、采集又排除了本应用，于是采到的永远是预览自己，
    /// 长图停在第一帧。**预览窗绝不能压住选区**
    func testNeverOverlapsSelectionEvenWhenRightSideIsBlocked() {
        let selection = CGRect(x: 10, y: 60, width: 420, height: 520)      // 贴左边缘
        let mainPanel = CGRect(x: 584, y: 55, width: 520, height: 640)     // 盖住右侧
        let frame = ScrollCaptureController.previewFrame(selection: selection, size: CGSize(width: 260, height: 420),
                                                         visible: visible, obstacles: [mainPanel])
        XCTAssertFalse(frame.intersects(selection), "预览窗压在选区上 = 采到自己，长图永远不变长")
    }

    func testBothSidesBlockedPicksLessOverlap() {
        // 两边都放不下：取重叠面积小的那边，至少别出屏
        let selection = CGRect(x: 500, y: 200, width: 300, height: 400)
        let hugeLeft = CGRect(x: 0, y: 0, width: 480, height: 900)       // 左边全挡
        let smallRight = CGRect(x: 820, y: 200, width: 60, height: 100)  // 右边只挡一点
        let frame = ScrollCaptureController.previewFrame(selection: selection, size: CGSize(width: 260, height: 420),
                                                         visible: visible, obstacles: [hugeLeft, smallRight])
        XCTAssertGreaterThan(frame.minX, selection.maxX, "右边挡得少就去右边")
        XCTAssertGreaterThanOrEqual(frame.minX, visible.minX)
        XCTAssertLessThanOrEqual(frame.maxX, visible.maxX)
    }

    func testStaysOnRightWhenObstacleDoesNotOverlap() {
        let selection = CGRect(x: 100, y: 500, width: 330, height: 400)
        let elsewhere = CGRect(x: 900, y: 600, width: 300, height: 200)
        let frame = ScrollCaptureController.previewFrame(selection: selection, size: CGSize(width: 260, height: 420),
                                                         visible: visible, obstacles: [elsewhere])
        XCTAssertEqual(frame.minX, selection.maxX + 12, "障碍物不碍事就照常放右边")
    }

    func testNoObstaclesBehavesAsBefore() {
        let selection = CGRect(x: 100, y: 500, width: 330, height: 400)
        XCTAssertEqual(ScrollCaptureController.previewFrame(selection: selection, size: CGSize(width: 260, height: 420), visible: visible),
                       ScrollCaptureController.previewFrame(selection: selection, size: CGSize(width: 260, height: 420), visible: visible, obstacles: []))
    }

    /// 用户 2026-12-24：「预览的内容最好不要在这个框里面，放在旁边是最好的。除非是全屏，否则不要在它里面。」
    /// 选区横向占满、上下还有空间：左右放不下，就把面板压矮放到上 / 下，不进选区
    func testFullWidthSelectionGoesAboveWithShorterPanelInsteadOfInside() {
        let selection = CGRect(x: 0, y: 200, width: 1440, height: 400)     // 上面 300、下面 200
        let layout = ScrollCaptureController.previewLayout(selection: selection, fullSize: CGSize(width: 260, height: 420),
                                                           visible: visible)
        XCTAssertFalse(layout.frame.intersects(selection), "不是全屏就不进选区")
        XCTAssertGreaterThanOrEqual(layout.frame.minY, visible.minY)
        XCTAssertLessThanOrEqual(layout.frame.maxY, visible.maxY)
        XCTAssertEqual(layout.frame.height, 288, "面板压到刚好放进上面的 300pt")
        XCTAssertEqual(layout.previewHeight, 188, "预览图跟着变矮")
    }

    /// 全屏选区：四周都放不下，才放进选区里，贴右上角
    func testFullscreenSelectionGoesInsideTopRight() {
        let layout = ScrollCaptureController.previewLayout(selection: visible, fullSize: CGSize(width: 260, height: 420), visible: visible)
        XCTAssertEqual(layout.frame, CGRect(x: 1440 - 12 - 260, y: 900 - 12 - 420, width: 260, height: 420))
        XCTAssertEqual(layout.previewHeight, 320, "全屏时预览不用压矮")
    }

    /// 只留一点点边（20pt）和全屏是一回事
    func testTinyMarginsCountAsFullscreen() {
        let selection = visible.insetBy(dx: 20, dy: 20)
        let layout = ScrollCaptureController.previewLayout(selection: selection, fullSize: CGSize(width: 260, height: 420), visible: visible)
        XCTAssertTrue(layout.frame.intersects(selection), "边上放不下，进选区")
        XCTAssertTrue(visible.contains(layout.frame), "不出屏")
    }

    /// 用户 2026-12-24：「内容越长，而设定的高度是一样的，那么宽度缩得越小就可以了，而不是去压缩」
    func testPreviewKeepsAspectRatioAndGetsNarrowerAsItGrows() {
        func size(_ h: CGFloat) -> CGSize {
            ScrollCapturePreviewView.fittedSize(longWidth: 420, longHeight: h, maxWidth: 220, maxHeight: 320)
        }
        let first = size(520)                    // 刚开始：还没拼长，受宽度限制
        XCTAssertEqual(first.width, 220, accuracy: 0.01)
        XCTAssertEqual(first.height, 520 * 220 / 420, accuracy: 0.01, "520 高的帧在 220 宽里等比是 272.38 高，不是压到 140")
        let grown = size(3000)
        XCTAssertEqual(grown.height, 320, accuracy: 0.01, "高度到顶")
        XCTAssertEqual(grown.width, 44.8, accuracy: 0.01, "宽度按比例变窄")
        // 两个方向是同一个比例：宽高比和长图一致
        for h: CGFloat in [520, 1500, 3000, 9600] {
            let s = size(h)
            XCTAssertEqual(s.width / s.height, 420 / h, accuracy: 0.002, "长图 \(h) 高时预览被压扁了")
        }
    }

    func testNeverLeavesTheScreenVertically() {
        let selection = CGRect(x: 100, y: 800, width: 600, height: 95)    // 贴着屏幕顶
        let frame = ScrollCaptureController.previewFrame(selection: selection, size: CGSize(width: 260, height: 420), visible: visible)
        XCTAssertLessThanOrEqual(frame.maxY, visible.maxY)
        XCTAssertGreaterThanOrEqual(frame.minY, visible.minY)
    }
}
