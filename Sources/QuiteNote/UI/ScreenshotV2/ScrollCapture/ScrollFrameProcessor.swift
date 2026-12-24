import Foundation
import CoreGraphics

/// 帧处理器：拥有 Stitcher，在自己的串行队列上吃帧、出快照。
///
/// 从控制器里拆出来是为了线程边界干净：这个类不是 MainActor，Stitcher 是它的私有状态，
/// 所有读写都在 queue 上——控制器（MainActor）从不直接碰 Stitcher。
/// 结束时来要成品图，也是到 queue 上拿。
@available(macOS 14.0, *)
final class ScrollFrameProcessor {

    struct Snapshot: Sendable {
        var stitchedHeight: Int
        var cursorFraction: CGFloat?
        var isLost: Bool
        var isFull: Bool
        var frames: Int
    }

    private let queue = DispatchQueue(label: "com.quitenote.scrollcapture.process", qos: .userInitiated)
    private var stitcher: ScrollStitcher?
    private var processedFrames = 0
    private var isProcessing = false
    private var stopped = false
    /// 跟丢之后一次尝试至少歇多久（秒）；再按这次尝试花的时间乘 `lostCooldownFactor`
    static let lostCooldownMinimum: CFTimeInterval = 0.1
    static let lostCooldownFactor: CFTimeInterval = 4
    /// 歇着的时候隔多久看一眼到点没有（不取帧）
    static let lostCooldownPoll: TimeInterval = 0.05

    /// 处理完一帧回调（queue 上）：控制器用它驱动循环——处理期间来的帧别漏掉
    var onSnapshot: ((Snapshot) -> Void)?
    /// 跟丢之后，到这个时间点之前不再碰帧源（queue 上）。见 lostCooldown
    private var lostCooldownUntil: CFAbsoluteTime = 0
    /// 时钟（queue 上读）。单测换成假的，降频的判定就是确定的
    var now: () -> CFAbsoluteTime = { CFAbsoluteTimeGetCurrent() }
    /// 「空了，可以再喂一帧」（queue 上）。**只在处理完一帧之后叫**；取不到帧时不叫——
    /// 以前取不到也叫，控制器立刻再喂、又取不到、又叫，整个会话都在空转，吃掉约一个核，
    /// 画面静止时也一样（2026-12-24 发布前审查实锤）。新帧到了由引擎的 onFrame 叫控制器来喂
    var onIdle: (() -> Void)?

    func prepare(width: Int, frameHeight: Int, pixelScale: Double = 1) {
        queue.async { [weak self] in
            var config = ScrollOffsetEstimator.Config()
            config.pixelsPerPoint = pixelScale
            self?.stitcher = ScrollStitcher(width: width, frameHeight: frameHeight, config: config)
            self?.processedFrames = 0
            self?.isProcessing = false
            self?.stopped = false
            self?.lostCooldownUntil = 0
            self?.onIdle?()
        }
    }

    /// 取一帧来处理。帧源的「取走即清」保证了不会重复处理同一帧
    func processNext(from source: ScrollFrameSource) {
        queue.async { [weak self] in
            guard let self, !self.stopped, !self.isProcessing, let stitcher = self.stitcher else { return }
            // 跟丢期间降频（2026-12-24 云机实锤：选区下面有动画 / 视频时每一帧都全量搜，处理队列一直满的、
            // 吃掉一个核，可这时候反正什么都拼不上）。一次尝试花了多久，接下来至少空它的四倍再试，
            // 最多占两成 CPU；帧留在槽里不动，到时候再来取（中间来了新帧就取最新的）
            if stitcher.isLost, self.now() < self.lostCooldownUntil {
                self.queue.asyncAfter(deadline: .now() + Self.lostCooldownPoll) { [weak self] in self?.processNext(from: source) }
                return
            }
            let started = self.now()
            guard let frame = source.takeLatestFrame() else { return }   // 没帧：等引擎通知，不空转
            self.isProcessing = true
            defer { self.isProcessing = false }
            guard let (gray, rgba) = ScrollFrameConverter.convert(frame) else { return }
            var s = stitcher
            let outcome = s.push(gray: gray, colorBytes: rgba)
            if s.isLost {
                self.lostCooldownUntil = self.now() + max(Self.lostCooldownMinimum, (self.now() - started) * Self.lostCooldownFactor)
            }
            self.stitcher = s
            self.processedFrames += 1
            // 出事现场：判了「往回」或「跟丢」就把最近 24 帧存下来（没设 dumpDir 时是空操作）。
            // 页面匀速往下滚时不该出现「往回」——出现了就是估计器选错了，要拿真帧看
            switch outcome {
            case .scrolledBack:
                source.dumpRecentFrames(reason: "scrolledback")
            case .lost:
                // 连续跟丢的第 1、11、21…帧各存一次现场（只存第一次的话，存到的往往是页面
                // 刚加载时切换动画的那几帧，真正滚动时为什么丢看不到——2026-12-24 实测）
                if s.consecutiveLost % 10 == 1 {
                    source.dumpRecentFrames(reason: "lost")
                }
            default:
                break
            }
            // 每帧一行：拼没拼上、长了多少。排查「滚了但长图没变长」就靠它
            DiagnosticCenter.info("ScrollCapture", String(format: "帧 %d → %@，长图 %dpx，锚点顶 %d，连续跟丢 %d，底栏 %d",
                                                          self.processedFrames, Self.describe(outcome), s.stitchedHeight,
                                                          s.cursorTop, s.consecutiveLost, s.lastFooter))

            // 绿框跟拼接器的 3 帧迟滞走（偶发一帧对不上不闪）。以前看的是「这一帧的结果」，
            // 一帧对不上绿框就消失、提示「跟丢」（2026-12-24 发布前审查实锤）
            let snapshot = Snapshot(
                stitchedHeight: s.stitchedHeight,
                cursorFraction: s.isLost ? nil : s.cursorFraction,
                isLost: s.isLost,
                isFull: outcome == .limitReached,
                frames: self.processedFrames)
            self.onSnapshot?(snapshot)
            self.onIdle?()
        }
    }

    nonisolated private static func describe(_ outcome: ScrollStitcher.Outcome) -> String {
        switch outcome {
        case .appended(let n): return "追加 \(n) 行"
        case .idle: return "没动"
        case .scrolledBack(let n): return "往回 \(n) 行"
        case .restarted: return "滚到起点上方，从这一帧重新开始"
        case .lost: return "跟丢"
        case .limitReached: return "到上限"
        }
    }

    /// 结束：拿出成品图，清掉状态。完成后在 completion 里交图（queue 上）
    func finish(completion: @escaping (CGImage?, Int) -> Void) {
        queue.async { [weak self] in
            guard let self else { completion(nil, 0); return }
            self.stopped = true
            let image = self.stitcher?.makeImage()
            let frames = self.processedFrames
            self.stitcher = nil
            completion(image, frames)
        }
    }

    func cancel() {
        queue.async { [weak self] in
            self?.stopped = true
            self?.stitcher = nil
        }
    }

    /// 预览缩略图（queue 上算完回调）
    func preview(maxHeight: Int, completion: @escaping (CGImage?) -> Void) {
        queue.async { [weak self] in
            completion(self?.stitcher?.makePreview(maxHeight: maxHeight))
        }
    }
}
