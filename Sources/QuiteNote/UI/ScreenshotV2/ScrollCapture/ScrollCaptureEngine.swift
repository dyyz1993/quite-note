import Foundation
import CoreGraphics
import CoreVideo
import ImageIO
import ScreenCaptureKit

/// 帧源：处理器从这里取「最新的一帧」。引擎实现它；单测给假的
@available(macOS 14.0, *)
protocol ScrollFrameSource: AnyObject {
    /// 取走最新的帧（取走即清）。没有新帧返回 nil
    func takeLatestFrame() -> CGImage?
    /// 出事时把最近几帧存盘（没开诊断时是空操作）
    func dumpRecentFrames(reason: String)
}

/// 滚动截图的采集引擎：SCStream 持续截选区，只留最新一帧。
///
/// 和录屏引擎（V2ScreenRecorderEngine）的区别：那边每一帧都要写进视频，这边只关心
/// 「处理线程空下来的那一刻，屏幕上最新是什么样」——中间的帧丢了也不心疼。
/// 所以回调里只做一件事：把最新的 CVPixelBuffer 存进一个槽，等处理线程来取。取走即清。
///
/// 帧格式选 32BGRA：像素就是 RGBA 字节，直接能往长图缓冲里拷，不用经过 YUV 转换。
/// 光标不截（否则指针会出现在长图里）。
///
/// 线程模型：start/stop 由 MainActor 发起；帧回调在 SCK 的队列上；最新帧的槽用锁保护。
@available(macOS 14.0, *)
final class ScrollCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, ScrollFrameSource {

    struct Parameters {
        let display: SCDisplay
        /// 每屏局部坐标（左上原点、points）的采集区域
        let sourceRect: CGRect
        let pixelWidth: Int
        let pixelHeight: Int
        /// 排除出画面的本应用（预览窗 / 选区框不能被拍进去）
        let excludedApplications: [SCRunningApplication]
    }

    /// 流被系统强制停止（权限撤销 / 菜单栏指示器），主线程回调
    var onForcedStop: (() -> Void)?
    /// 来新帧了（在帧回调的队列上）。只在「刚才没有待取的帧」时叫——已经有一帧等着的话不必再叫。
    /// 处理线程靠它来取帧，不再「取不到就再问」地空转（2026-12-24 发布前审查实锤：
    /// 那样整个会话期间主线程和处理队列都在忙等，画面静止时也一样）
    var onFrame: (() -> Void)?

    private let frameQueue = DispatchQueue(label: "com.quitenote.scrollcapture.frames", qos: .userInitiated)
    private let slotLock = NSLock()
    private var latestBuffer: CVPixelBuffer?
    private var stream: SCStream?
    /// 起流的「这一轮还作数吗」。`startCapture` 的回调可能很晚才回：期间 `stop()` 来过（用户在「启动中」
    /// 就按了 Esc、超时、收尾）的话，它回来后把自己这条流停掉、不留在引擎里——否则是一段没有界面、
    /// 停不掉的采集（录屏 #193 的同款问题，滚动截图 2026-12-24 云机复现：6 个时机里 4 个留下幽灵会话）
    private var startGeneration = 0
    private var startAbandoned = false
    /// 已经认领走、还没来得及停的流（stateLock 保护）
    private var detached: [SCStream] = []
    private let stateLock = NSLock()
    /// 收到过多少帧（诊断：起流后一帧都没来 = 采集没起来）
    private(set) var receivedFrames = 0

    func start(parameters: Parameters) async throws {
        let generation: Int = stateLock.withLock {
            startGeneration += 1
            startAbandoned = false
            return startGeneration
        }
        let filter = SCContentFilter(
            display: parameters.display,
            excludingApplications: parameters.excludedApplications,
            exceptingWindows: []
        )
        let config = SCStreamConfiguration()
        config.sourceRect = parameters.sourceRect
        config.width = parameters.pixelWidth
        config.height = parameters.pixelHeight
        // 30fps：触控板惯性滚动时相邻帧的重叠足够；再高也只是多丢帧
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.queueDepth = 3
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: frameQueue)
        try await stream.startCapture()

        // 回调到达时这一轮已经作废：不留一段没人管的采集。期间又开了新一轮的话，上面一个字段都不碰，
        // 只停自己这条流
        let installed: Bool = stateLock.withLock {
            guard !startAbandoned, generation == startGeneration else { return false }
            self.stream = stream
            return true
        }
        guard installed else {
            try? await stream.stopCapture()
            throw CancellationError()
        }
    }

    func stop() async {
        detach()
        await stopDetached()
    }

    /// 停流的同步那一半：作废正在起的那一轮（它回来后自己把流停掉，见 start），把当前的流**认领走**——
    /// 从这一刻起它送来的帧和报错都不算数（见 isCurrent）。真正停流可以晚点做（stopDetachedSoon）
    func detach() {
        stateLock.withLock {
            startAbandoned = true
            if let stream { detached.append(stream) }
            self.stream = nil
        }
        clearLatestFrame()
        recentLock.withLock { recentFrames.removeAll() }
    }

    /// 停掉认领走的那些流。控制器结束会话时先出结果、再在后台做这一步：stopCapture 在慢机器上要一两秒
    /// （2026-12-24 云机实测：按了 Esc 之后干等 2.1 秒才出结果窗口）。这期间开的新会话装的是另一条流，
    /// 不在 detached 里，不会被这一下停掉
    func stopDetached() async {
        let pending: [SCStream] = stateLock.withLock {
            let list = detached
            detached.removeAll()
            return list
        }
        for stream in pending { try? await stream.stopCapture() }
    }

    /// 诊断用：结束时把成品也存成 PNG（和帧转储同一个开关，没设 dumpDir 时是空操作）。
    /// 云机上验收成品靠它：不用再模拟 ⌘S。PNG 编码放后台队列
    func saveResult(_ image: CGImage, label: String) {
        guard let dumpDir else { return }
        DispatchQueue.global(qos: .utility).async { [dumpDir] in
            let url = dumpDir.appendingPathComponent("\(label)-\(Int(Date().timeIntervalSince1970)).png")
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
                DiagnosticCenter.warning("ScrollCapture", "诊断：成品建不出 PNG 目标 → \(url.path)")
                return
            }
            CGImageDestinationAddImage(destination, image, nil)
            if CGImageDestinationFinalize(destination) {
                DiagnosticCenter.info("ScrollCapture", "诊断：成品已存盘 → \(url.path)")
            } else {
                DiagnosticCenter.warning("ScrollCapture", "诊断：成品写盘失败 → \(url.path)")
            }
        }
    }

    func stopDetachedSoon() {
        Task { [weak self] in await self?.stopDetached() }
    }

    /// 这条流还是当前会话的那条吗。作废的那条（起流后被取消、正在停）还会再送几帧、报几个错，都不算数
    private func isCurrent(_ stream: SCStream) -> Bool {
        stateLock.withLock { self.stream === stream }
    }

    private func clearLatestFrame() {
        slotLock.lock()
        latestBuffer = nil
        slotLock.unlock()
    }

    /// 取走最新的帧（转成 CGImage）。没有新帧返回 nil。处理线程调用
    func takeLatestFrame() -> CGImage? {
        slotLock.lock()
        let buffer = latestBuffer
        latestBuffer = nil
        slotLock.unlock()
        guard let buffer else { return nil }
        if dumpDir != nil { keepRecentFrame(buffer) }
        return Self.image(from: buffer)
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, isCurrent(stream) else { return }
        // 只要完整的帧；屏幕静止时 SCK 会送 .idle / .blank，不携带新内容
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: statusRaw) == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        slotLock.lock()
        let hadPendingFrame = latestBuffer != nil
        latestBuffer = pixelBuffer
        receivedFrames += 1
        slotLock.unlock()
        if !hadPendingFrame { onFrame?() }
    }

    // MARK: - 诊断：最近几帧的原始像素

    /// 诊断用：保留最近 N 帧的原始像素（环形缓冲）。**默认不存也不拷贝**——只有 Dev 包的
    /// UserDefaults 设了 `devScrollFrameDumpDir` 才留，由 `dumpRecentFrames(reason:)` 写出去。
    /// 2026-12-24 定位「长图拼接处重叠」就靠它：合成测试复现不了的问题，拿真帧离线跑估计器才看得见。
    /// 以前不管开没开都每帧拷一份进环形缓冲：2400×1800 的帧常驻约 400MB（审查实锤）
    private static let recentFrameCapacity = 24
    private let recentLock = NSLock()
    private var recentFrames: [(index: Int, data: Data)] = []
    private var recentIndex = 0
    private var dumpDir: URL? = {
        // 只认 Dev 包：不能让一条 defaults 命令就让正式版把原始屏幕帧落盘。
        // 从 UserDefaults 读（Dev 包的 defaults 可以从外部写）：`open` 启动传不了环境变量
        guard Bundle.main.bundleIdentifier == "com.quitenote.app.dev" else { return nil }
        let path = UserDefaults.standard.string(forKey: "devScrollFrameDumpDir") ?? ""
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }()

    /// 把这帧的原始像素按 CVPixelBuffer 的真实行宽拷一份，放进环形缓冲（处理线程调用）
    private func keepRecentFrame(_ buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let bpr = CVPixelBufferGetBytesPerRow(buffer)
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let px = base.assumingMemoryBound(to: UInt8.self)
        var bytes = Data(capacity: w * h * 4)
        for row in 0..<h { bytes.append(px.advanced(by: row * bpr), count: w * 4) }
        recentLock.lock()
        recentIndex += 1
        recentFrames.append((recentIndex, bytes))
        if recentFrames.count > Self.recentFrameCapacity { recentFrames.removeFirst() }
        recentLock.unlock()
    }

    /// 把环形缓冲里的帧存盘。出事时调（比如拼接器判了「往回」而页面其实在匀速往下滚）。
    /// 没设 dumpDir 时是空操作
    func dumpRecentFrames(reason: String) {
        guard let dumpDir else { return }
        recentLock.lock()
        let frames = recentFrames
        recentLock.unlock()
        let dir = dumpDir.appendingPathComponent("\(reason)-\(Int(Date().timeIntervalSince1970))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for f in frames {
            try? f.data.write(to: dir.appendingPathComponent(String(format: "frame-%04d.bgra", f.index)))
        }
        DiagnosticCenter.info("ScrollCapture", "诊断帧已存盘：\(frames.count) 帧 → \(dir.path)")
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // 作废的那条流停的时候也会报错，不能把新一轮会话当成「被系统中止」
        guard isCurrent(stream) else { return }
        DiagnosticCenter.error("ScrollCapture", "采集流被系统终止：\(error.localizedDescription)")
        DispatchQueue.main.async { [weak self] in
            self?.onForcedStop?()
        }
    }

    // MARK: - 像素转换

    /// CVPixelBuffer（BGRA）→ CGImage。不缩放、不插值：像素尺寸必须和 sourceRect × scale 严格一致，
    /// 否则偏移估计的「像素」就不是屏幕像素了
    static func image(from buffer: CVPixelBuffer) -> CGImage? {
        let ciImage = CIImage(cvPixelBuffer: buffer)
        return ciContext.createCGImage(ciImage, from: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)))
    }

    /// CIContext 建一次反复用。以前每帧新建一个（审查实锤）
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
}
