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
@available(macOS 14.0, *)
final class ScrollCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate {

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
    /// 诊断用：把前 N 帧的原始 BGRA 存盘（环境变量 QN_SCROLL_DUMP=<目录> 时开）。
    /// 合成测试复现不了真实页面的问题时，拿真帧离线跑估计器
    /// 诊断用：把滚动中的前 16 帧原始像素存盘。**默认关**——只有 Dev 包的 UserDefaults 设了
    /// `devScrollFrameDumpDir` 才开。2026-12-24 定位「长图拼接处重叠」就靠它拿到真帧：
    /// 合成测试复现不了的问题，拿真帧离线算才知道估计器选了 17 而不是 40
    private var dumpDir: URL? = {
        // 从 UserDefaults 读（Dev 包的 defaults 可以从外部写）：`open` 启动传不了环境变量
        let path = UserDefaults.standard.string(forKey: "devScrollFrameDumpDir") ?? ""
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }()
    private var dumpCount = 0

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
        let index = receivedFrames
        slotLock.unlock()
        dumpFrameIfNeeded(pixelBuffer, index: index)
    }

    /// 上一帧的指纹（隔 4 行 4 列采样的 BGRA 字节）。只在画面变了的时候存帧——
    /// 起流后的静止帧和「没动」的帧都跳过，16 个名额全留给滚动中的帧
    private var lastDumpFingerprint: UInt64 = 0

    private func dumpFrameIfNeeded(_ buffer: CVPixelBuffer, index: Int) {
        guard let dumpDir, dumpCount < 16 else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let bpr = CVPixelBufferGetBytesPerRow(buffer)
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let px = base.assumingMemoryBound(to: UInt8.self)

        var fp: UInt64 = 1_000_003
        for row in stride(from: 0, to: h, by: 4) {
            for col in stride(from: 0, to: w, by: 4) {
                let p = row * bpr + col * 4
                fp = fp &* 1_000_003 &+ UInt64(px[p]) &+ UInt64(px[p + 1]) << 8 &+ UInt64(px[p + 2]) << 16
            }
        }
        guard fp != lastDumpFingerprint else { return }
        lastDumpFingerprint = fp
        dumpCount += 1
        try? FileManager.default.createDirectory(at: dumpDir, withIntermediateDirectories: true)
        // 按 CVPixelBuffer 的真实行宽拷（有对齐填充），文件名带帧号，和日志对得上
        var bytes = Data()
        for row in 0..<h { bytes.append(px.advanced(by: row * bpr), count: w * 4) }
        try? bytes.write(to: dumpDir.appendingPathComponent(String(format: "frame-%04d.%dx%d.bgra", index, w, h)))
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
