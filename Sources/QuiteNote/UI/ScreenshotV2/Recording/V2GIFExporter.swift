import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 录屏成片 → GIF（#202）：逐帧抽图 → 缩到最大宽度 → ImageIO 写 GIF。
///
/// 选型（2026-12-10 实测，探针在 `~/.agents/projects/quite-note/tools/gif-probe/`）：
/// - 让 ImageIO 自己压缩：整段 GIF 只有**一张全局调色板**（256 色，逐帧没有局部调色板，帧间不闪），带抖动，
///   文字清晰。真实成片 8.9 秒 → 0.65 MB，抽帧 + 写入共 3.7 秒（开发机，负载 ~20）
/// - 自己量化（固定调色板 + 反查表）体积能小 4 倍，但调色板算法得自己写，渐变处色带明显——先不做
/// - CGBitmapContext 不支持索引色（上下文建不出来），别想着用 CGContext 量化
enum V2GIFExporter {

    struct Options: Equatable {
        var framesPerSecond: Double
        var maxWidth: Int
        static let standard = Options(framesPerSecond: 15, maxWidth: 640)
    }

    /// 可选的档位：帧率 10 / 15，最大宽度 480 / 640
    static let frameRates: [Double] = [10, 15]
    static let maxWidths: [Int] = [480, 640]

    enum GIFError: LocalizedError, Equatable {
        case noVideo
        case tooLong(seconds: TimeInterval)
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .noVideo:
                return "这个文件里没有画面"
            case .tooLong(let seconds):
                return "超过 \(Int(maxLength)) 秒的录屏不适合转 GIF（这段 \(Int(seconds)) 秒），先在快剪里剪短"
            case .writeFailed:
                return "GIF 没写出来（磁盘空间不足？）"
            }
        }
    }

    /// 超过这个时长不转：GIF 每秒几十到几百 KB，几分钟的录屏又大又慢
    static let maxLength: TimeInterval = 60
    /// 写出来超过这个体积就降一档重转一次
    static let sizeLimit = 20 * 1_048_576

    /// 每一帧停多久（秒）。
    /// GIF 的帧时长只能是最小 10 毫秒的整数倍：15fps 是 66.7 毫秒，全写成 70 毫秒整段就慢 5%。
    /// 按「第 i 帧该在什么时刻结束」逐帧取整，60 和 70 交替，总时长不变。
    static func frameDelays(framesPerSecond: Double, count: Int) -> [Double] {
        guard framesPerSecond > 0 else { return [] }
        func end(_ index: Int) -> Double { (Double(index) / framesPerSecond * 100).rounded() / 100 }
        return (0..<max(0, count)).map { max(0.01, end($0 + 1) - end($0)) }
    }

    /// 输出尺寸：宽不超过 maxWidth（不放大），高跟着等比，两边都取偶数
    static func outputSize(natural: CGSize, maxWidth: Int) -> CGSize {
        guard natural.width > 0, natural.height > 0, maxWidth > 0 else { return .zero }
        let scale = min(1, Double(maxWidth) / natural.width)
        func even(_ value: CGFloat) -> Int { max(2, Int(value.rounded(.down)) / 2 * 2) }
        return CGSize(width: even(natural.width * scale), height: even(natural.height * scale))
    }

    /// 降一档：先降帧率，再降宽度；已经最低就返回 nil
    static func reduced(_ options: Options) -> Options? {
        if options.framesPerSecond > frameRates.min() ?? options.framesPerSecond {
            return Options(framesPerSecond: frameRates.min() ?? options.framesPerSecond, maxWidth: options.maxWidth)
        }
        if options.maxWidth > maxWidths.min() ?? options.maxWidth {
            return Options(framesPerSecond: options.framesPerSecond, maxWidth: maxWidths.min() ?? options.maxWidth)
        }
        return nil
    }

    /// 把一段成片转成 GIF。抽帧和写文件都在后台线程（`copyCGImage` 是同步调用，一帧二十毫秒上下，别占主线程）。
    /// - Parameters:
    ///   - progress: 0...1，在后台线程上回调
    static func export(from movieURL: URL, to outputURL: URL, options: Options,
                       progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        let asset = AVURLAsset(url: movieURL)
        let duration = CMTimeGetSeconds(try await asset.load(.duration))
        guard duration.isFinite, duration > 0 else { throw GIFError.noVideo }
        guard duration <= maxLength else { throw GIFError.tooLong(seconds: duration) }
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw GIFError.noVideo }
        let naturalSize = try await track.load(.naturalSize)
        let size = outputSize(natural: naturalSize, maxWidth: options.maxWidth)
        guard size != .zero else { throw GIFError.noVideo }
        let count = max(1, Int((duration * options.framesPerSecond).rounded(.down)))

        let frameRate = options.framesPerSecond
        let written: Bool = await Task.detached(priority: .userInitiated) {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            // 逐帧要准（前后容差给小），但不强求关键帧级精确——那样每帧都要从头解码，太慢
            generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 600)
            generator.requestedTimeToleranceAfter = .zero

            try? FileManager.default.removeItem(at: outputURL)
            guard let destination = CGImageDestinationCreateWithURL(
                outputURL as CFURL, UTType.gif.identifier as CFString, count, nil) else {
                return false
            }
            CGImageDestinationSetProperties(
                destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
            let delays = frameDelays(framesPerSecond: frameRate, count: count)
            var added = 0
            for index in 0..<count {
                let time = CMTime(seconds: Double(index) / frameRate, preferredTimescale: 600)
                guard let source = try? generator.copyCGImage(at: time, actualTime: nil) else { continue }
                let frame = Self.scaled(source, to: size) ?? source
                CGImageDestinationAddImage(
                    destination, frame,
                    [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delays[index]]] as CFDictionary)
                added += 1
                progress?(Double(index + 1) / Double(count))
            }
            return added > 0 && CGImageDestinationFinalize(destination)
        }.value
        guard written else {
            try? FileManager.default.removeItem(at: outputURL)
            throw GIFError.writeFailed
        }
        return outputURL
    }

    /// 缩到目标尺寸（丢掉透明通道：GIF 的透明是 1 位的，半透明边缘会出锯齿）
    private static func scaled(_ image: CGImage, to size: CGSize) -> CGImage? {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: Int(size.width) * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }
}

/// 设置页里给用户选的档位：帧率 × 最大宽度。一个下拉选完——第一版是两个分段控件并排，
/// 在 520pt 宽的设置页里把说明文字挤成了一根每行五六个字的窄条（2026-12-11 测试机看帧）
enum V2GIFQuality: CaseIterable, Equatable {
    case smooth      // 默认
    case standard
    case compact
    case smallest

    var options: V2GIFExporter.Options {
        switch self {
        case .smooth: .init(framesPerSecond: 15, maxWidth: 640)
        case .standard: .init(framesPerSecond: 10, maxWidth: 640)
        case .compact: .init(framesPerSecond: 15, maxWidth: 480)
        case .smallest: .init(framesPerSecond: 10, maxWidth: 480)
        }
    }

    var localizedName: String {
        switch self {
        case .smooth: "流畅 · 15 帧 / 640px"
        case .standard: "省体积 · 10 帧 / 640px"
        case .compact: "小图 · 15 帧 / 480px"
        case .smallest: "最小 · 10 帧 / 480px"
        }
    }

    /// 哪一档对应这组参数；对不上（偏好被手改过）返回 nil，调用方退回默认档
    static func matching(_ options: V2GIFExporter.Options) -> V2GIFQuality? {
        allCases.first { $0.options == options }
    }
}

/// 把一段成片转成 GIF 这件事（#202）：落盘 → 进剪贴板 → 报进度和结果。一次只转一个。
///
/// 从快剪里发起时，进度和结果走轻提示，不弹窗：转的时候用户可以接着在别的应用里干活，转完回聊天框 ⌘V 就能发。
/// 从结果条上发起时不走轻提示——条上自己有进度（按钮上的「GIF 45%」）和状态行，再叠一条就是同一个意思说两遍。
@MainActor
final class V2GIFExportController: ObservableObject {
    static let shared = V2GIFExportController()

    /// 0...1；nil = 现在没在转
    @Published private(set) var progress: Double?
    private var task: Task<Void, Never>?
    /// 上一次报进度报到了百分之几（每 20% 报一次，别刷屏）
    private var lastAnnounced = -1
    /// 这一单要不要用轻提示报进度和结果（见 `start` 的 `announces`）
    private var announces = true

    var isExporting: Bool { progress != nil }

    /// 当前档位（设置页「录屏」里选的）
    var options: V2GIFExporter.Options {
        let prefs = PreferencesManager.shared
        return V2GIFExporter.Options(framesPerSecond: prefs.recordingGIFFrameRate, maxWidth: prefs.recordingGIFMaxWidth)
    }

    /// 转一段成片。
    /// - Parameters:
    ///   - outputURL: GIF 落在哪、叫什么（结果条上用 `gifURL(for:in:)`；快剪里有改动用 `editedGIFURL(for:in:)`）。
    ///     不能从成片名推：快剪里有改动时先导出的是一份临时成片，名字是一串 UUID
    ///   - removeSourceWhenDone: 成片是临时文件时转完删掉（快剪里有改动时会先导出一份临时成片）
    ///   - announces: 要不要用轻提示报进度和结果。结果条自己会显示（按钮上的「GIF 45%」+ 状态行），从结果条发起时传 false——
    ///     同一个意思在条的上面和条里面各说一遍是说两遍（「录屏已保存」那条轻提示也是这么去掉的，#197）；
    ///     快剪里发起时保持 true，那边没有别的地方显示
    func start(movieURL: URL, outputURL gifURL: URL, removeSourceWhenDone: Bool = false, announces: Bool = true) {
        guard !isExporting else {
            ScreenshotService.shared.announceRecordingHint("上一个 GIF 还在转，等它转完")
            return
        }
        let options = options
        progress = 0
        lastAnnounced = -1
        self.announces = announces
        DiagnosticCenter.info("Recording", String(format: "开始转 GIF：%@（%.0f 帧 / 最宽 %dpx）",
                                                  movieURL.lastPathComponent, options.framesPerSecond, options.maxWidth))
        // 点下去就要有回音：进度提示每 20% 报一次，第一声得在这里先报（否则要等到 20% 才有动静）
        if announces {
            ScreenshotService.shared.announceRecordingHint("正在转 GIF…")
        }
        // 这是单例，Task 里直接拿 self
        task = Task {
            let started = Date()
            do {
                var landed = try await V2GIFExporter.export(from: movieURL, to: gifURL, options: options, progress: { value in
                    Task { @MainActor in self.tick(value) }
                })
                var downgraded = false
                if Self.bytes(landed) > V2GIFExporter.sizeLimit, let lower = V2GIFExporter.reduced(options) {
                    // 体积超了：降一档重转一次
                    ScreenshotService.shared.announceRecordingHint(
                        "GIF 偏大，降到 \(Int(lower.framesPerSecond)) 帧 / \(lower.maxWidth)px 重转…")
                    progress = 0
                    landed = try await V2GIFExporter.export(from: movieURL, to: gifURL, options: lower, progress: { value in
                        Task { @MainActor in self.tick(value) }
                    })
                    downgraded = true
                }
                // 成片（文件 URL）会作为新条目进剪贴板历史：吞掉随之而来的捕获音
                SoundEffectManager.shared.suppressNextCapture()
                guard RecordingClipboard.copyFile(at: landed) else {
                    ScreenshotService.shared.announceRecordingError("GIF 转好了，但没能放进剪贴板：\(landed.path)")
                    return
                }
                let size = Double(Self.bytes(landed)) / 1_048_576
                if announces {
                    ScreenshotService.shared.announceRecordingHint(String(
                        format: "GIF 已复制 ✅ %.1f MB，去聊天框 ⌘V 就能发%@",
                        size, downgraded ? "（已降档）" : ""))
                }
                DiagnosticCenter.info("Recording", String(format: "GIF 转换完成：%.1f MB，用时 %.1f 秒 → %@",
                                                          size, Date().timeIntervalSince(started), landed.lastPathComponent))
            } catch {
                try? FileManager.default.removeItem(at: gifURL)
                let reason = (error as? V2GIFExporter.GIFError)?.errorDescription ?? error.localizedDescription
                DiagnosticCenter.warning("Recording", "GIF 转换失败：\(reason)")
                ScreenshotService.shared.announceRecordingHint("GIF 没转出来：\(reason)")
            }
            if removeSourceWhenDone {
                try? FileManager.default.removeItem(at: movieURL)
            }
            progress = nil
        }
    }

    private func tick(_ value: Double) {
        progress = value
        guard announces else { return }
        let percent = Int(value * 100)
        guard percent - lastAnnounced >= 20 || percent >= 100 else { return }
        lastAnnounced = percent
        ScreenshotService.shared.announceRecordingHint("正在转 GIF… \(min(percent, 99))%")
    }

    /// 同名不同扩展名：`录屏 2026-12-10 23.23.21.mp4` → `.gif`
    nonisolated static func gifURL(for movieURL: URL, in directory: URL) -> URL {
        directory.appendingPathComponent(movieURL.deletingPathExtension().lastPathComponent).appendingPathExtension("gif")
    }

    /// 快剪里有改动时导出的 GIF：跟剪辑版的成片一个名字——「原名 - 剪辑版.gif」，
    /// 重名加 -2、-3（和 `V2RecordingFileFinalizer.finalizeEdited` 同一套规矩；原名里已有的「 - 剪辑版」先剥掉，不叠）
    nonisolated static func editedGIFURL(for sourceURL: URL, in directory: URL) -> URL {
        var base = sourceURL.deletingPathExtension().lastPathComponent
        while let range = base.range(of: " - 剪辑版", options: .backwards) {
            base = String(base[base.startIndex..<range.lowerBound])
        }
        var candidate = directory.appendingPathComponent("\(base) - 剪辑版.gif")
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base) - 剪辑版-\(counter).gif")
            counter += 1
        }
        return candidate
    }

    private static func bytes(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    }
}
