import Foundation
import CoreGraphics

/// 滚动拼接的状态机：吃进一帧灰度 + 对应的彩色帧，吐出「这帧的处理结果」和一张越来越长的图。
///
/// 不变式（测试逐条钉着）：
/// - **长图永远是「起点 → 当前画面底」的一段连续内容**。往回滚（负偏移）把它裁回到当前画面底，
///   再往下接着拼；滚到起点上面去了，当前这一帧成为新的起点
/// - **锚点**是「上一帧对得上的那一帧」。对不上的帧不改变锚点和长图（`.lost`），
///   这样用户跟丢后往回滚到还能对上的位置，后面的帧照样能接上——不用从头来
/// - 底部固定栏（吸底栏）不进长图：新行从它上方取
/// - 到像素上限就停：再来的帧一律 `.limitReached`
/// - 第一帧直接整张当长图，之后每帧只追加「比锚点多出来的那几行」
///
/// 不是线程安全的：由 ScrollFrameProcessor 在它的处理串行队列上调用。
struct ScrollStitcher {

    enum Outcome: Equatable {
        /// 对上了，长图长了 n 行
        case appended(Int)
        /// 对上了，没动
        case idle
        /// 对上了，但是往回滚：长图裁回到当前画面底，当前位置前移了 n 行
        case scrolledBack(Int)
        /// 往回滚到了起点上面：那一帧里有长图没有的内容，它成了新的起点，长图从它重新开始
        case restarted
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
    /// 上一次认下的底部固定栏高度
    private(set) var lastFooter = 0
    /// 底栏还没被认下的那几帧，拼进长图的行数（里面混着底栏自己的行）。底栏一认下，
    /// 连同裁到「当前画面底」一起裁掉，缺的行从当前帧补回来（见 push 和 settledFooter）
    private var provisionalRows = 0
    /// 第一帧是整张进的长图，它底部有没有底栏还不知道：第一次估计时把量到的底栏高度记进来
    private var firstFrameFooterUnknown = true
    /// 上一次追加了几行。底栏「出现的那一对帧」量到的还是 0（上一帧没有栏），要到下一对才知道——
    /// 那时把上一段追加的行也记进来
    private var lastBandRows = 0
    /// 「底栏从 0 长出来」等了几帧、等的是哪个高度
    private var pendingFooter: Int?
    /// 以前认过的底栏高度：同一个栏消失之后再出现，不用再等
    private var knownFooters: Set<Int> = []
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
            restart(with: gray, color: color)
            lastOffset = nil
            return .appended(frameHeight)
        }

        guard let estimate = ScrollOffsetEstimator.measure(previous: anchor, current: gray, hint: lastOffset, config: config) else {
            consecutiveLost += 1
            return .lost
        }
        let offset = estimate.offset
        let footer = settledFooter(estimate)

        if offset > 0 {
            // 锚点比长图多看到 offset 行，把新增的接上去。新行从当前帧的**底栏上方**取：吸底栏
            // 永远在帧的最下面 offset 行里，直接取最后 offset 行拼进去的是栏不是内容
            // （2026-12-24 云机成品实锤：60px 顶栏 + 40px 底栏，每 120px 夹一条底栏、单数行只剩半行）
            //
            // 追加多少行不假设「等于偏移」，由一条不变式算：**长图的末尾 = 当前画面的内容底**
            // （锚点顶 + 偏移 + 帧高 − 底栏）。底栏高度和上一帧不一样时，差值自动补上：
            // - 底栏刚被认下 / 长高了：末尾有它的行混在内容里（没认下时拼进去的）。裁到当前画面底，
            //   连同 provisionalRows 那几行一起裁掉，缺的从当前帧补回来——底栏盖住的内容此刻还在画面里。
            //   以前只裁「第一帧那一条」，滚起来才出现的底栏会在长图里留下一两条
            // - 底栏变矮了：原来被它盖住的那几行此刻露出来，从当前帧补上（以前这里会留一个洞）
            let newTop = anchorTop + offset
            if (newTop + frameHeight) * width > maxPixels {
                isFull = true
                return .limitReached
            }
            var base = stitchedHeight            // 追加之前长图到哪
            if footer > lastFooter {
                // 第一帧是整张进的长图，它底部那一条底栏也在里面（第一次量到底栏时才知道有多高）。
                // 页面先静止一会儿再滚的话，底栏是在「没动」的帧上认下的，这一条只能在这里裁
                if firstFrameFooterUnknown { provisionalRows += footer }
                var cut = max(stitchedHeight - (newTop + frameHeight - footer), provisionalRows)
                cut = min(cut, frameHeight - footer)     // 补不回来的（要裁的比一帧的内容还多）只能少裁
                if cut > 0 {
                    colorBuffer.trimLastRows(cut)
                    stitchedHeight -= cut
                }
                provisionalRows = 0
                firstFrameFooterUnknown = false
                base = stitchedHeight
            }
            var rows = newTop + frameHeight - footer - base
            rows = min(rows, frameHeight - footer)
            guard rows > 0 else {
                // 底栏一次长高得比这次滚动的量还多：没有新内容可接，长图裁到当前画面底就好
                consecutiveLost = 0
                lastOffset = offset
                lastFooter = footer
                lastBandRows = 0
                anchorGray = gray
                anchorTop = newTop
                cursorTop = newTop
                return .appended(0)
            }
            appendColor(color, fromRow: frameHeight - footer - rows, rows: rows)
            consecutiveLost = 0
            lastOffset = offset
            lastFooter = footer
            anchorGray = gray
            anchorTop = newTop
            cursorTop = newTop
            // 底栏还没被认下（认下的比量到的矮）时拼进去的行，可能混着底栏自己的行，记下来。
            // 刚发现它时，上一段追加的行来自「第一次带着栏的那一帧」，也算进来
            if footer < estimate.fixedBottom {
                provisionalRows += rows + (provisionalRows == 0 ? lastBandRows : 0)
            } else {
                provisionalRows = 0
            }
            lastBandRows = rows
            return .appended(rows)

        } else if offset == 0 {
            // 没动：底栏变矮了照常（露出来的行下一次追加时补）；**长高了先不认**——长图末尾有它
            // 的行混在内容里，要连同「裁掉再补回来」一起处理，那是下一次追加的事
            consecutiveLost = 0
            if footer < lastFooter { lastFooter = footer }
            return .idle

        } else {
            // 往回滚。先看是不是滚到起点上面去了
            let newTop = anchorTop + offset
            if newTop < 0 {
                if ScrollOffsetEstimator.topRowsAreBlank(gray, rows: -newTop, config: config) {
                    // 页面顶端的橡皮筋回弹：内容上方露出来的是一片背景，不是长图缺的内容。
                    // 不理它——以前把新顶点钳到 0，可锚点已经换成了这一帧，再往下时接上的是
                    // 当前帧的最后 d 行，和长图末尾重复、之后一直错位（2026-12-24 发布前审查实锤）
                    consecutiveLost = 0
                    return .idle
                }
                // 真的滚到了起点上面：那一帧里有长图没有的内容。长图只往后长，就以它为新的起点重来
                restart(with: gray, color: color)
                lastOffset = offset
                return .restarted
            }
            // 长图裁回到当前画面底。长图永远是「起点 → 当前画面底」的一段连续内容——
            // 不裁的话，用户滚到底再滚回顶部再往下，同一段会被拼两遍（2026-12-24 成品实锤：
            // 33 后面接 26）。PixPin 的「滚动方向改变时自动裁剪」是同一个做法
            let newHeight = newTop + frameHeight - footer
            colorBuffer.trimLastRows(max(0, stitchedHeight - newHeight))
            stitchedHeight = min(stitchedHeight, newHeight)
            provisionalRows = 0
            consecutiveLost = 0
            lastOffset = offset
            lastFooter = footer
            anchorGray = gray
            anchorTop = newTop
            cursorTop = newTop
            return .scrolledBack(-offset)
        }
    }

    /// 底栏高度什么时候算数。
    ///
    /// 一帧里「贴着底栏的一段空白」和「底栏自己的留白」长得一模一样，分不清——只有时间分得清：
    /// 底栏的高度是稳的，空白是路过的。所以：
    /// - 比上次矮或没变：照常
    /// - 比上次高、长出来的那一截是清一色的纯色行（另一种底色的斑马行、段落间距）：先按旧高度
    /// - 从 0 长出来：要么是滚起来才出现的底栏，要么只是**一大块纯色经过选区底边**（深色大图、
    ///   整块色块——它经过底边的那几帧，两帧底部若干行恰好相同）。要连续两对帧量到同一个高度
    ///   才认：色块经过时量到的值每对帧都在变（40、80、120…），永远等不到。
    ///   以前「第一次量到就无条件认」，色块经过时被当成底栏、整块吃掉 160 行（2026-12-24 单测实锤）
    /// - 以前认过的底栏又回来了：不用再等
    private mutating func settledFooter(_ estimate: ScrollOffsetEstimator.Estimate) -> Int {
        let measured = estimate.fixedBottom
        guard measured > lastFooter else { pendingFooter = nil; return measured }
        // 顶到上限（半帧高）的不认：真正的吸底栏不会盖住半个画面，顶到上限的是**一大块纯色填满了
        // 两帧的下半部分**——量到的值从 40、80 一路涨到上限后就不再变，「连续两次一样」会被骗过去
        // （2026-12-24 单测实锤：整块深色被当成底栏、吃掉 160 行）
        if measured >= frameHeight / 2 { pendingFooter = nil; return lastFooter }
        if lastFooter > 0 {
            pendingFooter = nil
            return estimate.bottomUniformRows >= measured ? lastFooter : measured
        }
        if knownFooters.contains(measured) { pendingFooter = nil; return measured }
        if pendingFooter == measured {
            pendingFooter = nil
            knownFooters.insert(measured)
            return measured
        }
        pendingFooter = measured
        return 0
    }

    /// 以这一帧为新的起点：长图清空重放这一帧
    private mutating func restart(with gray: GrayImage, color: [UInt8]) {
        colorBuffer = ScrollStitchBuffer(width: width, channels: 4, initialCapacity: frameHeight * 3)
        appendColor(color, fromRow: 0, rows: frameHeight)
        anchorGray = gray
        anchorTop = 0
        cursorTop = 0
        lastFooter = 0
        provisionalRows = 0
        firstFrameFooterUnknown = true
        lastBandRows = 0
        pendingFooter = nil
        consecutiveLost = 0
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
    /// 这里直接从缓冲抽行（每隔 k 行取一行），不做插值。只拷抽出来的那几百行
    func makePreview(maxHeight: Int) -> CGImage? {
        guard stitchedHeight > 0, maxHeight > 0 else { return nil }
        let step = max(1, stitchedHeight / maxHeight)
        let outHeight = stitchedHeight / step
        guard outHeight > 0 else { return nil }
        let stride = width * 4
        var out = [UInt8](repeating: 0, count: stride * outHeight)
        for oy in 0..<outHeight {
            let srcRow = oy * step
            guard srcRow < colorBuffer.height else { break }
            out.replaceSubrange((oy * stride)..<((oy + 1) * stride), with: colorBuffer.rowSlice(srcRow))
        }
        let data = out.withUnsafeBufferPointer { CFDataCreate(nil, $0.baseAddress, out.count) }
        guard let data, let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: width, height: outHeight, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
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
