import Foundation

/// 两帧之间滚了多少像素。滚动截图的心脏，纯函数、无副作用。
///
/// 约定：向下滚（内容往上走）为正，往回滚为负；`nil` = 判断不了（没有重叠 / 画面是纯色），
/// 和 `0`（确认没动）是两回事——调用方收到 nil 要保持锚点不动，收到 0 才是「静止」。
///
/// 偏移 d 的含义：`previous` 的第 (d + y) 行 == `current` 的第 y 行（d ≥ 0 时）。
/// 也就是 current 比 previous 往下多看到了 d 行。
///
/// ## 判据：对齐后「错配的前景像素」占比
/// 一个候选偏移把两帧对齐后，只看**前景**像素（偏离该行背景的），数有多少对不上：
/// - 真偏移：≈ 0%（只差抗锯齿噪声）
/// - 假偏移：明显 > 0%
/// 候选要过线，错配占比要 ≤ `maxMismatchRatio`；多个都过线时选错配最少的。
///
/// **为什么不是「行投票」**（2026-12-24 时间轴 case 实锤，三次迭代才定下来）：
/// - 按行平均差：时间轴页面一行里只有 2px 竖线是内容，其余 398px 是背景，任何偏移下
///   背景对背景都是 0 → 每个偏移都「完美匹配」，估计器给 −407（真实 29）
/// - 按「对得上的行数」投票：假偏移 −2 下 9 行圆点都对上（81 像素 × 9），横线没对上
///   只影响 9 行；按行数算假偏移 509 票 > 真偏移 462 票。按像素算：真偏移 0/2608 错配，
///   假偏移 1177/4004（29%）——区分度在一目了然
enum ScrollOffsetEstimator {

    struct Config {
        /// 粗搜用的窄图宽度
        var reducedWidth = 96
        /// 右边忽略的列数（overlay 滚动条的位置），按宽度比例算，最窄 4 列
        var ignoreRightRatio: Double = 0.04
        /// 偏离背景不少于它算「前景」
        var textureThreshold: UInt8 = 6
        /// 一个像素两侧差不超过它算「对得上」（亚像素抗锯齿会让同一行文字差一两个灰阶）
        var pixelTolerance = 6
        /// 赢家要明确：它的错配占比最多是第二名的这个倍数（且自己 ≤ maxWinnerMismatch）。
        /// 不分胜负（周期性内容、空白页）就返回 nil，宁可不拼也不拼错
        var winnerMargin = 0.5
        /// 赢家自己的错配占比上限。固定导航栏会让真偏移也有 20% 左右的行全错，留到这
        var maxWinnerMismatch: Double = 0.25
        /// 错配占比不超过这个就算「几乎没错」，不用再和第二名比
        var nearPerfectMismatch: Double = 0.02
        /// 重叠区里前景像素至少要占这个比例，否则不评这个偏移（重叠只剩几行时前景极少，
        /// 几条线碰巧对上就是「零错配」——2026-12-24 实锤：真偏移 94 重叠 106 行、前景 294 像素，
        /// 被固定的 400 像素门槛否掉，3.6% 错配的假偏移 −26 成了赢家）
        var minForegroundRatio: Double = 0.005
        /// 除此之外至少要有这么多前景像素
        var minForegroundPixels = 60
        /// 整帧的前景像素至少占这个比例，否则是纯色页，不比（见 estimate 里的帧级门槛）
        var minFrameForegroundRatio: Double = 0.005
        /// 整帧前景像素的绝对下限。只有十来行一小块内容（~400 像素）时偏移 0 会「赢」——
        /// 别的偏移前景太少被否，只剩它。证据这么少不该下结论
        var minFrameForegroundPixels = 600
        /// 重叠区里至少要有这么多个有纹理的行才敢比（极小选区也不至于拿两三行下结论）
        var minVoterRows = 24
        /// 粗搜留下多少个候选去精搜
        var candidateCount = 12
        /// 上次偏移附近搜多大范围。平滑滚动时步长会变（29→30→0），±2 不够
        var hintRadius = 8
        /// 偏移不小于这个数时才把「两帧同位置同内容的行」当固定栏跳过
        var minFixedOffset = 12
    }

    /// 一个候选偏移的匹配结果
    struct Match: Equatable {
        let offset: Int
        /// 对不上的前景像素数
        let mismatched: Int
        /// 参与比对的前景像素总数
        let foreground: Int
        var mismatchRatio: Double { foreground > 0 ? Double(mismatched) / Double(foreground) : 1 }
    }

    /// 一次估计的完整结果：滚了多少，以及两帧之间固定不动的栏有多高
    struct Estimate: Equatable {
        let offset: Int
        let fixedTop: Int
        let fixedBottom: Int
    }

    /// - Parameters:
    ///   - previous: 锚点帧（上一帧对得上的那一帧）
    ///   - current: 刚截到的帧
    ///   - hint: 上一次的偏移。只是候选之一，要和全量搜索的最佳比
    /// - Returns: 滚动量（像素，向下为正），判断不了返回 nil
    static func estimate(previous: GrayImage, current: GrayImage,
                         hint: Int? = nil, config: Config = Config()) -> Int? {
        measure(previous: previous, current: current, hint: hint, config: config)?.offset
    }

    /// 同 estimate，但把固定栏的高度一起交出来——拼接器切新行时要绕开底部固定栏
    /// （吸底栏留在「最后一帧的底部」，直接取最后 offset 行会把栏拼进长图）
    static func measure(previous: GrayImage, current: GrayImage,
                        hint: Int? = nil, config: Config = Config()) -> Estimate? {
        guard previous.width == current.width, previous.height == current.height,
              previous.width > 8, previous.height > 8 else { return nil }

        let width = previous.width
        let height = previous.height
        let usable = width - ignoreRightCount(width: width, config: config)
        guard usable >= 4 else { return nil }

        // 每一行的背景灰度（众数），算一次反复用
        let prevBg = backgrounds(of: previous, usable: usable)
        let curBg = backgrounds(of: current, usable: usable)
        // 固定栏：从顶部 / 底部数「两帧同行号内容相同」的行，上限 1/3（再大就是真没动）
        let (fixedTop, fixedBottom) = fixedBands(previous: previous, current: current, usable: usable, config: config)

        // 帧级门槛：整帧前景像素占比太低就是纯色页，别往下算了。
        // 没有这一条，两帧几乎全白时偏移 0 会「赢」——别的偏移前景太少被否，只剩它
        // （testMostlyBlankFrame / testReturnsNilOnBlankFrames 实测）
        let prevForeground = foregroundCount(of: previous, backgrounds: prevBg, usable: usable, config: config)
        let curForeground = foregroundCount(of: current, backgrounds: curBg, usable: usable, config: config)
        let framePixels = Double(height * usable)
        guard prevForeground >= config.minFrameForegroundPixels,
              curForeground >= config.minFrameForegroundPixels,
              Double(prevForeground) >= framePixels * config.minFrameForegroundRatio,
              Double(curForeground) >= framePixels * config.minFrameForegroundRatio else { return nil }

        // 同一个偏移只评一次；记住前两名
        var seen = Set<Int>()
        var first: Match?
        var second: Match?
        func consider(_ candidate: Int) {
            guard !seen.contains(candidate) else { return }
            seen.insert(candidate)
            guard let m = verify(candidate, previous: previous, current: current, prevBg: prevBg, curBg: curBg,
                                 usable: usable, fixedTop: fixedTop, fixedBottom: fixedBottom, config: config) else { return }
            if let f = first, !Self.beats(m, f) {
                if second == nil || Self.beats(m, second!) { second = m }
                return
            }
            second = first
            first = m
        }

        // 上次偏移附近：滚动是连续的，这一步多半在上一步附近，也多半在「停住」（0）附近——
        // 减速、停顿、反向都从这里经过。**窗口以 0 和 hint 为两端**，两边都评，选错配最少的；
        // 只看 hint 一侧的话，往回滚之后再往下，周期性内容会在 hint 那侧找到「近乎完美」的
        // 假匹配（2026-12-24 实锤：−29 之后滚 +29，被判成 −31 = 29 − 60）
        if let hint {
            let lo = min(0, hint) - config.hintRadius
            let hi = max(0, hint) + config.hintRadius
            var local: Match?
            for candidate in lo...hi {
                guard let m = verify(candidate, previous: previous, current: current, prevBg: prevBg, curBg: curBg,
                                      usable: usable, fixedTop: fixedTop, fixedBottom: fixedBottom, config: config) else { continue }
                if local == nil || beats(m, local!) { local = m }
            }
            if let local, local.mismatchRatio <= config.nearPerfectMismatch {
                return Estimate(offset: local.offset, fixedTop: fixedTop, fixedBottom: fixedBottom)
            }
        }

        // 没有历史、或历史附近找不到近乎完美的：全量搜。
        // 粗搜：抽列后的窄图上对每个偏移算 Match，按错配排序留候选。
        // **必须抽列、不能平均**：横向平均会把 2px 的竖线稀释掉（时间轴 / 表格线）
        let step = max(1, usable / config.reducedWidth)
        let narrowPrev = sampleColumns(previous, usable: usable, step: step)
        let narrowCur = sampleColumns(current, usable: usable, step: step)
        let narrowBgPrev = backgrounds(of: narrowPrev, usable: narrowPrev.width)
        let narrowBgCur = backgrounds(of: narrowCur, usable: narrowCur.width)
        // 窄图上前景像素少，绝对门槛按比例降；比例门槛不用动
        var narrowConfig = config
        narrowConfig.minForegroundPixels = max(20, config.minForegroundPixels / step)
        narrowConfig.minVoterRows = max(8, config.minVoterRows / 2)

        let minOffset = -(height - narrowConfig.minVoterRows)
        let maxOffset = height - narrowConfig.minVoterRows
        var scored: [Match] = []
        scored.reserveCapacity(maxOffset - minOffset + 1)
        for offset in minOffset...maxOffset {
            if let m = verify(offset, previous: narrowPrev, current: narrowCur,
                              prevBg: narrowBgPrev, curBg: narrowBgCur,
                              usable: narrowPrev.width, fixedTop: fixedTop, fixedBottom: fixedBottom, config: narrowConfig) {
                scored.append(m)
            }
        }

        // 错配最少的几个候选，各带邻域到原图上精搜
        let promising = scored.sorted { beats($0, $1) }.prefix(config.candidateCount)
        for entry in promising {
            for candidate in neighbourhood(entry.offset, radius: 2) { consider(candidate) }
        }

        // 赢家要明确：要明显好于第二名，或者自己几乎没错。
        // 周期性内容（时间轴、等高表格行）下几个偏移都能对上一部分，分不出胜负就返回 nil
        func finish(_ winner: Match) -> Estimate? {
            guard winner.mismatchRatio <= config.maxWinnerMismatch else { return nil }
            return Estimate(offset: winner.offset, fixedTop: fixedTop, fixedBottom: fixedBottom)
        }
        guard let winner = first else { return nil }
        if let runnerUp = second {
            // 要么比第二名好一大截，要么自己本来就几乎没错
            let allowed = max(runnerUp.mismatchRatio * config.winnerMargin, config.nearPerfectMismatch)
            guard winner.mismatchRatio <= allowed else { return nil }
        }
        return finish(winner)
    }

    /// m 要赢 b：错配占比小的赢；一样再比前景多的（证据更足）
    private static func beats(_ m: Match, _ b: Match) -> Bool {
        if m.mismatchRatio != b.mismatchRatio { return m.mismatchRatio < b.mismatchRatio }
        return m.foreground > b.foreground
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

    /// 每一行的背景灰度：该行 256 级直方图的众数（精确值）。
    /// 以前用 16 级桶的中心 +8：纯白 255 落在最后一桶，背景算成 248，偏 7 ≥ 阈值 6，
    /// 整帧每个像素都成了「前景」——纯色页的帧级门槛形同虚设（testReturnsNilOnBlankFrames 实测）
    private static func backgrounds(of image: GrayImage, usable: Int) -> [Int] {
        var out = [Int](repeating: 128, count: image.height)
        for y in 0..<image.height {
            var hist = [Int](repeating: 0, count: 256)
            let base = y * image.width
            var x = 0
            while x < usable {
                hist[Int(image.pixels[base + x])] += 1
                x += 2
            }
            var best = 0
            for i in 1..<256 where hist[i] > hist[best] { best = i }
            out[y] = best
        }
        return out
    }

    /// 整帧有多少前景像素（偏离该行背景的）
    private static func foregroundCount(of image: GrayImage, backgrounds: [Int], usable: Int, config: Config) -> Int {
        var n = 0
        for y in 0..<image.height {
            let base = y * image.width
            let bg = backgrounds[y]
            var x = 0
            while x < usable {
                if abs(Int(image.pixels[base + x]) - bg) >= Int(config.textureThreshold) { n += 1 }
                x += 2
            }
        }
        return n * 2
    }

    /// 固定栏的高度（顶部, 底部）：两帧里**同一个行号**的内容逐像素一样的行，从顶部 / 底部
    /// 各数到第一行不同的为止，各封顶 1/3 帧高。
    ///
    /// 两帧同位置几乎全相同（> 40% 的行）就不认固定栏：那是「没滚动」，或者时间轴那种
    /// 每行都一样（竖线 + 白）的稀疏页面——那种「相同」不是因为不滚动，跳掉它就把横线全丢了
    /// （2026-12-24 合成时间轴实锤：fixedBottom 数到上限，29 被判成 −31）。
    /// 固定导航栏的场景是「一小段相同 + 大段不同」，才该跳。
    ///
    /// 「几乎全相同」时，实心的 / 带文字的栏照样要认（顶栏 + 底栏加起来过 40% 的页面，
    /// 不认的话底栏会被拼进长图）；只有「一行行都长一样」的稀疏页面（时间轴的竖线 + 留白）才不认
    ///
    /// **底部只认到最里面一条「有内容」的行为止**：栏自己的留白以内、紧贴着栏的内容留白
    /// 在两帧里都是「相同」的空白行，分不出是谁的——当成栏切掉就会丢内容里的空白间距，
    /// 留给下一帧则只是在长图里多出几行和背景同色的空白。取后者
    private static func fixedBands(previous: GrayImage, current: GrayImage, usable: Int, config: Config) -> (Int, Int) {
        let limit = previous.height / 3
        func sameRow(_ y: Int) -> Bool {
            let pa = y * previous.width, pb = y * current.width
            var x = 0
            while x < usable {
                if abs(Int(previous.pixels[pa + x]) - Int(current.pixels[pb + x])) > config.pixelTolerance { return false }
                x += 2
            }
            return true
        }
        // 整帧的主背景色（众数）：「实心的栏」= 大半像素都偏离它
        var hist = [Int](repeating: 0, count: 256)
        for image in [previous, current] {
            var y = 0
            while y < image.height {
                var x = 0
                while x < usable {
                    hist[Int(image.pixels[y * image.width + x])] += 1
                    x += 2
                }
                y += 4
            }
        }
        var dominant = 0
        for i in 1..<256 where hist[i] > hist[dominant] { dominant = i }
        // 「有内容」的行：在任一帧里，大半像素偏离整帧背景（实心的栏），
        // 或偏离自己这行背景的像素够多（带文字 / 边线的栏）。
        // 时间轴那种一行里只有 2px 竖线的留白行两种都不算
        let threshold = Int(config.textureThreshold)
        func contentRow(_ y: Int) -> Bool {
            for image in [previous, current] {
                let base = y * image.width
                var offDominant = 0, total = 0
                var hist = [Int](repeating: 0, count: 256)
                var x = 0
                while x < usable {
                    let v = Int(image.pixels[base + x])
                    hist[v] += 1
                    if abs(v - dominant) >= threshold { offDominant += 1 }
                    total += 1
                    x += 2
                }
                if offDominant * 2 >= total { return true }
                var mode = 0
                for i in 1..<256 where hist[i] > hist[mode] { mode = i }
                var textured = 0
                x = 0
                while x < usable {
                    if abs(Int(image.pixels[base + x]) - mode) >= threshold { textured += 1 }
                    x += 2
                }
                // 抽样每 2 列取 1 个：4 个采样 = 8 像素
                if textured >= 4 { return true }
            }
            return false
        }
        var top = 0
        while top < limit && sameRow(top) { top += 1 }
        var run = 0
        while run < limit && sameRow(previous.height - 1 - run) { run += 1 }
        var bottom = 0
        for k in 0..<run where contentRow(previous.height - 1 - k) { bottom = k + 1 }
        var sameRows = 0
        for y in top..<(previous.height - run) where sameRow(y) { sameRows += 1 }
        let sameFraction = Double(top + run + sameRows) / Double(previous.height)
        guard sameFraction > 0.4 else { return (top, bottom) }
        var realTop = 0
        for y in 0..<top where contentRow(y) { realTop = y + 1 }
        return (realTop, bottom)
    }

    /// 横向抽列成窄图：每 `step` 列取 1 列原像素（不平均，细线不会被稀释）
    private static func sampleColumns(_ image: GrayImage, usable: Int, step: Int) -> GrayImage {
        let outWidth = max(1, (usable + step - 1) / step)
        var out = [UInt8](repeating: 0, count: outWidth * image.height)
        for y in 0..<image.height {
            let src = y * image.width
            let dst = y * outWidth
            for ox in 0..<outWidth {
                out[dst + ox] = image.pixels[src + min(ox * step, usable - 1)]
            }
        }
        return GrayImage(width: outWidth, height: image.height, pixels: out)
    }

    /// 偏移 offset 下，previous 的 [offset, height) 对齐 current 的 [0, height-offset)（offset ≥ 0）；
    /// 负偏移时反过来。返回 (prev 起始行, cur 起始行, 重叠行数)
    private static func alignment(offset: Int, height: Int) -> (prevStart: Int, curStart: Int, rows: Int) {
        offset >= 0 ? (offset, 0, height - offset) : (0, -offset, height + offset)
    }

    /// 在图上校验一个候选偏移：对齐后数错配的前景像素。不过线返回 nil
    private static func verify(_ offset: Int, previous: GrayImage, current: GrayImage,
                               prevBg: [Int], curBg: [Int], usable: Int,
                               fixedTop: Int, fixedBottom: Int, config: Config) -> Match? {
        let align = alignment(offset: offset, height: previous.height)
        guard align.rows >= config.minVoterRows else { return nil }
        // 固定导航栏 / 底栏：两帧里位置一样、内容一样，只有偏移够大时才可信（偏移 0 时所有行都「相同」）。
        // 它们在任何偏移下都对不上，是常量噪声，不算进错配（wayscrollshot fixed.rs 的做法）
        let skipFixed = abs(offset) >= config.minFixedOffset
        var mismatched = 0
        var foreground = 0
        var countedRows = 0
        for i in 0..<align.rows {
            let prevRow = align.prevStart + i
            let curRow = align.curStart + i
            if skipFixed && (prevRow < fixedTop || curRow < fixedTop
                             || prevRow >= previous.height - fixedBottom || curRow >= current.height - fixedBottom) { continue }
            countedRows += 1
            let pa = prevRow * previous.width
            let pb = curRow * current.width
            let bgA = prevBg[prevRow], bgB = curBg[curRow]
            for x in 0..<usable {
                let va = Int(previous.pixels[pa + x]), vb = Int(current.pixels[pb + x])
                // 只看前景：背景对背景不算（否则稀疏页面每个偏移都「完美匹配」）。
                // **偏离任一侧的背景都算前景**：横线占了一行的大半时，横线自己成了那行的「众数背景」，
                // 对面的白就被当成「背景对背景」跳掉——错位对齐的两条横线于是零错配
                // （2026-12-24 合成时间轴实锤：−31 被判成 0 错配）
                let t = Int(config.textureThreshold)
                let isForeground = abs(va - bgA) >= t || abs(vb - bgA) >= t || abs(va - bgB) >= t || abs(vb - bgB) >= t
                guard isForeground else { continue }
                foreground += 1
                if abs(va - vb) > config.pixelTolerance { mismatched += 1 }
            }
        }
        guard countedRows >= config.minVoterRows else { return nil }
        let total = countedRows * usable
        guard foreground >= config.minForegroundPixels,
              Double(foreground) >= Double(total) * config.minForegroundRatio else { return nil }
        return Match(offset: offset, mismatched: mismatched, foreground: foreground)
    }
}
