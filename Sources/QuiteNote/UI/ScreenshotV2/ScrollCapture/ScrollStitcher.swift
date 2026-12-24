import Foundation
import CoreGraphics

/// 滚动拼接的状态机：吃进一帧灰度 + 对应的彩色帧，吐出「这帧的处理结果」和一张越来越长的图。
///
/// 不变式（测试逐条钉着）：
/// - **锚点**是「上一帧对得上的那一帧」。对不上的帧不改变锚点和长图（`.lost`），
///   这样用户跟丢后往回滚到还能对上的位置，后面的帧照样能接上——不用从头来
/// - 往回滚（负偏移）只移动「当前位置」指针，**不裁长图**（第一版不做自动裁剪）
/// - 到像素上限就停：再来的帧一律 `.limitReached`
/// - 第一帧直接整张当长图，之后每帧只追加「比锚点多出来的那几行」
///
/// 不是线程安全的：由 ScrollCaptureController 在它的处理串行队列上调用。
struct ScrollStitcher {

    enum Outcome: Equatable {
        /// 对上了，长图长了 n 行
        case appended(Int)
        /// 对上了，没动
        case idle
        /// 对上了，但是往回滚：长图没变，当前位置前移了 n 行
        case scrolledBack(Int)
        /// 对不上：没有重叠或画面纯色。锚点不动，等用户滚回来
        case lost
        /// 到像素上限，不再拼
        case limitReached
    }

    let width: Int
    let frameHeight: Int
    /// 长图像素总数上限（Retina 下一张 30000px 高的图会到 576MB，按高度限不安全）
    let maxPixels: Int

    /// 彩色长图
    private(set) var colorBuffer: ScrollStitchBuffer
    /// 灰度长图：偏移估计的「锚点」从这里取（实际上只保留最近一帧，见 anchorGray）
    private(set) var stitchedHeight = 0
    /// 当前帧在长图里的顶部行号。往回滚时它往前走，长图不变
    private(set) var cursorTop = 0
    /// 上一帧对上时的锚点（灰度）和它当时在长图里的顶部行号
    private var anchorGray: GrayImage?
    private var anchorTop = 0
    /// 上一次成功的偏移，给估计器当 hint
    private var lastOffset: Int?
    private(set) var isFull = false
    /// 连续 lost 的帧数（诊断 / 提示「跟丢了」）
    private(set) var consecutiveLost = 0

    var config: ScrollOffsetEstimator.Config

    /// 默认像素上限：1.28 亿（wayscrollshot 的值）——2x 屏上约等于 2400×53000
    static let defaultMaxPixels = 128_000_000

    init(width: Int, frameHeight: Int, maxPixels: Int = ScrollStitcher.defaultMaxPixels,
         config: ScrollOffsetEstimator.Config = ScrollOffsetEstimator.Config()) {
        self.width = width
        self.frameHeight = frameHeight
        self.maxPixels = maxPixels
        self.config = config
        // 初始容量给 3 帧：一般滚动一两屏内不用扩容
        self.colorBuffer = ScrollStitchBuffer(width: width, channels: 4, initialCapacity: frameHeight * 3)
    }

    // MARK: - 喂帧

    /// - Parameters:
    ///   - gray: 这一帧的灰度（原尺寸，不是窄图）
    ///   - colorBytes: 这一帧的 RGBA 像素，`width * 4` 字节一行，共 `frameHeight` 行。
    ///     纯算法测试可以不传（只验偏移和状态机，不验像素内容）
    mutating func push(gray: GrayImage, colorBytes: [UInt8]? = nil) -> Outcome {
        guard !isFull else { return .limitReached }
        guard gray.width == width, gray.height == frameHeight,
              colorBytes == nil || colorBytes?.count == width * frameHeight * 4 else { return .lost }
        let color = colorBytes ?? [UInt8](repeating: 0, count: width * frameHeight * 4)

        // 第一帧：整张进长图，当锚点
        guard let anchor = anchorGray else {
            appendColor(color, fromRow: 0, rows: frameHeight)
            anchorGray = gray
            anchorTop = 0
            cursorTop = 0
            lastOffset = nil
            consecutiveLost = 0
            return .appended(frameHeight)
        }

        guard let offset = ScrollOffsetEstimator.estimate(previous: anchor, current: gray, hint: lastOffset, config: config) else {
            consecutiveLost += 1
            return .lost
        }
        consecutiveLost = 0
        lastOffset = offset

        if offset > 0 {
            // 锚点比长图多看到 offset 行，把新增的接上去
            let newRows = frameHeight - offset
            let newTop = anchorTop + offset
            let wouldEnd = newTop + frameHeight
            if wouldEnd * width > maxPixels {
                isFull = true
                return .limitReached
            }
            appendColor(color, fromRow: newRows, rows: offset)
            anchorGray = gray
            anchorTop = newTop
            cursorTop = newTop
            return .appended(offset)
        } else if offset == 0 {
            return .idle
        } else {
            // 往回滚：长图裁回到当前帧的底部。长图永远是「起点 → 当前画面底」的一段连续内容——
            // 不裁的话，用户滚到底再滚回顶部再往下，同一段会被拼两遍（2026-12-24 成品实锤：
            // 33 后面接 26）。PixPin 的「滚动方向改变时自动裁剪」是同一个做法
            let newTop = max(0, anchorTop + offset)
            let newHeight = newTop + frameHeight
            colorBuffer.trimLastRows(stitchedHeight - newHeight)
            stitchedHeight = newHeight
            anchorGray = gray
            anchorTop = newTop
            cursorTop = newTop
            return .scrolledBack(-offset)
        }
    }

    // MARK: - 读

    /// 当前帧顶部在长图里的位置（0...1），预览里的绿框用它
    var cursorFraction: CGFloat {
        guard stitchedHeight > frameHeight else { return 0 }
        return CGFloat(cursorTop) / CGFloat(stitchedHeight - frameHeight)
    }

    /// 跟丢了：最近这几帧都没对上。预览里的绿框这时候消失，提示用户往回滚
    var isLost: Bool { consecutiveLost >= 3 }

    /// 结束后取成品
    func makeImage() -> CGImage? {
        colorBuffer.makeImage()
    }

    /// 预览用的缩略图：按 `maxHeight` 等比缩小。实时预览每帧都调，不能每次重画整张长图——
    /// 这里直接从缓冲抽行（每隔 k 行取一行），不做插值
    func makePreview(maxHeight: Int) -> CGImage? {
        guard stitchedHeight > 0, maxHeight > 0 else { return nil }
        let step = max(1, stitchedHeight / maxHeight)
        let outHeight = stitchedHeight / step
        guard outHeight > 0 else { return nil }
        let stride = width * 4
        var out = [UInt8](repeating: 0, count: stride * outHeight)
        let used = colorBuffer.usedBytes
        for oy in 0..<outHeight {
            let src = oy * step * stride
            guard src + stride <= used.count else { break }
            out.replaceSubrange((oy * stride)..<((oy + 1) * stride), with: used[src..<(src + stride)])
        }
        let data = usedBytesPreview(out)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width, height: outHeight, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func usedBytesPreview(_ bytes: [UInt8]) -> Data {
        Data(bytes)
    }

    // MARK: - 写

    private mutating func appendColor(_ colorBytes: [UInt8], fromRow: Int, rows: Int) {
        let stride = width * 4
        for r in 0..<rows {
            let start = (fromRow + r) * stride
            colorBuffer.append(Array(colorBytes[start..<(start + stride)]))
        }
        stitchedHeight = colorBuffer.height
    }
}
