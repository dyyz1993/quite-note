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
    /// 处理完一帧回调（queue 上）
    var onSnapshot: ((Snapshot) -> Void)?
    /// 空闲了，可以再喂一帧（queue 上）。控制器用它驱动循环
    var onIdle: (() -> Void)?

    /// - Parameter pixelScale: 屏幕的倍率（每点几个像素）。估计器里按点数让开滚动条，要知道这个
    func prepare(width: Int, frameHeight: Int, pixelScale: Double = 1) {
        queue.async { [weak self] in
            var config = ScrollOffsetEstimator.Config()
            config.pixelsPerPoint = pixelScale
            self?.stitcher = ScrollStitcher(width: width, frameHeight: frameHeight, config: config)
            self?.processedFrames = 0
            self?.isProcessing = false
            self?.stopped = false
            self?.onIdle?()
        }
    }

    /// 取一帧来处理。引擎的「取走即清」保证了不会重复处理同一帧
    func processNext(from engine: ScrollCaptureEngine) {
        queue.async { [weak self] in
            guard let self, !self.stopped, !self.isProcessing, let stitcher = self.stitcher else { return }
            self.isProcessing = true
            defer { self.isProcessing = false }
            guard let frame = engine.takeLatestFrame(),
                  let (gray, rgba) = ScrollFrameConverter.convert(frame) else {
                self.onIdle?()
                return
            }
            var s = stitcher
            let outcome = s.push(gray: gray, colorBytes: rgba)
            self.stitcher = s
            self.processedFrames += 1
            // 出事现场：判了「往回」或「跟丢」就把最近 24 帧存下来（没设 dumpDir 时是空操作）。
            // 页面匀速往下滚时不该出现「往回」——出现了就是估计器选错了，要拿真帧看
            switch outcome {
            case .scrolledBack:
                engine.dumpRecentFrames(reason: "scrolledback")
            case .lost:
                // 连续跟丢的第 1、11、21…帧各存一次现场（只存第一次的话，存到的往往是页面
                // 刚加载时切换动画的那几帧，真正滚动时为什么丢看不到——2026-12-24 实测）
                if (self.stitcher?.consecutiveLost ?? 0) % 10 == 1 {
                    engine.dumpRecentFrames(reason: "lost")
                }
            default:
                break
            }
            // 每帧一行：拼没拼上、长了多少。排查「滚了但长图没变长」就靠它
            DiagnosticCenter.info("ScrollCapture", String(format: "帧 %d → %@，长图 %dpx，锚点顶 %d，连续跟丢 %d，底栏 %d",
                                                          self.processedFrames, Self.describe(outcome), s.stitchedHeight,
                                                          s.cursorTop, s.consecutiveLost, s.lastFooter))
            let snapshot = Snapshot(
                stitchedHeight: s.stitchedHeight,
                cursorFraction: outcome == .lost ? nil : s.cursorFraction,
                isLost: outcome == .lost,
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
