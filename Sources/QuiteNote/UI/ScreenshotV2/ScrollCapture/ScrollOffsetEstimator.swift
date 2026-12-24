import Foundation

/// 两帧之间滚了多少像素。滚动截图的心脏，纯函数、无副作用。
///
/// 约定：向下滚（内容往上走）为正，往回滚为负；`nil` = 判断不了（没有重叠 / 画面是纯色），
/// 和 `0`（确认没动）是两回事——调用方收到 nil 要保持锚点不动，收到 0 才是「静止」。
///
/// 偏移 d 的含义：`previous` 的第 (d + y) 行 == `current` 的第 y 行（d ≥ 0 时）。
/// 也就是 current 比 previous 往下多看到了 d 行。
///
/// 算法（行比对一族，OhMyShot / ScrollSnap / wayscrollshot 都是这个路数）：
/// 1. 只用「有纹理」的行参与：整行几乎一个颜色的行比了也没意义，否则空白页到处都能匹配
/// 2. 对一个候选偏移，重叠区里每一对有纹理的行算平均绝对差
/// 3. 取这些行误差的**中位数**——固定导航栏、GIF、光标闪烁只会让少数行的误差很大，
///    中位数只看「过半数行对不对得上」，少数行怎么坏都不影响
/// 4. 粗搜在横向压缩的窄图上做（省时间），最好的几个候选再到原图上精搜
///
/// 判定通过的条件：行误差的中位数 ≤ `acceptError`。亚像素抗锯齿会让同一行文字在相邻两帧里
/// 差一两个灰阶，阈值留到 6（和 ScrollSnap 一致）。
enum ScrollOffsetEstimator {

    struct Config {
        /// 粗搜用的窄图宽度
        var reducedWidth = 96
        /// 右边忽略的列数（overlay 滚动条的位置），按宽度比例算，最窄 4 列
        var ignoreRightRatio: Double = 0.04
        /// 行内最大最小差不少于它才算「有纹理」
        var textureThreshold: UInt8 = 6
        /// 行误差（中位数）不超过它算匹配上
        var acceptError: Double = 6
        /// 至少要有这么多对有纹理的重叠行才敢下结论
        var minTexturedRows = 8
        /// 粗搜留下多少个候选去精搜
        var candidateCount = 12
    }

    /// - Parameters:
    ///   - previous: 锚点帧（上一帧对得上的那一帧）
    ///   - current: 刚截到的帧
    ///   - hint: 上一次的偏移。用户滚动是连续的，先在它附近找能省掉全量粗搜
    /// - Returns: 滚动量（像素，向下为正），判断不了返回 nil
    static func estimate(previous: GrayImage, current: GrayImage,
                         hint: Int? = nil, config: Config = Config()) -> Int? {
        guard previous.width == current.width, previous.height == current.height,
              previous.width > 8, previous.height > 8 else { return nil }

        let width = previous.width
        let height = previous.height
        let usable = width - ignoreRightCount(width: width, config: config)
        guard usable >= 4 else { return nil }

        let prevTextured = texturedRows(in: previous, usable: usable, threshold: config.textureThreshold)
        let curTextured = texturedRows(in: current, usable: usable, threshold: config.textureThreshold)
        guard prevTextured.count >= config.minTexturedRows,
              curTextured.count >= config.minTexturedRows else { return nil }

        // 先看上次偏移附近：连续滚动时一步就能命中，省掉全量粗搜
        if let hint {
            for candidate in neighbourhood(hint, radius: 2) {
                if let verified = verify(candidate, previous: previous, current: current,
                                         usable: usable, prevTextured: prevTextured, curTextured: curTextured,
                                         config: config) {
                    return verified.offset
                }
            }
        }

        // 粗搜：窄图上对每个偏移算误差
        let step = max(1, usable / config.reducedWidth)
        let narrowPrev = reduce(previous, usable: usable, step: step)
        let narrowCur = reduce(current, usable: usable, step: step)
        let narrowPrevTextured = texturedRows(in: narrowPrev, usable: narrowPrev.width,
                                              threshold: config.textureThreshold)
        let narrowCurTextured = texturedRows(in: narrowCur, usable: narrowCur.width,
                                             threshold: config.textureThreshold)

        let minOffset = -(height - config.minTexturedRows)
        let maxOffset = height - config.minTexturedRows
        var scored: [(offset: Int, error: Double)] = []
        scored.reserveCapacity(maxOffset - minOffset + 1)
        for offset in minOffset...maxOffset {
            guard let err = rowError(narrowPrev, narrowCur, offset: offset, usable: narrowPrev.width,
                                     prevTextured: narrowPrevTextured, curTextured: narrowCurTextured,
                                     config: config) else { continue }
            scored.append((offset, err))
        }
        guard !scored.isEmpty else { return nil }

        // 最好的几个候选，各带邻域到原图上精搜
        let top = scored.sorted { $0.error < $1.error }.prefix(config.candidateCount)
        var verified: [(offset: Int, error: Double)] = []
        var seen = Set<Int>()
        for entry in top {
            for candidate in neighbourhood(entry.offset, radius: 2) where !seen.contains(candidate) {
                seen.insert(candidate)
                if let result = verify(candidate, previous: previous, current: current,
                                       usable: usable, prevTextured: prevTextured, curTextured: curTextured,
                                       config: config) {
                    verified.append(result)
                }
            }
        }
        guard !verified.isEmpty else { return nil }

        // 多个候选都对得上（周期性图案、重复的表格行）：取 |偏移| 最小的——
        // 用户一次滚一格，真实偏移几乎总是候选里最小的；并列再比误差
        let best = verified.min { lhs, rhs in
            let l = abs(lhs.offset), r = abs(rhs.offset)
            return l != r ? l < r : lhs.error < rhs.error
        }
        return best?.offset
    }

    // MARK: - 零件

    private static func ignoreRightCount(width: Int, config: Config) -> Int {
        max(4, Int(Double(width) * config.ignoreRightRatio))
    }

    private static func neighbourhood(_ center: Int, radius: Int) -> [Int] {
        var out = [center]
        for d in 1...radius {
            out.append(center + d)
            out.append(center - d)
        }
        return out
    }

    /// 偏移为 offset 时两帧的重叠行数
    private static func overlap(offset: Int, height: Int) -> Int {
        height - abs(offset)
    }

    /// 哪些行「有东西」：行内最大值减最小值 ≥ 阈值。隔列采样，纹理判定不需要每列都看
    private static func texturedRows(in image: GrayImage, usable: Int, threshold: UInt8) -> Set<Int> {
        var rows = Set<Int>()
        rows.reserveCapacity(image.height)
        for y in 0..<image.height {
            let base = y * image.width
            var lo = UInt8(255), hi = UInt8(0)
            var x = 0
            while x < usable {
                let v = image.pixels[base + x]
                if v < lo { lo = v }
                if v > hi { hi = v }
                x += 2
            }
            if hi - lo >= threshold { rows.insert(y) }
        }
        return rows
    }

    /// 横向压成窄图：每 `step` 列取平均
    private static func reduce(_ image: GrayImage, usable: Int, step: Int) -> GrayImage {
        let outWidth = max(1, usable / step)
        var out = [UInt8](repeating: 0, count: outWidth * image.height)
        for y in 0..<image.height {
            let src = y * image.width
            let dst = y * outWidth
            for ox in 0..<outWidth {
                var sum = 0
                let startX = ox * step
                let endX = min(startX + step, usable)
                for x in startX..<endX {
                    sum += Int(image.pixels[src + x])
                }
                out[dst + ox] = UInt8(sum / max(1, endX - startX))
            }
        }
        return GrayImage(width: outWidth, height: image.height, pixels: out)
    }

    /// 偏移 offset 下，previous 的 [offset, height) 对齐 current 的 [0, height-offset)（offset ≥ 0）；
    /// 负偏移时反过来。返回 (prev 起始行, cur 起始行, 重叠行数)
    private static func alignment(offset: Int, height: Int) -> (prevStart: Int, curStart: Int, rows: Int) {
        offset >= 0 ? (offset, 0, height - offset) : (0, -offset, height + offset)
    }

    /// 某个偏移下的误差：重叠区里每一对「previous 侧有纹理」的行各算一个平均绝对差，
    /// 丢掉最差的 `dropWorstRatio` 之后取平均。有效行不够返回 nil。
    /// 某个偏移下的误差：重叠区里，**previous 侧和 current 侧都有纹理**的行对才有投票权，
    /// 每对算一个平均绝对差，取中位数。
    ///
    /// 为什么要两边都有纹理：大面积空白的一帧里，空白行和空白行永远「对得上」（误差 0）。
    /// 只看一边的话，几行有内容的凑够门槛就能下结论，中位数被一堆 0 拉过去，什么偏移都判成对。
    /// 有效行不够返回 nil。
    private static func rowError(_ previous: GrayImage, _ current: GrayImage, offset: Int, usable: Int,
                                 prevTextured: Set<Int>, curTextured: Set<Int>, config: Config) -> Double? {
        let align = alignment(offset: offset, height: previous.height)
        guard align.rows >= config.minTexturedRows else { return nil }
        var counted: [Double] = []
        counted.reserveCapacity(align.rows)
        for i in 0..<align.rows {
            let prevRow = align.prevStart + i
            let curRow = align.curStart + i
            guard prevTextured.contains(prevRow), curTextured.contains(curRow) else { continue }
            let pa = prevRow * previous.width
            let pb = curRow * current.width
            var sum = 0
            for x in 0..<usable {
                sum += abs(Int(previous.pixels[pa + x]) - Int(current.pixels[pb + x]))
            }
            counted.append(Double(sum) / Double(usable))
        }
        guard counted.count >= config.minTexturedRows else { return nil }
        return median(counted)
    }

    /// 在原图上校验一个候选偏移。返回 (偏移, 误差)，不匹配返回 nil
    private static func verify(_ offset: Int, previous: GrayImage, current: GrayImage,
                               usable: Int, prevTextured: Set<Int>, curTextured: Set<Int>,
                               config: Config) -> (offset: Int, error: Double)? {
        guard abs(offset) < previous.height - config.minTexturedRows else { return nil }
        guard let err = rowError(previous, current, offset: offset, usable: usable,
                                 prevTextured: prevTextured, curTextured: curTextured, config: config) else { return nil }
        return err <= config.acceptError ? (offset, err) : nil
    }

    /// 中位数，不是均值：固定导航栏、GIF、光标闪烁会让少数行的误差很大，
    /// 均值会被它们拉过去；中位数只看「过半数行对不对得上」，少数行怎么坏都不影响——
    /// 导航栏占三成还是四成都一样，不用像按比例丢行那样去猜它有多大。
    /// 代价是对「空白页碰巧对上」没有免疫力，所以 texturedRows 的门槛要守住。
    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return .infinity }
        let sorted = values.sorted()
        let n = sorted.count
        return n % 2 == 1 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2
    }
}
