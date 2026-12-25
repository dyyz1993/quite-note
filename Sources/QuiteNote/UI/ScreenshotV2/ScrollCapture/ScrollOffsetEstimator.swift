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
        /// 右边忽略多宽（单位是点）：overlay 滚动条的位置。macOS 26 的浮动滚动条是约 24pt 宽的滑块，
        /// 左侧还有约 65pt 的柔和阴影，滑块一动阴影跟着动——连阴影一起让开。
        /// 是固定的点数、不随选区宽度变：按比例算的话窄选区够用、宽选区就不够
        var ignoreRightPoints: Double = 96
        /// 每个点几个像素（屏幕的倍率，Retina 是 2）。由拼接器按实际的屏传进来
        var pixelsPerPoint: Double = 1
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
        /// 粗搜最多比多少行（隔行抽，选区再高也不至于一帧几亿次的比较）。精搜不抽
        var coarseMaxRows = 400
        /// 精排之后再到原图上定名次的名额。以前十几个候选各带邻域（约 60 个偏移）全在原图上评，
        /// Retina 上一帧 3000 行的选区每个偏移就是 3000 × 2000 次比较（2026-12-24 审查）
        var finalistCount = 6
        /// 隔几行比一行。粗搜用，别的都是 1
        var rowStep = 1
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
        /// 从最底边往上数，连续有多少行是清一色的纯色行（拼接器判断「底栏是长高了还是旁边贴着空白」用）
        var bottomUniformRows: Int = 0
        /// 只看当前帧：底部连续有多少行「整行一个颜色、且不是页面背景」——刚冒出来的吸底栏。
        /// 它盖住了和上一帧重叠的内容，比对时要把这些行跳过（见 fixedBands 里的 newBar）
        var newBarRows: Int = 0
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
        // 固定栏：从顶部 / 底部数「两帧同行号内容相同」的行，封顶半帧（再大就是真没动）
        let bands = fixedBands(previous: previous, current: current, usable: usable, config: config)
        let fixedTop = bands.top, fixedBottom = bands.bottom
        let newBar = bands.newBar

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

        // 横向抽列成窄图：每 `step` 列取 1 列原像素（不平均，细线不会被稀释）
        let step = max(1, usable / config.reducedWidth)
        let narrowPrev = sampleColumns(previous, usable: usable, step: step)
        let narrowCur = sampleColumns(current, usable: usable, step: step)
        let narrowBgPrev = backgrounds(of: narrowPrev, usable: narrowPrev.width)
        let narrowBgCur = backgrounds(of: narrowCur, usable: narrowCur.width)
        // 窄图上前景像素少，绝对门槛按比例降；比例门槛不用动
        var narrowConfig = config
        narrowConfig.minForegroundPixels = max(20, config.minForegroundPixels / step)
        narrowConfig.minVoterRows = max(8, config.minVoterRows / 2)
        narrowConfig.rowStep = 1
        // 粗搜另隔行抽：选区再高，每个候选最多比 coarseMaxRows 行
        var coarseConfig = narrowConfig
        coarseConfig.rowStep = max(1, height / config.coarseMaxRows)

        // 同一个偏移只评一次；记住前两名
        var seen = Set<Int>()
        var first: Match?
        var second: Match?
        func consider(_ candidate: Int) {
            guard !seen.contains(candidate) else { return }
            seen.insert(candidate)
            guard let m = verify(candidate, previous: previous, current: current, prevBg: prevBg, curBg: curBg,
                                 usable: usable, fixedTop: fixedTop, fixedBottom: fixedBottom, newBar: newBar, config: config) else { return }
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
        //
        // 整个窗口先在窄图上评（像素是原图的 1/step），最好的那一个才到原图上确认。以前窗口里每个
        // 候选都在原图上评：稳稳地滚的时候每帧也是几十个候选 × 整帧像素（2026-12-24 审查）。
        // 窄图上挑的和原图上挑的偶尔不是同一个：挑错了 confirm 不过，照常走下面的全量搜，结论不受影响
        if let hint {
            let lo = min(0, hint) - config.hintRadius
            let hi = max(0, hint) + config.hintRadius
            var local: Match?
            for candidate in lo...hi {
                guard let m = verify(candidate, previous: narrowPrev, current: narrowCur, prevBg: narrowBgPrev, curBg: narrowBgCur,
                                      usable: narrowPrev.width, fixedTop: fixedTop, fixedBottom: fixedBottom, newBar: newBar, config: narrowConfig) else { continue }
                if local == nil || beats(m, local!) { local = m }
            }
            if let local, let confirmed = verify(local.offset, previous: previous, current: current, prevBg: prevBg, curBg: curBg,
                                                 usable: usable, fixedTop: fixedTop, fixedBottom: fixedBottom, newBar: newBar, config: config),
               confirmed.mismatchRatio <= config.nearPerfectMismatch {
                return Estimate(offset: confirmed.offset, fixedTop: fixedTop, fixedBottom: fixedBottom, bottomUniformRows: bands.bottomUniformRows,
                                newBarRows: bands.newBar)
            }
        }

        // 没有历史、或历史附近找不到近乎完美的：全量搜。
        // 粗搜：抽列 + 隔行的图上对每个偏移算 Match，按错配排序留候选。
        // **必须抽列、不能平均**：横向平均会把 2px 的竖线稀释掉（时间轴 / 表格线）
        let minOffset = -(height - narrowConfig.minVoterRows)
        let maxOffset = height - narrowConfig.minVoterRows
        var scored: [Match] = []
        scored.reserveCapacity(maxOffset - minOffset + 1)
        for offset in minOffset...maxOffset {
            if let m = verify(offset, previous: narrowPrev, current: narrowCur,
                              prevBg: narrowBgPrev, curBg: narrowBgCur,
                              usable: narrowPrev.width, fixedTop: fixedTop, fixedBottom: fixedBottom, newBar: newBar, config: coarseConfig) {
                scored.append(m)
            }
        }

        // 错配最少的几个候选，各带邻域先回到不隔行的窄图上精排（候选多、窄图便宜），
        // 排在前 finalistCount 名的才到原图上定名次
        var narrowed: [Match] = []
        var seenNarrow = Set<Int>()
        for entry in scored.sorted { beats($0, $1) }.prefix(config.candidateCount) {
            for candidate in neighbourhood(entry.offset, radius: 2) where seenNarrow.insert(candidate).inserted {
                if let m = verify(candidate, previous: narrowPrev, current: narrowCur,
                                  prevBg: narrowBgPrev, curBg: narrowBgCur,
                                  usable: narrowPrev.width, fixedTop: fixedTop, fixedBottom: fixedBottom, newBar: newBar, config: narrowConfig) {
                    narrowed.append(m)
                }
            }
        }
        for entry in narrowed.sorted { beats($0, $1) }.prefix(config.finalistCount) { consider(entry.offset) }

        // 赢家要明确：要明显好于第二名，或者自己几乎没错。
        // 周期性内容（时间轴、等高表格行）下几个偏移都能对上一部分，分不出胜负就返回 nil
        func finish(_ winner: Match) -> Estimate? {
            guard winner.mismatchRatio <= config.maxWinnerMismatch else { return nil }
            return Estimate(offset: winner.offset, fixedTop: fixedTop, fixedBottom: fixedBottom, bottomUniformRows: bands.bottomUniformRows,
                            newBarRows: bands.newBar)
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

    /// 最多让掉四分之一：再窄的选区也得留够比对的像素
    /// （云机选区 420pt：让 96pt = 23%；时间轴那种横线一直伸到右边的页面，再多丢就分不出偏移了）
    private static func ignoreRightCount(width: Int, config: Config) -> Int {
        min(width / 4, max(4, Int(config.ignoreRightPoints * config.pixelsPerPoint)))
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

    /// 一帧顶部这几行是不是一片空白（没有内容）。
    /// 滚动截图里用来区分「页面顶端的橡皮筋回弹」（内容上方露出的是一片背景）和
    /// 「真的滚到了起点上面的内容里」——前者不该让长图重新开始、顶部多出一条空白
    static func topRowsAreBlank(_ image: GrayImage, rows: Int, config: Config = Config()) -> Bool {
        guard rows > 0 else { return true }
        let usable = image.width - ignoreRightCount(width: image.width, config: config)
        let tolerance = Int(config.textureThreshold) * 2
        for y in 0..<min(rows, image.height) {
            let base = y * image.width
            var hist = [Int](repeating: 0, count: 256)
            var x = 0
            while x < usable {
                hist[Int(image.pixels[base + x])] += 1
                x += 2
            }
            let mode = (0..<256).max { hist[$0] < hist[$1] } ?? 0
            var off = 0, total = 0
            x = 0
            while x < usable {
                if abs(Int(image.pixels[base + x]) - mode) > tolerance { off += 1 }
                total += 1
                x += 2
            }
            // 一行里偏离本行背景的像素超过 2% 就算有内容
            if off * 50 > total { return false }
        }
        return true
    }

    /// 「页面背景色」= 给定行范围内的众数。众数之外还有一种数量几乎不相上下的颜色（至少八成）时
    /// 它也算背景（页面背景常常两种颜色交替）。
    /// 只数内容区、不数整帧也不数中间三分之一：实心的栏在整帧里反而可能是众数；一大块深色代码块
    /// 正好在中间时深色成了「背景」，深色的吸底栏就不算栏了（2026-12-24 云机成品实锤：
    /// 像真网页的长文，41 行的底栏量成 11，随后整场跟丢）。第二名那条线也不能松：代码块能占到
    /// 内容区的三四成
    ///
    /// 而且**只数「大半是一个颜色」的行**（留白、斑马行）。照片、噪点这种每一行都没有主色的内容，
    /// 整段的直方图是一把散开的梳子，「众数」只是碰巧多中了两次的那个值——深色照片配深色底栏时
    /// 底栏的颜色离它不到一个阈值，底栏就不算栏了，紧接着真偏移被底栏行扣掉两成多的错配、输给
    /// 假偏移（2026-12-24 单测实锤）。一行有大半主色的都没有时返回空：没有任何颜色算背景，
    /// 实心的行都算栏
    private static func pageBackgrounds(_ images: [GrayImage], usable: Int, from: Int, to: Int, config: Config) -> [Int] {
        var hist = [Int](repeating: 0, count: 256)
        var rowHist = [Int](repeating: 0, count: 256)
        for image in images {
            var y = from
            while y < min(to, image.height) {
                for i in 0..<256 { rowHist[i] = 0 }
                var x = 0
                var samples = 0
                while x < usable {
                    rowHist[Int(image.pixels[y * image.width + x])] += 1
                    samples += 1
                    x += 2
                }
                if let mode = (0..<256).max(by: { rowHist[$0] < rowHist[$1] }), rowHist[mode] * 2 >= samples {
                    for i in 0..<256 { hist[i] += rowHist[i] }
                }
                y += 1
            }
        }
        let first = (0..<256).max { hist[$0] < hist[$1] } ?? 0
        let second = (0..<256).filter { $0 != first }.max { hist[$0] < hist[$1] } ?? first
        return hist[second] * 5 >= hist[first] * 4 ? [first, second] : [first]
    }

    /// 「像栏」的行：大半像素是一种不属于页面背景的颜色（实心的栏），
    /// 或偏离自己这行背景的像素够多（带文字 / 边线的栏）。时间轴那种一行里只有 2px 竖线的留白行两种都不算
    private static func barLook(usable: Int, backgrounds: [Int], config: Config) -> (GrayImage, Int) -> Bool {
        let threshold = Int(config.textureThreshold)
        return { image, y in
            let base = y * image.width
            var offBackground = 0, total = 0
            var rowHist = [Int](repeating: 0, count: 256)
            var x = 0
            while x < usable {
                let v = Int(image.pixels[base + x])
                rowHist[v] += 1
                if backgrounds.allSatisfy({ abs(v - $0) >= threshold }) { offBackground += 1 }
                total += 1
                x += 2
            }
            // 实心：大半像素是背景以外的颜色
            if offBackground * 2 >= total { return true }
            // 带文字 / 边线：偏离自己这行背景的像素够多（抽样每 2 列取 1 个，4 个采样 = 8 像素）
            let mode = (0..<256).max { rowHist[$0] < rowHist[$1] } ?? 0
            var textured = 0
            x = 0
            while x < usable {
                if abs(Int(image.pixels[base + x]) - mode) >= threshold { textured += 1 }
                x += 2
            }
            return textured >= 4
        }
    }

    /// 固定栏的高度（顶部, 底部）：两帧里**同一个行号**的内容逐像素一样的行，从顶部 / 底部
    /// 各数到第一行不同的为止，各封顶半帧高。
    ///
    /// 只认到**最里面一条「像栏」的行**为止。再往里的「相同」行是分不清身份的空白，不算栏：
    /// - 栏自己的留白以内、紧贴着栏的内容留白，在两帧里都是「相同」的空白行。当成栏切掉会丢
    ///   内容里的空白间距；留给下一帧只是多出几行和背景同色的空白。取后者
    /// - 时间轴那种一行里只有 2px 竖线的留白行，每一行都「相同」——以前按「相同的行过 40%」
    ///   整体关掉固定栏来躲它（2026-12-24 实锤：fixedBottom 数到上限，29 被判成 −31），
    ///   现在它本来就不像栏，不需要那条规则
    ///
    private static func fixedBands(previous: GrayImage, current: GrayImage, usable: Int, config: Config)
        -> (top: Int, bottom: Int, bottomUniformRows: Int, newBar: Int) {
        // 封顶半帧：再大的「固定栏」就没有可比的内容了。以前封顶 1/3，240px 的吸顶栏在 520 高的帧里
        // 有 70px 被当成内容去比，真偏移被扣掉三成多的错配（2026-12-24 云机成品实锤：整场跟丢）
        let limit = previous.height / 2
        func sameRow(_ y: Int) -> Bool {
            let pa = y * previous.width, pb = y * current.width
            var x = 0
            while x < usable {
                if abs(Int(previous.pixels[pa + x]) - Int(current.pixels[pb + x])) > config.pixelTolerance { return false }
                x += 2
            }
            return true
        }
        var top = 0
        while top < limit && sameRow(top) { top += 1 }
        var run = 0
        while run < limit && sameRow(previous.height - 1 - run) { run += 1 }

        let backgrounds = pageBackgrounds([previous, current], usable: usable, from: top, to: previous.height - run, config: config)
        let looksLikeBar = barLook(usable: usable, backgrounds: backgrounds, config: config)
        func barRow(_ y: Int) -> Bool {
            looksLikeBar(previous, y) || looksLikeBar(current, y)
        }
        func uniformRow(_ image: GrayImage, _ k: Int) -> Bool {
            let y = image.height - 1 - k
            let base = y * image.width
            let v = Int(image.pixels[base])
            var x = 2
            while x < usable {
                if abs(Int(image.pixels[base + x]) - v) > config.pixelTolerance { return false }
                x += 2
            }
            return true
        }

        // 底栏要切内容，从严：从最底边那一行起连续都是栏，至少 3 行。
        // 「留白行 + 一条分隔线」碰巧在两帧同一位置（刚好滚了整行）不是栏——认了就会切掉内容
        // （2026-12-24 云机成品实锤：只有吸顶栏的页面少了 1px）
        var bottom = 0
        while bottom < run && barRow(previous.height - 1 - bottom) { bottom += 1 }
        if bottom < 3 { bottom = 0 }

        // 顶栏只影响比对（跳过它），从宽：这段相同的行里只要有像栏的行，整段都算
        // （栏顶部有几行透明留白的也认得出来）。全是留白的（时间轴的竖线 + 白）不算
        var realTop = 0
        for y in 0..<top where barRow(y) { realTop = y + 1 }
        var uniform = 0
        while uniform < limit && uniformRow(previous, uniform) && uniformRow(current, uniform) { uniform += 1 }

        // 刚冒出来的吸底栏：只在当前这一帧的底部、整行一个颜色、而且和上一帧同一位置的行不一样。
        // 吸底栏在两帧之间出现、这一帧又滚得比它矮（触控板慢滚就是这样）的话，它盖住了和上一帧
        // 重叠的内容：真偏移处近一半像素对不上，全量搜索会挑一个「只重叠二十来行、恰好都是空白」
        // 的假偏移，一步就错位（2026-12-24 单测实锤）。所以比当前帧时把这些行跳过。
        // 这里不拿「是不是页面背景色」当条件：底栏刚出现时两帧没有「相同的底行」，背景色的统计范围
        // 里混着它自己，背景色分散的页面上它反而成了众数。只认「整行一个颜色」的实心行：文字行不算，
        // 免得时间轴那种细线也被跳掉；封顶三分之一帧高：真正的吸底栏不会更高，
        // 再多的就是一大片同色内容（跳到没有可比的行时，verify 会退回来不跳）。新露出来的空白行也会被
        // 跳过——它们本来就不携带信息
        var newBar = 0
        let newBarLimit = previous.height / 3
        while newBar < newBarLimit && uniformRow(current, newBar)
            && !sameRow(current.height - 1 - newBar) { newBar += 1 }
        return (realTop > 0 ? top : 0, bottom, uniform, newBar)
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
                               fixedTop: Int, fixedBottom: Int, newBar: Int, config: Config) -> Match? {
        let align = alignment(offset: offset, height: previous.height)
        guard align.rows >= config.minVoterRows else { return nil }
        // 当前帧底部要跳过的：两帧共有的固定栏，或者刚冒出来的吸底栏（只在这一帧里）
        let curBottomSkip = max(fixedBottom, newBar)
        // 对齐后数一遍。skip = 跳过两帧里位置一样、内容一样的固定栏
        func count(skip: Bool) -> (mismatched: Int, foreground: Int, rows: Int) {
            var mismatched = 0, foreground = 0, rows = 0
            let t = Int(config.textureThreshold)
            for i in stride(from: 0, to: align.rows, by: config.rowStep) {
                let prevRow = align.prevStart + i
                let curRow = align.curStart + i
                if skip && (prevRow < fixedTop || curRow < fixedTop
                            || prevRow >= previous.height - fixedBottom || curRow >= current.height - curBottomSkip) { continue }
                rows += 1
                let pa = prevRow * previous.width
                let pb = curRow * current.width
                let bgA = prevBg[prevRow], bgB = curBg[curRow]
                for x in 0..<usable {
                    let va = Int(previous.pixels[pa + x]), vb = Int(current.pixels[pb + x])
                    // 只看前景：背景对背景不算（否则稀疏页面每个偏移都「完美匹配」）。
                    // **偏离任一侧的背景都算前景**：横线占了一行的大半时，横线自己成了那行的「众数背景」，
                    // 对面的白就被当成「背景对背景」跳掉——错位对齐的两条横线于是零错配
                    // （2026-12-24 合成时间轴实锤：−31 被判成 0 错配）
                    let isForeground = abs(va - bgA) >= t || abs(vb - bgA) >= t || abs(va - bgB) >= t || abs(vb - bgB) >= t
                    guard isForeground else { continue }
                    foreground += 1
                    if abs(va - vb) > config.pixelTolerance { mismatched += 1 }
                }
            }
            return (mismatched, foreground, rows)
        }

        // 固定导航栏 / 底栏在任何偏移下都对不上，是常量噪声，不算进错配（wayscrollshot fixed.rs 的做法）。
        // 永远跳过，不管偏移多小——吸底栏是不对称的，上一帧的底栏压在当前帧的内容行上，
        // 慢滚时真偏移会被扣掉底栏那么多的错配（2026-12-24 单测实锤）
        var (mismatched, foreground, countedRows) = count(skip: true)
        if countedRows < config.minVoterRows {
            // 跳完没剩几行可比：这是「没滚动」——两帧完全相同时整帧的行都「相同」，带文字的内容行
            // 也像栏。退回来不跳（不跳的话全帧都一样，偏移 0 正好对上）
            (mismatched, foreground, countedRows) = count(skip: false)
        }
        // 换算回不隔行时的行数 / 像素数再比门槛
        guard countedRows * config.rowStep >= config.minVoterRows else { return nil }
        let total = countedRows * usable * config.rowStep
        guard foreground * config.rowStep >= config.minForegroundPixels,
              Double(foreground) >= Double(total) * config.minForegroundRatio else { return nil }
        return Match(offset: offset, mismatched: mismatched, foreground: foreground)
    }
}
