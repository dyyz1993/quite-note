import AppKit
import AVFoundation
import Combine
import SwiftUI

/// 录完后的结果条（#197）：控制条原地变成结果条——不弹快剪、不抢前台。
///
/// 成片在停止那一刻已经进了剪贴板（视频本体），用户回聊天框 ⌘V 就能发；结果条上是次要动作：
/// 再复制一次、进快剪、存入闪记、在访达里看、复制路径。没人碰它几秒就自己收起（节奏在
/// `RecordingResultBarLifetime`，可单测）。不绑定任何按键：它不是 key 窗口，绑定全局键会抢用户
/// 在别的应用里的按键。
@MainActor
final class V2RecordingResultBarController {
    static let shared = V2RecordingResultBarController()

    private var panel: NSPanel?
    private var hosting: ResultBarHostingView?
    private var model: V2RecordingResultModel?
    private var lifetime = RecordingResultBarLifetime()
    private var ticker: Timer?
    private var clickOutsideMonitor: Any?
    private var screen: NSScreen?
    private var progressCancellable: AnyCancellable?

    var isShown: Bool { panel != nil }

    /// 弹出结果条。
    /// - Parameters:
    ///   - anchorFrame: 控制条的框架（AppKit 全局坐标）——结果条落在它的位置上；没有就落到屏幕底部居中
    func show(fileURL: URL, on screen: NSScreen?, anchorFrame: CGRect?) {
        dismiss()
        self.screen = screen

        let model = V2RecordingResultModel(fileURL: fileURL)
        model.copied = RecordingClipboard.holdsVideo(fileURL)
        model.onAction = { [weak self] action in self?.perform(action) }
        self.model = model
        // GIF 按钮跟着转换进度走：转完或失败了，结果条的「已复制」要改成说 GIF
        progressCancellable = V2GIFExportController.shared.$progress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                guard let self else { return }
                self.model?.gifProgress = value
                if value == nil {
                    self.model?.refreshGifCopied()
                }
            }
        model.gifProgress = V2GIFExportController.shared.progress
        // 这段成片对应的 GIF（同名、同一个目录）。上一次转的 GIF 还在剪贴板里的话，状态行要说 GIF
        model.gifURL = V2GIFExportController.gifURL(for: fileURL, in: fileURL.deletingLastPathComponent())
        model.refreshGifCopied()

        let hosting = ResultBarHostingView(rootView: V2RecordingResultBarView(model: model))
        hosting.onHover = { [weak self] entered in self?.hoverChanged(entered) }
        self.hosting = hosting

        let size = Self.sizeOfContent(hosting)
        let control = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        configure(control)
        control.contentView = hosting
        control.setFrame(
            Self.frame(size: size, anchor: anchorFrame, screen: screen),
            display: false)
        control.orderFrontRegardless()
        panel = control

        lifetime.shown(now: Date().timeIntervalSinceReferenceDate)
        startTicker()

        // 点到条以外的任何地方就收起。它不抢前台，用户的那一下点击照常落在自己的应用里
        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in self?.dismiss() }
        }
        // 之后的轻提示（已存入闪记…）贴着结果条出
        LightHintHUD.shared.setAnchor(control.frame, screen: screen)
    }

    func dismiss() {
        ticker?.invalidate()
        ticker = nil
        progressCancellable?.cancel()
        progressCancellable = nil
        if let clickOutsideMonitor {
            NSEvent.removeMonitor(clickOutsideMonitor)
        }
        clickOutsideMonitor = nil
        let wasShown = panel != nil
        panel?.close()
        panel = nil
        hosting = nil
        model = nil
        if wasShown {
            LightHintHUD.shared.setAnchor(nil, screen: nil)
        }
    }

    /// 结果条内容的自适应尺寸（取整）。**必须在清掉 `sizingOptions` 之前量**：清了之后 `fittingSize` 是 0×0，
    /// 面板建出来就看不见（2026-12-10 测试机上结果条整个没出现，单测抓不到——这里量完把宿主视图的尺寸选项
    /// 清掉，既拿到尺寸又不让它反过来驱动窗口尺寸）。量不到就给一个能看见的最小尺寸，别悄悄建一个 0×0 的窗口。
    static func sizeOfContent(_ hosting: NSHostingView<V2RecordingResultBarView>) -> CGSize {
        let fitting = hosting.fittingSize
        hosting.sizingOptions = []                 // NSHostingView 崩溃红线：不让它反过来给窗口定尺寸
        let width = fitting.width >= 1 ? ceil(fitting.width) : 320
        let height = fitting.height >= 1 ? ceil(fitting.height) : 56
        return CGSize(width: width, height: height)
    }

    /// 结果条摆在控制条原来的位置；算法在 `RecordingResultBarGeometry.frame`（纯函数，可单测）
    static func frame(size: CGSize, anchor: CGRect?, screen: NSScreen?) -> CGRect {
        let visible = screen?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? .zero
        return RecordingResultBarGeometry.frame(size: size, anchor: anchor, visible: visible)
    }

    // MARK: - 私有

    private func configure(_ control: NSPanel) {
        control.appearance = NSAppearance(named: .darkAqua)
        control.level = .screenSaver
        control.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        control.backgroundColor = .clear
        control.isOpaque = false
        control.hasShadow = false
        control.ignoresMouseEvents = false
        control.hidesOnDeactivate = false
        control.isReleasedWhenClosed = false
    }

    private func startTicker() {
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func tick() {
        if let model {
            model.copied = RecordingClipboard.holdsVideo(model.fileURL)
            model.refreshGifCopied()
        }
        if lifetime.shouldAutoDismiss(now: Date().timeIntervalSinceReferenceDate) {
            dismiss()
        }
    }

    private func hoverChanged(_ entered: Bool) {
        lifetime.hoverChanged(entered: entered, now: Date().timeIntervalSinceReferenceDate)
    }

    private func perform(_ action: RecordingResultAction) {
        guard let model else { return }
        switch action {
        case .copyVideo:
            RecordingClipboard.copyVideo(at: model.fileURL)
            model.copied = RecordingClipboard.holdsVideo(model.fileURL)
        case .copyPath:
            RecordingClipboard.copyPath(of: model.fileURL)
            ScreenshotService.shared.announceRecordingPathCopied()
        case .makeGIF:
            // 条上自己显示进度（按钮上的「GIF 45%」）和结果（状态行），不要再叠轻提示
            V2GIFExportController.shared.start(
                movieURL: model.fileURL,
                outputURL: V2GIFExportController.gifURL(for: model.fileURL, in: model.fileURL.deletingLastPathComponent()),
                announces: false)
        case .openEditor:
            V2RecordingPreviewController.shared.show(fileURL: model.fileURL, on: screen)
        case .saveToNotes:
            let fileURL = model.fileURL
            Task { @MainActor in
                let duration = (try? await AVURLAsset(url: fileURL).load(.duration))?.seconds ?? 0
                ScreenshotService.shared.saveRecordingToFlashNotes(fileURL: fileURL, duration: max(0, duration))
            }
        case .showInFinder:
            NSWorkspace.shared.activateFileViewerSelecting([model.fileURL])
        }
        if action.dismissesBar {
            dismiss()
        }
    }
}

// MARK: - 状态

@MainActor
final class V2RecordingResultModel: ObservableObject {
    let fileURL: URL
    /// 剪贴板里现在放的就是这段视频（中间复制过别的东西就变回 false）
    @Published var copied: Bool
    /// GIF 转换进度（0...1；nil = 没在转）和转好的那个 GIF（#202）
    @Published var gifProgress: Double?
    @Published var gifCopied: Bool = false
    /// 转好的 GIF 有多大（字节）；状态行要报体积，不知道就是 0
    @Published var gifBytes: Int = 0
    var gifURL: URL?
    var onAction: (@MainActor (RecordingResultAction) -> Void)?

    init(fileURL: URL) {
        self.fileURL = fileURL
        self.copied = false
    }

    func tap(_ action: RecordingResultAction) {
        onAction?(action)
    }

    /// 剪贴板里现在放的是不是这个 GIF（中间复制过别的东西就变回 false）；是的话顺手记下它多大
    func refreshGifCopied() {
        guard let gifURL else {
            gifCopied = false
            return
        }
        gifCopied = RecordingClipboard.holdsVideo(gifURL)
        if gifCopied, gifBytes == 0,
           let size = try? FileManager.default.attributesOfItem(atPath: gifURL.path)[.size] as? Int64 {
            gifBytes = Int(size)
        }
    }
}

// MARK: - 状态行

/// 结果条第一行说什么（#197 / #202）。转 GIF 的时候条上自己报进度和结果（不再叠一条轻提示），
/// 所以顺序是：正在转 → GIF 已复制 → 已复制 → 文件名。
enum RecordingResultStatus: Equatable {
    case convertingGIF(progress: Double)
    case gifCopied(megabytes: Double)
    case copied
    case fileName

    static func current(copied: Bool, gifCopied: Bool, gifProgress: Double?, gifBytes: Int) -> RecordingResultStatus {
        if let gifProgress { return .convertingGIF(progress: gifProgress) }
        if gifCopied { return .gifCopied(megabytes: Double(gifBytes) / 1_048_576) }
        if copied { return .copied }
        return .fileName
    }

    var text: String {
        switch self {
        case .convertingGIF(let progress):
            return "正在转 GIF… \(Int(progress * 100))%"
        case .gifCopied(let megabytes):
            let size = megabytes > 0.05 ? "（\(String(format: "%.1f", megabytes)) MB）" : ""
            return "GIF 已复制\(size)，去聊天框 ⌘V 就能发"
        case .copied:
            return "已复制到剪贴板，去聊天框 ⌘V 就能发"
        case .fileName:
            return ""
        }
    }

    /// 状态行前面画什么：转着是转圈，复制好了是对勾，只剩文件名时什么都不画
    var showsSpinner: Bool {
        if case .convertingGIF = self { return true }
        return false
    }

    var showsCheckmark: Bool {
        switch self {
        case .gifCopied, .copied: return true
        case .convertingGIF, .fileName: return false
        }
    }
}

// MARK: - 视图

/// 结果条内容：一行状态（已复制 / 文件名）+ 一排动作。
/// 悬浮在任意壁纸上，底和颜色一律用 themeOverlay* 语义 token。
struct V2RecordingResultBarView: View {
    @ObservedObject var model: V2RecordingResultModel

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeSpacing.px1.rawValue + 2) {
            HStack(spacing: 5) {
                if status.showsSpinner {
                    ProgressView()
                        .controlSize(.mini)
                } else if status.showsCheckmark {
                    LucideView(name: .check, size: 12, color: .themeStatusSuccess)
                }
                Text(status == .fileName ? model.fileURL.lastPathComponent : status.text)
                    .font(.themeCaption)
                    .foregroundColor(status == .fileName ? .themeOverlayTextMuted : .themeOverlayText)
            }
            .lineLimit(1)
            .truncationMode(.middle)

            HStack(spacing: ThemeSpacing.px1.rawValue + 2) {
                pill(.copyVideo, title: "复制视频", icon: .copy, prominent: true)
                pill(.openEditor, title: "快剪", icon: .video)
                gifPill
                pill(.saveToNotes, title: "存入闪记", icon: .save)
                pill(.showInFinder, title: "Finder", icon: .folderOpen)
                pill(.copyPath, title: "复制路径", icon: .link)
            }
        }
        .padding(.horizontal, ThemeSpacing.px3.rawValue)
        .padding(.vertical, ThemeSpacing.px2.rawValue)
        .background(
            RoundedRectangle(cornerRadius: ThemeRadius.xl.rawValue)
                .fill(Color.themeOverlayGlassInner)
        )
        .background(
            RoundedRectangle(cornerRadius: ThemeRadius.xl.rawValue)
                .fill(Color.themeOverlayGlassOuter)
        )
    }

    private var status: RecordingResultStatus {
        .current(copied: model.copied, gifCopied: model.gifCopied,
                 gifProgress: model.gifProgress, gifBytes: model.gifBytes)
    }

    /// GIF 按钮：转的时候显示进度。「GIF 100%」给宽度占位，进度数字变宽时整条不跳
    private var gifPill: some View {
        pill(.makeGIF, title: "GIF", icon: .image, prominent: false,
             placeholder: "GIF 100%",
             detail: model.gifProgress.map { "\(Int($0 * 100))%" })
            .disabled(model.gifProgress != nil)
    }

    private func pill(_ action: RecordingResultAction, title: String, icon: IconName,
                      prominent: Bool = false, placeholder: String? = nil, detail: String? = nil) -> some View {
        Button {
            model.tap(action)
        } label: {
            HStack(spacing: 4) {
                LucideView(name: icon, size: 12,
                           color: prominent ? .themeOverlayText : .themeOverlayIconMuted)
                ZStack(alignment: .leading) {
                    if let placeholder {
                        Text(placeholder).font(.themeCaptionSmall).hidden()
                    }
                    HStack(spacing: 3) {
                        Text(title)
                        if let detail {
                            Text(detail)
                        }
                    }
                }
                .font(.themeCaptionSmall)
                .foregroundColor(prominent ? .themeOverlayText : .themeOverlayIconMuted)
                .fixedSize()
                .lineLimit(1)
            }
            .padding(.horizontal, ThemeSpacing.px2.rawValue)
            .padding(.vertical, ThemeSpacing.px1.rawValue + 2)
            .background(
                RoundedRectangle(cornerRadius: ThemeRadius.md.rawValue)
                    .fill(prominent ? Color.themeOverlaySelected : Color.themeOverlayChip)
            )
        }
        .buttonStyle(.plain)
    }
}

/// 宿主视图自己带悬停检测：SwiftUI 的 onHover 在不可激活的面板里靠不住，
/// 而「指针停在条上就不自动收起」得靠它。用 NSTrackingArea（activeAlways，App 不是前台也收得到）
final class ResultBarHostingView: NSHostingView<V2RecordingResultBarView> {
    var onHover: (@MainActor (Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(false)
    }
}
