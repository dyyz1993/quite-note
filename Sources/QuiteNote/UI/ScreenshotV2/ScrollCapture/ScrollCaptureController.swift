import AppKit
import SwiftUI
import Combine
import ScreenCaptureKit

/// 滚动截图会话的编排者：从截图会话接手选区 → 起采集 → 后台拼 → 实时预览 → 结束出图。
///
/// 滚动截图选区的下限（points）。再小就没有可比的内容了：右侧要给浮动滚动条让出一条，
/// 吸顶 / 吸底栏各最多算到半帧高，32pt 的选区减掉这些什么都不剩（2026-12-24 审查：32×32 不现实）
enum ScrollCaptureLimits {
    static let minimumSelectionPoints: CGFloat = 64
}

/// 和录屏控制器同一个模式（V2RecordingController），但精简得多：没有倒计时、音轨。
/// 起流凭证和超时看门狗同款都有：「启动中」按 Esc 之后起流回调才回来的话，不许再动控制器——
/// 否则是一段没有界面、停不掉的「幽灵会话」（录屏 #193；滚动截图 2026-12-24 云机复现：
/// 按 Esc 和起流回调先后顺序的 6 个时机里，4 个留下幽灵会话，50~60 帧照处理、第二次 ⌘L 被忽略）。
/// 生命周期：start → [处理循环] → finish（出图）/ cancel（丢弃）。
///
/// 线程模型：这个类全在 MainActor；拼图在 ScrollFrameProcessor 自己的队列上，
/// 引擎在 SCK 的队列上。两边只通过回调把「快照」和「图」发回来，不共享可变状态
@available(macOS 14.0, *)
@MainActor
final class ScrollCaptureController: ObservableObject {

    static let shared = ScrollCaptureController()

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var stitchedHeight: Int = 0
    /// 当前帧顶部在长图里的位置（0...1）；跟丢时为 nil，预览里的绿框消失
    @Published private(set) var cursorFraction: CGFloat?
    @Published private(set) var isLost = false

    enum Phase: Equatable {
        case idle, starting, capturing, finishing
    }

    var isRunning: Bool { phase != .idle }
    /// 还能结束的（启动中、采集中）。收尾中不算——连按两下 Esc，第二下不能再走一遍 finish
    private var isActive: Bool { phase == .starting || phase == .capturing }

    // MARK: - 私有

    private let engine = ScrollCaptureEngine()
    private let processor = ScrollFrameProcessor()
    private var sessionScreen: NSScreen?
    private var borderPanel: NSPanel?
    private var previewPanel: NSPanel?
    private var escapeMonitor: Any?
    private var sessionActivity: NSObjectProtocol?
    /// 起流流程的「这一轮还作数吗」凭证（和录屏共用 RecordingStartGate）
    private var startGate = RecordingStartGate()
    /// 这次会话的成品存进诊断目录时用的名字（dev-scroll-stop?label= 给的；按 Esc 结束用默认的）
    private var resultLabel = "result"
    /// 起流这么久还没好就不等了：系统录屏服务不响应时 startCapture 可能永不回，界面不能一直停在「启动中」
    static let startTimeoutSeconds: TimeInterval = 10

    private init() {
        processor.onSnapshot = { [weak self] snapshot in
            Task { @MainActor in self?.apply(snapshot) }
        }
        processor.onIdle = { [weak self] in
            Task { @MainActor in self?.pump() }
        }
        // 新帧到了（帧回调的队列上）：处理器空着的话来取。处理器取不到帧时不再回调「空了」，
        // 所以静止画面之后的第一帧全靠这里——没有它，停下来再滚就没有反应
        engine.onFrame = { [weak self] in
            Task { @MainActor in self?.pump() }
        }
        engine.onForcedStop = { [weak self] in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                ScreenshotService.shared.announceRecordingHint("滚动截图被系统中止，已保留拼好的部分")
                self.finish()
            }
        }
    }

    // MARK: - 启动

    /// 从截图会话接手。调用方已经关掉了截图会话
    func start(selection localRect: CGRect, screen: NSScreen) {
        guard !isRunning else { return }
        guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            ScreenshotService.shared.announceRecordingError("无法识别目标屏幕，滚动截图未开始")
            return
        }
        let sourceRect = V2RecordingGeometry.clampedSourceRect(local: localRect, screenPointSize: screen.frame.size)
        let minimum = ScrollCaptureLimits.minimumSelectionPoints
        guard sourceRect.width >= minimum, sourceRect.height >= minimum else {
            ScreenshotService.shared.announceRecordingError("选区太小，无法滚动截图（至少 \(Int(minimum))×\(Int(minimum))）")
            return
        }

        sessionScreen = screen
        let scale = screen.backingScaleFactor
        // 截图不需要偶数尺寸（那是 H.264 的要求），按实际像素算
        let pixelWidth = max(1, Int((sourceRect.width * scale).rounded()))
        let pixelHeight = max(1, Int((sourceRect.height * scale).rounded()))
        stitchedHeight = 0
        cursorFraction = 0
        isLost = false
        phase = .starting
        let token = startGate.begin()

        DiagnosticCenter.info("ScrollCapture", String(format: "开始滚动截图：%.0f×%.0fpt @ %@ → %d×%dpx",
                                                      sourceRect.width, sourceRect.height, screen.localizedName,
                                                      pixelWidth, pixelHeight))

        beginSessionActivity()
        // 收起主面板和浮球，别让它盖在要滚的页面上（走 ⌘L 时截图会话刚关、close() 会把主面板放回来）。
        // 选区框和预览窗在 screenSaver 级、结果窗口比主面板高一级，都不是为了防它们被盖。
        // 和截图会话用同一对钩子，结束时原样放回
        ScreenshotService.shared.onWillStartScreenshot?()
        showOverlay(selection: sourceRect, screen: screen, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
        installEscapeMonitor()

        // 看门狗：超时按起流失败收尾。凭证随之作废，起流回调回来也不会再动控制器
        let watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.startTimeoutSeconds * 1_000_000_000))
            guard let self, self.startGate.isCurrent(token), self.phase == .starting else { return }
            DiagnosticCenter.error("ScrollCapture", String(format: "滚动截图启动超时：%.0f 秒内采集没有起流（系统录屏服务没有响应）",
                                                       Self.startTimeoutSeconds))
            ScreenshotService.shared.announceRecordingError("滚动截图启动超时，请重试")
            self.teardown {}
        }
        Task { [weak self] in
            guard let self else { watchdog.cancel(); return }
            defer { watchdog.cancel() }
            do {
                // 枚举显示器内容需要屏幕录制权限——能进入截图会话即已授权。
                // SCDisplay / SCRunningApplication 只能从枚举结果里拿，不能自己构造
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                // 每个 await 之后都看一眼：这一轮可能已经作废（Esc / 超时 / 收尾）
                guard self.startGate.isCurrent(token) else { return }
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                    throw NSError(domain: "QuiteNote.ScrollCapture", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "找不到目标显示器"])
                }
                // 排除本应用：预览窗 / 选区框不会被拍进长图
                let selfApp = content.applications.first {
                    $0.bundleIdentifier == Bundle.main.bundleIdentifier
                }
                if selfApp == nil {
                    DiagnosticCenter.warning("ScrollCapture", "未能在 SCShareableContent 中定位本应用，窗口排除未生效")
                }
                let params = ScrollCaptureEngine.Parameters(
                    display: display, sourceRect: sourceRect,
                    pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                    excludedApplications: selfApp.map { [$0] } ?? [])
                try await self.engine.start(parameters: params)
                guard self.startGate.isCurrent(token) else { return }
                self.processor.prepare(width: pixelWidth, frameHeight: pixelHeight, pixelScale: scale)
                self.phase = .capturing
                DiagnosticCenter.info("ScrollCapture", "起流完成，开始采集")
                // 起流期间已经到了的帧没人取过（那时还不让喂）：先取一次
                self.pump()
            } catch is CancellationError {
                // 这一轮作废后引擎把自己那条流停了才回来的：上面已经收过尾，什么都不做
                DiagnosticCenter.info("ScrollCapture", "起流回调回来时会话已结束，采集已丢弃")
            } catch {
                guard self.startGate.isCurrent(token) else { return }
                DiagnosticCenter.error("ScrollCapture", "起流失败：\(error.localizedDescription)")
                ScreenshotService.shared.announceRecordingError("滚动截图启动失败：\(error.localizedDescription)")
                self.teardown {}
            }
        }
    }

    // MARK: - 处理循环

    /// 处理器空了就喂一帧。取走即清，天然背压：处理不过来时中间的帧直接丢，不排队
    private func pump() {
        guard phase == .capturing else { return }
        processor.processNext(from: engine)
    }

    private func apply(_ snapshot: ScrollFrameProcessor.Snapshot) {
        guard phase == .capturing else { return }
        stitchedHeight = snapshot.stitchedHeight
        isLost = snapshot.isLost
        cursorFraction = snapshot.isLost ? nil : snapshot.cursorFraction
        if snapshot.isFull {
            ScreenshotService.shared.announceRecordingHint("滚动截图已到长度上限，正在完成")
            finish()
        }
    }

    /// 预览面板按自己的节奏来要一张缩略图（节流在视图那边做）
    func requestPreview(maxHeight: Int, completion: @escaping (CGImage?) -> Void) {
        processor.preview(maxHeight: maxHeight, completion: completion)
    }

    // MARK: - 结束

    /// 用户按 Esc / 点完成：出图。「启动中」也能按——这一轮起流作废，回调回来也不会再启动
    func finish(label: String = "result") {
        DiagnosticCenter.info("ScrollCapture", "结束会话，当前阶段 \(Self.name(of: phase))")
        guard isActive else { return }
        resultLabel = label
        phase = .finishing
        let screen = sessionScreen
        processor.finish { [weak self] image, frames in
            Task { @MainActor in
                guard let self else { return }
                self.teardown {
                    guard let image else {
                        // 一帧都没处理就结束 = 在「启动中」就按了 Esc，这是正常操作，别当错误报
                        if frames == 0 {
                            ScreenshotService.shared.announceRecordingHint("滚动截图已取消")
                        } else {
                            ScreenshotService.shared.announceRecordingError("没有拼出任何内容，滚动截图已取消")
                        }
                        return
                    }
                    DiagnosticCenter.info("ScrollCapture", "完成：长图 \(image.width)×\(image.height)px，处理了 \(frames) 帧")
                    self.engine.saveResult(image, label: self.resultLabel)
                    ScrollCaptureResultPanelController.shared.show(
                        image: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)),
                        on: screen)
                }
            }
        }
    }

    /// 取消：丢弃
    func cancel() {
        guard isActive else { return }
        phase = .finishing
        processor.cancel()
        teardown {}
    }

    private func teardown(_ then: @escaping @MainActor () -> Void) {
        // 还在等起流的那一轮作废；引擎那边把它正在起的那条流也标成作废、把当前的流认领走
        // （之后它送来的帧都不算数）
        startGate.invalidate()
        engine.detach()
        removeEscapeMonitor()
        endSessionActivity()
        borderPanel?.orderOut(nil); borderPanel = nil
        previewPanel?.orderOut(nil); previewPanel = nil
        ScreenshotService.shared.onDidFinishScreenshot?()
        cursorFraction = nil
        isLost = false
        phase = .idle
        // 先把结果交给用户，停流放到后台：stopCapture 在慢机器上要一两秒（2026-12-24 云机实测：
        // 按了 Esc 之后干等 2.1 秒才出结果窗口）。这期间开的新会话装的是另一条流，不会被停掉
        then()
        engine.stopDetachedSoon()
    }

    // MARK: - 界面

    private func showOverlay(selection localRect: CGRect, screen: NSScreen, pixelWidth: Int, pixelHeight: Int) {
        let globalRect = V2RecordingGeometry.appKitGlobalRect(local: localRect, screenFrame: screen.frame)
        let borderFrame = globalRect.insetBy(dx: -2, dy: -2)
        let border = NSPanel(contentRect: borderFrame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        configurePanel(border, ignoresMouse: true)
        border.contentView = NSHostingView(rootView: ScrollCaptureBorderView())
        border.orderFrontRegardless()
        borderPanel = border

        // 预览窗贴在选区旁边。先量内容的实际尺寸再定面板大小（写死宽度会把文字压成 "…"）
        let aspect = CGFloat(pixelHeight) / CGFloat(pixelWidth)
        let probe = NSHostingView(rootView: ScrollCapturePreviewView(controller: self, aspect: aspect, maxHeight: 320))
        let fitting = probe.fittingSize
        let fullSize = CGSize(width: max(260, ceil(fitting.width)), height: max(420, ceil(fitting.height)))
        // 主面板可见时它是障碍物：预览窗别被它盖住（主面板默认不随截图收起）
        var obstacles: [CGRect] = []
        if let main = NSApp.windows.first(where: { $0.isVisible && $0.level >= .mainMenu && $0.frame.width > 300 }) {
            obstacles.append(main.frame)
        }
        let layout = Self.previewLayout(selection: globalRect, fullSize: fullSize, visible: screen.visibleFrame, obstacles: obstacles)
        let hosting = NSHostingView(rootView: ScrollCapturePreviewView(controller: self, aspect: aspect, maxHeight: layout.previewHeight))
        hosting.sizingOptions = []
        let size = layout.frame.size
        let preview = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        configurePanel(preview, ignoresMouse: false)
        preview.contentView = hosting
        previewPanel = preview
        preview.setFrame(layout.frame, display: false)
        preview.orderFrontRegardless()
    }

    /// 预览窗位置（纯函数，单测覆盖）。用户 2026-12-24 定的两条：
    /// - **预览不放在选区框里，放在旁边**；只有全屏选区才在里面
    /// - 高度固定，内容越长预览越窄（等比缩，不压扁——见 ScrollCapturePreviewView）
    ///
    /// 顺序：选区右侧 → 左侧 → 下方 → 上方，各留 12pt。
    /// 1. 先找完全不挡的位置：在屏内、不压选区、不压障碍物（主面板默认不随截图收起，挡住的话绿框看不见）
    /// 2. 都没有：可以压障碍物——那是本应用自己的窗口，压了不影响拼接；但不压选区、不出屏
    /// 3. 四周都放不下（选区就是全屏）：才放进选区里，贴选区右上角往里缩 12pt
    ///
    /// **选区是头号障碍物**：预览窗压上去，采集到的就是它自己（2026-12-24 录屏实锤：选区贴屏幕左边、
    /// 右边被主面板挡住，旧逻辑比「哪边压得少」把预览窗放回了选区上）
    nonisolated static func previewFrame(selection: CGRect, size: CGSize, visible: CGRect,
                                         obstacles: [CGRect] = []) -> CGRect {
        let gap: CGFloat = 12
        let sideY = max(visible.minY, min(selection.maxY, visible.maxY) - size.height)
        let stackedX = min(max(visible.minX, selection.minX), visible.maxX - size.width)
        let candidates = [
            CGRect(x: selection.maxX + gap, y: sideY, width: size.width, height: size.height),
            CGRect(x: selection.minX - gap - size.width, y: sideY, width: size.width, height: size.height),
            CGRect(x: stackedX, y: selection.minY - gap - size.height, width: size.width, height: size.height),
            CGRect(x: stackedX, y: selection.maxY + gap, width: size.width, height: size.height),
        ]
        func inside(_ frame: CGRect) -> Bool {
            frame.minX >= visible.minX && frame.maxX <= visible.maxX && frame.minY >= visible.minY && frame.maxY <= visible.maxY
        }
        if let clean = candidates.first(where: { inside($0) && fits($0, in: visible, obstacles: [selection] + obstacles) }) {
            return clean
        }
        if let beside = candidates.first(where: { inside($0) && !$0.intersects(selection) }) {
            return beside
        }
        // 全屏：放进选区里，贴右上角
        let x = min(max(visible.minX, selection.maxX - gap - size.width), visible.maxX - size.width)
        let y = min(max(visible.minY, selection.maxY - gap - size.height), visible.maxY - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// 预览窗的整体摆法：位置 + 预览图最多能有多高。
    ///
    /// `previewFrame` 按整块面板找位置。左右都放不下时（选区横向占满），上下往往也不够放整块
    /// 420 高的面板——但那不是全屏，按用户的规矩不能进选区。这时把面板压矮放到上 / 下
    /// （预览图跟着变矮，最少 40pt）；上下连 180 高都没有，才当全屏放进选区
    nonisolated static func previewLayout(selection: CGRect, fullSize: CGSize, visible: CGRect,
                                          obstacles: [CGRect] = []) -> (frame: CGRect, previewHeight: CGFloat) {
        let frame = previewFrame(selection: selection, size: fullSize, visible: visible, obstacles: obstacles)
        let fullPreview: CGFloat = 320
        if !frame.intersects(selection) { return (frame, fullPreview) }
        // 面板里预览图以外的部分（状态行、按钮、留白）的高度
        let chrome = max(60, fullSize.height - fullPreview)
        let gap: CGFloat = 12
        let roomBelow = selection.minY - visible.minY
        let roomAbove = visible.maxY - selection.maxY
        let room = max(roomBelow, roomAbove)
        let shortestPanel: CGFloat = 180
        guard room - gap >= shortestPanel else { return (frame, fullPreview) }   // 全屏：进选区
        let panelHeight = min(fullSize.height, (room - gap).rounded(.down))
        let previewHeight = max(40, min(fullPreview, panelHeight - chrome))
        let x = min(max(visible.minX, selection.minX), visible.maxX - fullSize.width)
        let placed = roomBelow >= roomAbove
            ? CGRect(x: x, y: selection.minY - gap - panelHeight, width: fullSize.width, height: panelHeight)
            : CGRect(x: x, y: selection.maxY + gap, width: fullSize.width, height: panelHeight)
        return (placed, previewHeight)
    }

    /// 「放得下」= 在屏内，且不压任何障碍物
    private nonisolated static func fits(_ frame: CGRect, in visible: CGRect, obstacles: [CGRect]) -> Bool {
        guard frame.minX >= visible.minX, frame.maxX <= visible.maxX,
              frame.minY >= visible.minY, frame.maxY <= visible.maxY else { return false }
        return obstacles.allSatisfy { !$0.intersects(frame) }
    }

    private func configurePanel(_ panel: NSPanel, ignoresMouse: Bool) {
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = ignoresMouse
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
    }

    /// 本 App 收到 Esc 就完成；全局 Esc 热键另装——用户在别的 App 里滚，本 App 不在前台
    private func installEscapeMonitor() {
        removeEscapeMonitor()
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            DiagnosticCenter.info("ScrollCapture", "Esc（本 App 在前台）")
            Task { @MainActor in self?.finish() }
            return nil
        }
        Self.scrollEscapeHotkey.install()
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        Self.scrollEscapeHotkey.remove()
    }

    /// Esc 全局热键的装卸（注入点：单测不真注册 Carbon——全系统独占，会撞正在运行的正式版）
    static let escapeHotkeyID: UInt32 = 6003   // 6001 / 6002 被截图文字编辑和录屏倒计时占了
    static var scrollEscapeHotkey: (install: () -> Bool, remove: () -> Void) = (
        install: {
            GlobalHotkeyManager.shared.register(key: "esc", modifiers: [], id: escapeHotkeyID) {
                DiagnosticCenter.info("ScrollCapture", "Esc（全局热键，在别的 App 里按的）")
                Task { @MainActor in ScrollCaptureController.shared.finish() }
            }
        },
        remove: {
            GlobalHotkeyManager.shared.unregister(id: escapeHotkeyID)
        }
    )

    private nonisolated static func name(of phase: Phase) -> String {
        switch phase {
        case .idle: return "空闲"
        case .starting: return "启动中"
        case .capturing: return "采集中"
        case .finishing: return "收尾中"
        }
    }

    private func beginSessionActivity() {
        guard sessionActivity == nil else { return }
        sessionActivity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "滚动截图进行中（帧处理与预览刷新）")
    }

    private func endSessionActivity() {
        if let sessionActivity { ProcessInfo.processInfo.endActivity(sessionActivity) }
        sessionActivity = nil
    }
}
