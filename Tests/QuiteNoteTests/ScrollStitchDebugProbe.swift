//
//  ScrollStitchDebugProbe.swift
//  QuiteNoteTests
//
//  临时诊断用：把 testHugeFixedHeaderStillWorks / testMostlyBlankFrame 的中间量打出来。
//  查完就删。
//

import XCTest
@testable import QuiteNote

final class ScrollStitchDebugProbe: XCTestCase {

    private let frameHeight = 200
    private let width = 120

    private func makePage(width: Int, height: Int, seed: UInt32 = 7) -> GrayImage {
        var pixels = [UInt8](repeating: 0, count: width * height)
        var state = seed &* 1_664_525 &+ 1_013_904_223
        for i in 0..<(width * height) {
            state = state &* 1_664_525 &+ 1_013_904_223
            let noise = Int32(Int(truncatingIfNeeded: state >> 16) & 0xFF)
            let y = i / width
            let band = Int32((y * 37) % 50)
            pixels[i] = UInt8(clamping: 100 + noise / 3 + band - 40)
        }
        return GrayImage(width: width, height: height, pixels: pixels)
    }

    private func crop(_ page: GrayImage, top: Int, height: Int) -> GrayImage {
        let w = page.width
        var out = [UInt8](repeating: 0, count: w * height)
        for row in 0..<height {
            let src = top + row
            guard src >= 0, src < page.height else { continue }
            for x in 0..<w { out[row * w + x] = page.pixels[src * w + x] }
        }
        return GrayImage(width: w, height: height, pixels: out)
    }

    func testProbeHugeHeader() {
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
        // 手算 offset=30 的逐行误差分布
        let o = 30
        var errors: [Double] = []
        for y in 0..<(frameHeight - o) {
            var sum = 0
            for x in 0..<(width - 5) {
                sum += abs(Int(prev.pixels[(o + y) * width + x]) - Int(cur.pixels[y * width + x]))
            }
            errors.append(Double(sum) / Double(width - 5))
        }
        let sorted = errors.sorted()
        print("PROBE huge-header offset=30: n=\(sorted.count) median=\(sorted[sorted.count/2]) min=\(sorted.first!) max=\(sorted.last!)")
        print("PROBE   rows with err>6: \(errors.filter { $0 > 6 }.count), err<=6: \(errors.filter { $0 <= 6 }.count)")
        print("PROBE   estimate -> \(String(describing: ScrollOffsetEstimator.estimate(previous: prev, current: cur)))")
        // 没有 header 时同样的偏移能不能算出来
        let plainPrev = crop(page, top: 0, height: frameHeight)
        let plainCur = crop(page, top: 30, height: frameHeight)
        print("PROBE   no-header offset=30 -> \(String(describing: ScrollOffsetEstimator.estimate(previous: plainPrev, current: plainCur)))")
    }

    func testProbeMostlyBlank() {
        var a = [UInt8](repeating: 255, count: width * frameHeight)
        var b = [UInt8](repeating: 255, count: width * frameHeight)
        for x in 40..<80 {
            for y in 95..<105 { a[y * width + x] = UInt8(x % 200); b[y * width + x] = UInt8((x + 1) % 200) }
        }
        let ga = GrayImage(width: width, height: frameHeight, pixels: a)
        let gb = GrayImage(width: width, height: frameHeight, pixels: b)
        // 有纹理的行：a 里 95..104，b 里 95..104，两边各 10 行 >= minTexturedRows(8) → 过门槛
        // offset=0：行对 (95..104) 两边都有纹理 → 10 对，误差 = |x%200 - (x+1)%200| ≈ 1 → 中位数 ≈ 1 ≤ 6 → 判 0
        for o in [0, 1, -1, 5, 50] {
            var errs: [Double] = []
            for y in 0..<(frameHeight - abs(o)) {
                let pa = (o >= 0 ? o + y : y), pb = (o >= 0 ? y : -o + y)
                var sum = 0
                for x in 0..<(width - 5) { sum += abs(Int(a[pa * width + x]) - Int(b[pb * width + x])) }
                errs.append(Double(sum) / Double(width - 5))
            }
            print("PROBE blank offset=\(o): n=\(errs.count) median=\(errs.sorted()[errs.count/2])")
        }
        print("PROBE   estimate -> \(String(describing: ScrollOffsetEstimator.estimate(previous: ga, current: gb)))")
    }
}
