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
/// 2. 对一个候选偏移，重叠区里**两侧都有纹理**的每一对行算平均绝对差
/// 3. 一个候选的**票数 = 误差 ≤ `acceptError` 的行对数**；票数最多的候选赢，并列再比中位误差
///
/// **为什么不选「误差最小」也不选「偏移最小」**（2026-12-24 云机真帧实锤）：页面每次滚 40px，
/// 偏移 17 靠 9 条分隔线碰巧对上（误差 0），偏移 40 有 184 行文字对得上（误差也是 0）。
/// 只比误差两者并列；选偏移最小的就拿 17——每次滚动都估少 23 行，长图被切得乱七八糟。
/// 真实偏移几乎总是「对得上的行最多」的那个，所以按票数选。
enum ScrollOffsetEstimator {

    struct Config {
        /// 粗搜用的窄图宽度
        var reducedWidth = 96
        /// 右边忽略的列数（overlay 滚动条的位置），按宽度比例算，最窄 4 列
        var ignoreRightRatio: Double = 0.04
        /// 行内最大最小差不少于它才算「有纹理」
        var textureThreshold: UInt8 = 6
        /// 一对行的误差不超过它算「对得上」（一张票）。亚像素抗锯齿会让同一行文字差一两个灰阶
        var acceptError: Double = 6
        /// 一个候选要赢，过线的行对要占到「能投票的行对」的这个比例以上。
        /// 真实偏移通常 > 90%；靠几条分隔线碰巧对上的假候选远低于这个数
        var minAgreeRatio: Double = 0.6
        /// 重叠区里至少要有这个比例的行对可以投票才敢下结论（固定行数不够，见 minVoterRows）
        var minVoterRatio: Double = 0.25
        /// 比例之外再兜一个最少行数，极小的选区也不至于拿两三行下结论
        var minVoterRows = 8
        /// 粗搜留下多少个候选去精搜（再乘 4 是上限）
        var candidateCount = 12
    }

    /// 一个候选偏移在原图上的匹配结果
    struct Match: Equatable {
        let offset: Int
        /// 误差 ≤ acceptError 的行对数（票数）
        let agreeing: Int
        /// 参与比对的行对总数
        let voters: Int
        /// 全部行对误差的中位数
        let medianError: Double
    }

    /// - Parameters:
    ///   - previous: 锚点帧（上一帧对得上的那一帧）
    ///   - current: 刚截到的帧
    ///   - hint: 上一次的偏移。只是候选之一，要和全量搜索的最佳比——不因为「上次是它」就直接信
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
        // 帧级门槛：整帧就这么点行有东西，是纯色页，别往下算了
        guard prevTextured.count >= config.minVoterRows,
              curTextured.count >= config.minVoterRows else { return nil }

        var best: Match?
        func consider(_ candidate: Int) {
            guard let m = verify(candidate, previous: previous, current: current,
                                 usable: usable, prevTextured: prevTextured, curTextured: curTextured,
                                 config: config) else { return }
            if let b = best, !Self.beats(m, b) { return }
            best = m
        }

        // 上次偏移附近：连续滚动时它多半就是对的。先算它，后面的候选要赢它得票更多
        if let hint {
            for candidate in neighbourhood(hint, radius: 2) { consider(candidate) }
        }

        // 粗搜：窄图上对每个偏移算一个粗略误差
        let step = max(1, usable / config.reducedWidth)
        let narrowPrev = reduce(previous, usable: usable, step: step)
        let narrowCur = reduce(current, usable: usable, step: step)
        let narrowPrevTextured = texturedRows(in: narrowPrev, usable: narrowPrev.width,
                                              threshold: config.textureThreshold)
        let narrowCurTextured = texturedRows(in: narrowCur, usable: narrowCur.width,
                                             threshold: config.textureThreshold)

        let minOffset = -(height - config.minVoterRows)
        let maxOffset = height - config.minVoterRows
        var scored: [(offset: Int, error: Double)] = []
        scored.reserveCapacity(maxOffset - minOffset + 1)
        for offset in minOffset...maxOffset {
            guard let err = coarseError(narrowPrev, narrowCur, offset: offset, usable: narrowPrev.width,
                                        prevTextured: narrowPrevTextured, curTextured: narrowCurTextured,
                                        config: config) else { continue }
            scored.append((offset, err))
        }

        // 粗搜按误差排序会把真偏移和假偏移并排放（都是 0），所以候选要取得够多：
        // 把所有「粗误差 ≤ 阈值」的都拿去精搜，上限 candidateCount × 4
        let top = scored.sorted { $0.error < $1.error }
        let promising = top.prefix(config.candidateCount * 4).filter { $0.error <= config.acceptError }
        var seen = Set<Int>()
        for entry in promising {
            for candidate in neighbourhood(entry.offset, radius: 2) where !seen.contains(candidate) {
                seen.insert(candidate)
                consider(candidate)
            }
        }
        return best?.offset
    }

    /// m 要赢 b：票多者胜；票一样多比中位误差
    private static func beats(_ m: Match, _ b: Match) -> Bool {
        if m.agreeing != b.agreeing { return m.agreeing > b.agreeing }
        return m.medianError < b.medianError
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

    /// 重叠区里至少要多少行对能投票。重叠小到连最少行数都容不下时返回 nil
    private static func minVoters(forOverlap rows: Int, config: Config) -> Int? {
        let needed = max(Int(Double(rows) * config.minVoterRatio), config.minVoterRows)
        return needed <= rows ? needed : nil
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

    /// 粗搜用：窄图上重叠区的行误差中位数（只为排序，不看比例）
    private static func coarseError(_ previous: GrayImage, _ current: GrayImage, offset: Int, usable: Int,
                                    prevTextured: Set<Int>, curTextured: Set<Int>, config: Config) -> Double? {
        let align = alignment(offset: offset, height: previous.height)
        guard let needed = minVoters(forOverlap: align.rows, config: config) else { return nil }
        var counted: [Double] = []
        counted.reserveCapacity(align.rows)
        for i in 0..<align.rows {
            let prevRow = align.prevStart + i
            let curRow = align.curStart + i
            guard prevTextured.contains(prevRow), curTextured.contains(curRow) else { continue }
            counted.append(rowDifference(previous, current, prevRow: prevRow, curRow: curRow, usable: usable))
        }
        guard counted.count >= needed else { return nil }
        return median(counted)
    }

    /// 在原图上校验一个候选偏移。不匹配返回 nil
    private static func verify(_ offset: Int, previous: GrayImage, current: GrayImage,
                               usable: Int, prevTextured: Set<Int>, curTextured: Set<Int>,
                               config: Config) -> Match? {
        guard abs(offset) < previous.height - config.minVoterRows else { return nil }
        let align = alignment(offset: offset, height: previous.height)
        guard let needed = minVoters(forOverlap: align.rows, config: config) else { return nil }
        var counted: [Double] = []
        counted.reserveCapacity(align.rows)
        for i in 0..<align.rows {
            let prevRow = align.prevStart + i
            let curRow = align.curStart + i
            // 两侧都要有纹理：空白行彼此永远「对得上」，不能让它们替有内容的行说话
            guard prevTextured.contains(prevRow), curTextured.contains(curRow) else { continue }
            counted.append(rowDifference(previous, current, prevRow: prevRow, curRow: curRow, usable: usable))
        }
        guard counted.count >= needed else { return nil }
        let agreeing = counted.filter { $0 <= config.acceptError }.count
        // 过线的行对要占到能投票的行对的 minAgreeRatio 以上：靠几条分隔线碰巧对上的候选过不了这关
        guard Double(agreeing) >= Double(counted.count) * config.minAgreeRatio else { return nil }
        return Match(offset: offset, agreeing: agreeing, voters: counted.count, medianError: median(counted))
    }

    private static func rowDifference(_ a: GrayImage, _ b: GrayImage, prevRow: Int, curRow: Int, usable: Int) -> Double {
        let pa = prevRow * a.width
        let pb = curRow * b.width
        var sum = 0
        for x in 0..<usable {
            sum += abs(Int(a.pixels[pa + x]) - Int(b.pixels[pb + x]))
        }
        return Double(sum) / Double(usable)
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return .infinity }
        let sorted = values.sorted()
        let n = sorted.count
        return n % 2 == 1 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2
    }
}
