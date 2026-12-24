import Foundation
import CoreGraphics
import CoreVideo
import ScreenCaptureKit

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
/// 帧源：处理器从这里取「最新的一帧」。引擎实现它；单测给假的
@available(macOS 14.0, *)
protocol ScrollFrameSource: AnyObject {
    /// 取走最新的帧（取走即清）。没有新帧返回 nil
    func takeLatestFrame() -> CGImage?
    /// 出事时把最近几帧存盘（没开诊断时是空操作）
    func dumpRecentFrames(reason: String)
}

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

    private let frameQueue = DispatchQueue(label: "com.quitenote.scrollcapture.frames", qos: .userInitiated)
    private let slotLock = NSLock()
    private var latestBuffer: CVPixelBuffer?
    private var stream: SCStream?
    private(set) var isRunning = false
    /// 收到过多少帧（诊断：起流后一帧都没来 = 采集没起来）
    private(set) var receivedFrames = 0

    func start(parameters: Parameters) async throws {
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
        self.stream = stream
        isRunning = true
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        isRunning = false
        try? await stream.stopCapture()
        // async 函数里不能直接 lock/unlock（Swift 6 是错）：锁的获取收在同步闭包里
        clearLatestFrame()
    }

    private func clearLatestFrame() {
        slotLock.lock()
        latestBuffer = nil
        slotLock.unlock()
    }

    /// 取走最新的帧（转成 CGImage）。没有新帧返回 nil。处理线程调用。
    func takeLatestFrame() -> CGImage? {
        slotLock.lock()
        let buffer = latestBuffer
        latestBuffer = nil
        slotLock.unlock()
        guard let buffer else { return nil }
        keepRecentFrame(buffer)
        return Self.image(from: buffer)
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        // 只要完整的帧；屏幕静止时 SCK 会送 .idle / .blank，不携带新内容
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: statusRaw) == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        slotLock.lock()
        latestBuffer = pixelBuffer
        receivedFrames += 1
        slotLock.unlock()
    }

    // MARK: - 诊断：最近几帧的原始像素

    /// 诊断用：保留最近 N 帧的原始像素（环形缓冲）。**默认不存盘**，只在 Dev 包的 UserDefaults 设了
    /// `devScrollFrameDumpDir` 时、由 `dumpRecentFrames(reason:)` 把它们写出去。
    /// 2026-12-24 定位「长图拼接处重叠」就靠它：合成测试复现不了的问题，拿真帧离线跑估计器才看得见
    private static let recentFrameCapacity = 24
    private let recentLock = NSLock()
    private var recentFrames: [(index: Int, data: Data)] = []
    private var recentIndex = 0
    private var dumpDir: URL? = {
        // 从 UserDefaults 读（Dev 包的 defaults 可以从外部写）：`open` 启动传不了环境变量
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
        DiagnosticCenter.error("ScrollCapture", "采集流被系统终止：\(error.localizedDescription)")
        isRunning = false
        DispatchQueue.main.async { [weak self] in
            self?.onForcedStop?()
        }
    }

    // MARK: - 像素转换

    /// CVPixelBuffer（BGRA）→ CGImage。不缩放、不插值：像素尺寸必须和 sourceRect × scale 严格一致，
    /// 否则偏移估计的「像素」就不是屏幕像素了
    static func image(from buffer: CVPixelBuffer) -> CGImage? {
        let ciImage = CIImage(cvPixelBuffer: buffer)
        let context = CIContext(options: [.useSoftwareRenderer: false])
        return context.createCGImage(ciImage, from: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)))
    }
}
