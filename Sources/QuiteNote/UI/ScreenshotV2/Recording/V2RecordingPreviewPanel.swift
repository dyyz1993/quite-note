import SwiftUI
import AppKit
import AVFoundation
import Combine
import CoreMedia

// MARK: - 剪辑模型（纯值类型，原始时间轴秒域）

/// 一个保留段（成片 = 所有段按序拼接）
struct EditSegment: Identifiable, Equatable {
    let id = UUID()
    var start: Double
    var end: Double
    var length: Double { end - start }
}

/// 一段补录配音（独立 m4a 文件 + 在全片时间轴上的起止）
struct DubTake: Identifiable, Equatable {
    let id = UUID()
    var start: Double
    var end: Double
    var fileURL: URL
}

/// 一条字幕
struct CaptionChunk: Identifiable, Equatable {
    let id = UUID()
    var start: Double
    var end: Double
    var text: String
}

/// 音轨状态（音量 0...4，1 = 100%；>100% 默认开防破音软限幅，支持一键调响；#240）
struct AudioLaneState: Equatable {
    var volume: Double = 1
    var muted: Bool = false
    var softLimiter: Bool = true
    var isBoosted: Bool = false
    var volumeBeforeBoost: Double = 1
}

// MARK: - 窗口与控制器

final class V2RecordingPreviewPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        NotificationCenter.default.post(name: NSNotification.Name("RequestCloseRecordingEditor"), object: nil)
    }
}

/// 录屏预览工作台（剪映式快剪）：
/// 拖动轨道浏览 + 播放头拖动定位 + 分段剪辑（掐头去尾/分割/删除）
/// + 轨头音量静音 + 补录配音 + 自动字幕（macOS 26+）+ 直通导出
@MainActor
final class V2RecordingPreviewController: NSObject, NSWindowDelegate {
    static let shared = V2RecordingPreviewController()

    /// 快剪窗口的层级：压在主悬浮面板（`.mainMenu + 2`）和便利贴（`.mainMenu + 1`）上面。
    /// 以前是 `.floating`（3）——主面板展开着的时候正好盖住快剪的右半边，小屏上必现（#215，2026-12-10 测试机看帧）
    static let windowLevel: NSWindow.Level = .mainMenu + 3

    private var panel: NSPanel?
    private var player: AVPlayer?

    /// - Parameters:
    ///   - fileURL: 已落盘的录制文件
    ///   - screen: 录制所在屏（传了就居中到该屏；nil 时退回面板当前屏，再退回 panel.center()）
    func show(fileURL: URL, on screen: NSScreen? = nil) {
        if panel == nil {
            let p = V2RecordingPreviewPanel(
                contentRect: NSRect(x: 0, y: 0, width: 980, height: 720),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            p.title = "快剪"
            // 先设 isFloatingPanel 再设 level：它会把它重置回 .floating
            p.isFloatingPanel = true
            p.level = Self.windowLevel
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.delegate = self
            p.appearance = NSAppearance(named: .darkAqua)
            p.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0)
            p.minSize = NSSize(width: 780, height: 580)
            panel = p
        }

        player?.pause()
        player = nil

        let player = AVPlayer(playerItem: AVPlayerItem(url: fileURL))
        player.automaticallyWaitsToMinimizeStalling = true
        self.player = player

        panel?.title = fileURL.deletingPathExtension().lastPathComponent
        panel?.contentView = NSHostingView(
            rootView: V2RecordingEditorView(fileURL: fileURL, player: player))
        // 居中到录制所在屏（panel.center() 在多屏下可能甩到别的屏）
        if let panel = panel {
            // 未显式传屏时回退到面板当前所在屏（导出重开场景），保持窗口不跳屏
            if let frame = (screen ?? panel.screen)?.visibleFrame {
                panel.setFrameOrigin(NSPoint(
                    x: frame.midX - panel.frame.width / 2,
                    y: frame.midY - panel.frame.height / 2
                ))
            } else {
                panel.center()
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)

        DiagnosticCenter.info("Recording", "快剪窗口已打开：\(fileURL.lastPathComponent)")
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NotificationCenter.default.post(name: NSNotification.Name("RequestCloseRecordingEditor"), object: nil)
        return false
    }

    /// 快剪窗口现在在屏幕上吗（录屏收尾时用它判断「有没有别的窗口接手前台」，#195）
    var isShown: Bool { panel?.isVisible == true }

    func close() {
        player?.pause()
        player = nil
        panel?.orderOut(nil)
        // 快剪是本 App 在录屏期间唯一取 key 的窗口：它一关，前台要还给录屏前的应用（#195）
        ScreenshotService.shared.onRecordingUIDidClose?()
    }
}

// MARK: - 播放状态模型

final class V2PlaybackModel: ObservableObject {
    let player: AVPlayer
    @Published private(set) var isPlaying = false
    @Published private(set) var isReady = false
    @Published private(set) var isBuffering = false
    @Published fileprivate(set) var currentTime: Double = 0

    private var timeObserverToken: Any?
    private var statusObservation: NSKeyValueObservation?
    private var currentItemObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var itemKeepUpObservation: NSKeyValueObservation?
    private var itemBufferEmptyObservation: NSKeyValueObservation?
    private var wantsToPlay = false

    init(player: AVPlayer) {
        self.player = player
        timeObserverToken = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] time in
            self?.currentTime = max(0, time.seconds)
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            DispatchQueue.main.async {
                self?.isPlaying = (player.timeControlStatus == .playing)
                self?.updateBuffering()
            }
        }
        currentItemObservation = player.observe(\.currentItem, options: [.initial, .new]) { [weak self] player, _ in
            DispatchQueue.main.async {
                self?.observeCurrentItem(player.currentItem)
            }
        }
    }

    deinit {
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
        }
        statusObservation?.invalidate()
        currentItemObservation?.invalidate()
        itemStatusObservation?.invalidate()
        itemKeepUpObservation?.invalidate()
        itemBufferEmptyObservation?.invalidate()
    }

    func toggle() {
        if player.timeControlStatus == .playing {
            player.pause()
            wantsToPlay = false
        } else {
            if let itemDuration = player.currentItem?.duration,
               CMTIME_IS_NUMERIC(itemDuration),
               currentTime >= itemDuration.seconds - 0.05 {
                player.seek(to: .zero)
                currentTime = 0
            }
            playWhenReady()
        }
    }

    func pause() {
        wantsToPlay = false
        player.pause()
    }

    /// 等待 AVPlayerItem 就绪后再播放，避免打开窗口时和波形分析同时抢解码资源。
    func playWhenReady() {
        wantsToPlay = true
        playIfReady()
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = seconds
    }

    private func observeCurrentItem(_ item: AVPlayerItem?) {
        itemStatusObservation?.invalidate()
        itemKeepUpObservation?.invalidate()
        itemBufferEmptyObservation?.invalidate()
        isReady = false
        isBuffering = false

        guard let item else { return }
        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                self?.isReady = item.status == .readyToPlay
                self?.updateBuffering()
                self?.playIfReady()
            }
        }
        itemKeepUpObservation = item.observe(\.isPlaybackLikelyToKeepUp, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateBuffering() }
        }
        itemBufferEmptyObservation = item.observe(\.isPlaybackBufferEmpty, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateBuffering() }
        }
    }

    private func playIfReady() {
        guard wantsToPlay,
              let item = player.currentItem,
              item.status == .readyToPlay else { return }
        player.play()
    }

    private func updateBuffering() {
        guard let item = player.currentItem else {
            isBuffering = false
            return
        }
        isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            || (isPlaying && !item.isPlaybackLikelyToKeepUp && !item.isPlaybackBufferEmpty)
    }
}

// MARK: - 视频画面层

private final class PlayerLayerNSView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayer()
    }

    private func setupLayer() {
        wantsLayer = true
        layer = playerLayer
    }

    override func layout() {
        super.layout()
        playerLayer.frame = bounds
    }
}

private struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerNSView {
        let view = PlayerLayerNSView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ nsView: PlayerLayerNSView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
    }
}

// MARK: - 编辑器主视图

struct V2RecordingEditorView: View {
    private struct EditorSnapshot: Equatable {
        var segments: [EditSegment]
        var laneStates: [AudioLaneState]
        var dubState: AudioLaneState
        var dubTakes: [DubTake]
        var captions: [CaptionChunk]
        var captionsOn: Bool
        var selectedSegmentID: UUID?
    }

    let fileURL: URL
    let player: AVPlayer

    @StateObject private var playback: V2PlaybackModel
    @StateObject private var assetInfo = V2RecordingAssetInfo()

    // 分段剪辑
    @State private var segments: [EditSegment] = []
    @State private var selectedSegmentID: UUID?
    @State private var zoom: Double = 40          // px / 秒（打开时自动适配到整片可见）
    @State private var viewportWidth: CGFloat = 0
    @State private var zoomFitted = false
    @State private var t: Double = 0              // 播放头（原始时间轴）
    @State private var undoStack: [EditorSnapshot] = []
    @State private var redoStack: [EditorSnapshot] = []

    // 音轨（与 assetInfo.waveforms 一一对应）+ 配音轨
    @State private var laneStates: [AudioLaneState] = []
    @State private var dubState = AudioLaneState()
    @State private var dubTakes: [DubTake] = []

    // 字幕
    @State private var captions: [CaptionChunk] = []
    @State private var captionsOn = false
    @State private var captionBusy = false
    @State private var editingCaption: CaptionChunk?

    // 配音
    @State private var dubRecorder: V2DubRecorder?
    @State private var dubTake: DubTake?
    @State private var dubLevel: Float = 0
    @State private var dubBusy = false
    @State private var dubStartTask: Task<Void, Never>?

    // 吸附与杂项（#240：全手势统一吸附到转场 / 开口停顿 / 片段边界）
    @State private var snapEnabled = true
    @State private var activeSnapHit: V2RecordingSnap.Hit?
    @State private var isTimelineDragging = false
    @State private var trimDragBase: [EditSegment]?
    @State private var panBaseOriginal: Double?
    @State private var lastSnapHitKey: String?
    @State private var volumePopoverLane: Int?
    @State private var playbackRate: Float = 1
    @State private var isExporting = false
    @State private var hasBuiltEditedComposition = false
    @State private var copied = false
    /// 有 GIF 正在转（#202）：底栏的「导出 GIF」变灰
    @State private var gifExporting = false
    @State private var savedToNotes = false
    @State private var rebuildTask: Task<Void, Never>?
    @State private var showCloseConfirmation = false

    private let dubColor = Color(red: 245/255, green: 158/255, blue: 11/255)
    private let capColor = Color(red: 34/255, green: 197/255, blue: 94/255)

    private var duration: Double { max(0.001, assetInfo.duration) }
    private var keepDuration: Double { segments.reduce(0) { $0 + $1.length } }
    private var dubbing: Bool { dubTake != nil }
    private var hasEdits: Bool { segments.count > 1 || (segments.first.map { $0.start > 0.01 || $0.end < duration - 0.01 } ?? false) }
    private var hasUnsavedChanges: Bool {
        hasEdits
            || !dubTakes.isEmpty
            || !captions.isEmpty
            || captionsOn
            || laneStates.contains { $0.muted || abs($0.volume - 1) > 0.01 }
            || dubState.muted
            || abs(dubState.volume - 1) > 0.01
    }
    private var selectedIndex: Int? { segments.firstIndex(where: { $0.id == selectedSegmentID }) }

    init(fileURL: URL, player: AVPlayer) {
        self.fileURL = fileURL
        self.player = player
        _playback = StateObject(wrappedValue: V2PlaybackModel(player: player))
    }

    // MARK: 时间映射（原始 ↔ 成片）

    private func timelineTime(fromOriginal o: Double) -> Double {
        var acc: Double = 0
        for g in segments {
            if o <= g.start { return acc }
            if o >= g.end { acc += g.length } else { return acc + (o - g.start) }
        }
        return acc
    }

    private func originalTime(fromTimeline x: Double) -> Double {
        var remaining = max(0, x)
        for g in segments {
            if remaining <= g.length { return g.start + remaining }
            remaining -= g.length
        }
        return segments.last?.end ?? 0
    }

    /// 播放头显示用的原始时间
    private var displayOriginal: Double {
        min(duration, max(0, originalTime(fromTimeline: playback.currentTime)))
    }

    var body: some View {
        VStack(spacing: 0) {
            playerArea
            controlBar
            timelineSection
            footer
        }
        .onAppear {
            segments = [EditSegment(start: 0, end: duration > 0.001 ? duration : 1)]
            // 剪映默认选中当前片段：打开即有把手可掐头去尾
            selectedSegmentID = segments.first?.id
            assetInfo.load(fileURL: fileURL)
            playback.playWhenReady()
        }
        .onChange(of: assetInfo.duration) { newValue in
            if segments.count == 1, let first = segments.first, first.end <= 0.001 || first.end == 1 {
                segments = [EditSegment(start: 0, end: newValue)]
                selectedSegmentID = segments.first?.id
            }
            fitZoomIfNeeded(duration: newValue)
        }
        .onChange(of: assetInfo.waveforms.count) { count in
            laneStates = Array(repeating: AudioLaneState(), count: count)
        }
        // 选中态在点击片段、擦洗播放头和分割/删除后保持与当前编辑对象一致。
        .onChange(of: segments) { _ in
            // 初始整段只是编辑器的占位状态，不要立刻重建同一个 AVPlayerItem。
            guard hasBuiltEditedComposition || hasEdits else { return }
            schedulePlaybackRebuild()
        }
        .onChange(of: laneStates) { _ in
            let changed = laneStates.contains { $0.muted || abs($0.volume - 1) > 0.01 }
            guard hasBuiltEditedComposition || changed else { return }
            schedulePlaybackRebuild()
        }
        .onChange(of: dubState) { _ in schedulePlaybackRebuild() }
        .onChange(of: dubTakes) { _ in schedulePlaybackRebuild() }
        .onReceive(V2GIFExportController.shared.$progress) { gifExporting = $0 != nil }
        .onReceive(playback.$currentTime) { current in
            tick(current: current)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("RequestCloseRecordingEditor"))) { _ in
            requestClose()
        }
        .onDisappear {
            rebuildTask?.cancel()
            dubStartTask?.cancel()
            dubStartTask = nil
            cancelDubbingIfNeeded()
        }
        .alert("放弃当前剪辑？", isPresented: $showCloseConfirmation) {
            Button("继续编辑", role: .cancel) { }
            Button("放弃修改", role: .destructive) {
                V2RecordingPreviewController.shared.close()
            }
        } message: {
            Text("原始录屏仍会保留，当前未导出的剪辑会被放弃。")
        }
    }

    /// 周期回调：配音生长 / 成片循环
    private func tick(current: Double) {
        let original = originalTime(fromTimeline: current)
        // 播放、拖动和滚轮共用同一个原始时间基准，避免播放后 t 仍停留在旧位置。
        t = original
        if dubbing {
            dubTake?.end = min(duration, original)
        } else if playback.isPlaying,
                  RecordingEditLoop.shouldRestart(currentTime: current, keepDuration: keepDuration,
                                                  duration: assetInfo.duration) {
            playback.seek(to: 0)   // 成片循环（真实时长没读到就不循环，见 RecordingEditLoop）
        }
    }

    // MARK: 播放区

    private var playerArea: some View {
        ZStack {
            PlayerLayerView(player: player)
                .background(Color.black)

            if !playback.isPlaying && !dubbing {
                Button(action: { playback.toggle() }) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 68, height: 68)
                        .background(Circle().fill(Color.black.opacity(0.45)))
                        .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .shadow(radius: 12)
            }

            if playback.isBuffering {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("正在准备播放…")
                        .font(.themeCaption)
                        .foregroundColor(.white.opacity(0.9))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.black.opacity(0.55)))
            }

            VStack {
                HStack {
                    Text("\(timeLabel(displayOriginal)) / \(timeLabel(keepDuration))")
                        .font(.themeCaption)
                        .monospacedDigit()
                        .foregroundColor(.white.opacity(0.9))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.black.opacity(0.4)))
                    Spacer()
                    if dubbing {
                        HStack(spacing: 6) {
                            Circle().fill(Color.themeRed500).frame(width: 8, height: 8)
                                .opacity(dubLevel > 0.25 ? 1 : 0.3)
                            Text("配音中 · 跟着画面说话")
                                .font(.themeCaption)
                                .foregroundColor(.white)
                            AudioLevelBars(level: dubLevel, color: dubColor)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(dubColor.opacity(0.92)))
                    }
                }
                .padding(12)
                Spacer()
            }

            // 字幕叠加（烧录效果的预览）
            if captionsOn, let cap = currentCaption {
                Text(cap.text)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.35)))
                    .padding(.bottom, 20)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .allowsHitTesting(false)
            }
        }
        .frame(minHeight: 230)
        .contentShape(Rectangle())
        .onTapGesture { if !dubbing { playback.toggle() } }
    }

    private var currentCaption: CaptionChunk? {
        let original = displayOriginal
        return captions.first { original >= $0.start && original <= $0.end }
    }

    // MARK: 控制条

    private var controlBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: ThemeSpacing.px2.rawValue) {
                Button(action: { if !dubbing { playback.toggle() } }) {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Color.themeGray900)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.white))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.space, modifiers: [])
                .help("播放 / 暂停（空格）")

                Text(timeLabelPrecise(displayOriginal))
                    .font(.themeBody.weight(.semibold))
                    .monospacedDigit()
                    .fixedSize()
                Text("/ \(timeLabel(keepDuration))")
                    .font(.themeCaption)
                    .monospacedDigit()
                    .fixedSize()
                    .foregroundColor(.themeTextTertiary)

                if let selectedIndex, segments.indices.contains(selectedIndex) {
                    let selected = segments[selectedIndex]
                    Text("片段 \(selectedIndex + 1)/\(segments.count) · \(timeLabel(selected.length))")
                        .font(.themeCaptionSmall)
                        .monospacedDigit()
                        .foregroundColor(.themeBlue300)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.themeBlue600.opacity(0.18)))
                        .help("当前选中片段。拖动时间线两侧白色把手修剪")
                }

                Spacer()

                // 转场跳转与磁吸开关（#240）
                HStack(spacing: 4) {
                    let hasPrevCut = V2RecordingSnap.adjacentCut(from: displayOriginal, direction: -1, cuts: assetInfo.sceneCuts) != nil
                    let hasNextCut = V2RecordingSnap.adjacentCut(from: displayOriginal, direction: 1, cuts: assetInfo.sceneCuts) != nil
                    Button(action: { stepSceneCut(direction: -1) }) {
                        LucideView(name: .chevronLeft, size: 13, color: hasPrevCut ? .themeTextPrimary : .themeTextTertiary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasPrevCut || dubbing || editingCaption != nil || volumePopoverLane != nil)
                    .opacity(hasPrevCut && !dubbing ? 1 : 0.35)
                    .keyboardShortcut(.upArrow, modifiers: [])
                    .help("上一个转场（↑）")

                    Button(action: { stepSceneCut(direction: 1) }) {
                        LucideView(name: .chevronRight, size: 13, color: hasNextCut ? .themeTextPrimary : .themeTextTertiary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasNextCut || dubbing || editingCaption != nil || volumePopoverLane != nil)
                    .opacity(hasNextCut && !dubbing ? 1 : 0.35)
                    .keyboardShortcut(.downArrow, modifiers: [])
                    .help("下一个转场（↓）")

                    Button(action: {
                        snapEnabled.toggle()
                        if !snapEnabled {
                            activeSnapHit = nil
                            lastSnapHitKey = nil
                        }
                    }) {
                        HStack(spacing: 4) {
                            LucideView(name: .magnet, size: 12, color: snapEnabled ? .themeBlue300 : .themeTextSecondary)
                            Text("吸附")
                                .font(.themeCaption)
                                .foregroundColor(snapEnabled ? .themeBlue300 : .themeTextSecondary)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(snapEnabled ? Color.themeBlue600.opacity(0.30) : Color.themeGray700)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(snapEnabled ? Color.themeBlue500.opacity(0.70) : Color.clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("拖播放头、轨道或把手时，吸附到转场与开口/停顿位置")
                }

                Spacer()

                Menu {
                    ForEach([0.5, 1.0, 1.5, 2.0], id: \.self) { rate in
                        Button(String(format: "%.1fx", rate)) { setPlaybackRate(Float(rate)) }
                    }
                } label: {
                    Label(String(format: "%.1fx", playbackRate), systemImage: "speedometer")
                        .font(.themeCaption)
                        .fixedSize()
                        .monospacedDigit()
                }
                .menuIndicator(.hidden)
                .help("播放速度（仅预览，不影响导出成片速度）")

                HStack(spacing: 3) {
                    Button(action: { zoom = max(10, zoom / 1.35) }) { Image(systemName: "minus") }
                        .frame(width: 26, height: 26)
                    Text("\(Int(zoom))px/s").frame(minWidth: 44)
                    Button(action: { zoom = min(400, zoom * 1.35) }) { Image(systemName: "plus") }
                        .frame(width: 26, height: 26)
                }
                .font(.themeCaption)
                .foregroundColor(.themeTextSecondary)
                .buttonStyle(.plain)
                .help("时间线缩放")
            }

            Divider()

            HStack(spacing: ThemeSpacing.px2.rawValue) {
                Text("剪辑")
                    .font(.themeCaptionSmall.weight(.semibold))
                    .foregroundColor(.themeTextTertiary)

                if hasEdits && keepDuration < duration - 0.01 {
                    Label("黄色区域：已删除 · ⌘Z 恢复", systemImage: "exclamationmark.triangle.fill")
                        .font(.themeCaptionSmall)
                        .foregroundColor(.themeYellow300)
                        .help("黄色区域代表当前被剪掉的内容；按 ⌘Z 或点击撤销即可恢复")
                }

                toolButton(icon: "scissors", title: "分割", disabled: !canSplit) { splitAtPlayhead() }
                    .keyboardShortcut("b", modifiers: .command)
                toolButton(icon: "arrow.left", title: "删左侧", disabled: !canTrimLeft) { trimSelectedLeft() }
                toolButton(icon: "arrow.right", title: "删右侧", disabled: !canTrimRight) { trimSelectedRight() }
                toolButton(icon: "trash", title: "删除段",
                           disabled: segments.count < 2 || selectedIndex == nil) { deleteSelected() }
                    .keyboardShortcut(.delete, modifiers: [])

                Divider().frame(height: 22)

                toolButton(icon: dubBusy ? "hourglass" : (dubbing ? "stop.fill" : "mic.fill"),
                           title: dubBusy ? "配音处理中…" : (dubbing ? "结束配音" : "补录配音"),
                           prominent: dubbing, disabled: dubBusy) { toggleDub() }
                if V2CaptionTranscriber.available {
                    toolButton(icon: captionBusy ? "hourglass" : "captions.bubble",
                               title: captionBusy ? "识别中…" : (captions.isEmpty ? "自动字幕" : (captionsOn ? "字幕 · 开" : "字幕 · 关")),
                               disabled: captionBusy || (captions.isEmpty && !canTranscribe)) { toggleCaptions() }
                }

                Spacer()

                toolButton(icon: "arrow.uturn.backward", title: "撤销 / 恢复", disabled: undoStack.isEmpty) { undo() }
                    .keyboardShortcut("z", modifiers: .command)
                toolButton(icon: "arrow.uturn.forward", title: "重做", disabled: redoStack.isEmpty) { redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                toolButton(icon: "square.and.arrow.up", title: isExporting ? "导出中…" : "导出成片",
                           prominent: true, disabled: isExporting || dubbing || dubBusy) { exportFinal() }
            }
        }
        .padding(.horizontal, ThemeSpacing.px4.rawValue)
        .padding(.vertical, ThemeSpacing.px3.rawValue)
        .background(Color.themeGray800.opacity(0.6))
    }

    private func toolButton(icon: String, title: String, prominent: Bool = false,
                            disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.themeCaption)
                .fixedSize()
                .foregroundColor(prominent ? .white : .themeTextPrimary)
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(prominent ? Color.themeBlue600 : Color.themeGray700)
                )
                .opacity(disabled ? 0.35 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(title)
    }

    // MARK: 时间线

    /// 停在某个标记上时返回命中的标记（用于播放头保持蓝色与标记高亮）
    private var markerAtPlayhead: V2RecordingSnap.Hit? {
        for cut in assetInfo.sceneCuts where abs(cut - displayOriginal) < 0.005 {
            return V2RecordingSnap.Hit(time: cut, kind: .sceneCut)
        }
        for lane in assetInfo.waveforms {
            for marker in lane.voiceMarkers where abs(marker.time - displayOriginal) < 0.005 {
                return V2RecordingSnap.Hit(
                    time: marker.time,
                    kind: marker.kind == .start ? .speechStart : .speechEnd
                )
            }
        }
        return nil
    }

    /// 汇总时间线吸附候选点：画面转场 + 各音轨开口/停顿 + 其他片段边界（可选带播放头）
    private func snapCandidates(excludingSegmentIndex: Int? = nil, includePlayhead: Bool = false) -> [V2RecordingSnap.Candidate] {
        var list: [V2RecordingSnap.Candidate] = []
        for cut in assetInfo.sceneCuts {
            list.append(.init(time: cut, kind: .sceneCut))
        }
        for lane in assetInfo.waveforms {
            for marker in lane.voiceMarkers {
                list.append(.init(time: marker.time, kind: marker.kind == .start ? .speechStart : .speechEnd))
            }
        }
        for (i, seg) in segments.enumerated() where i != excludingSegmentIndex {
            list.append(.init(time: seg.start, kind: .segmentEdge))
            list.append(.init(time: seg.end, kind: .segmentEdge))
        }
        if includePlayhead {
            list.append(.init(time: displayOriginal, kind: .playhead))
        }
        return list
    }

    private func updateSnapFeedback(hit: V2RecordingSnap.Hit?) {
        activeSnapHit = hit
        if let hit {
            if hit.key != lastSnapHitKey {
                HapticFeedbackManager.shared.softImpact()
                lastSnapHitKey = hit.key
            }
        } else {
            lastSnapHitKey = nil
        }
    }

    private func stepSceneCut(direction: Int) {
        guard !dubbing,
              let target = V2RecordingSnap.adjacentCut(from: displayOriginal, direction: direction, cuts: assetInfo.sceneCuts) else {
            return
        }
        if playback.isPlaying { playback.pause() }
        selectSegment(at: target)
        t = target
        playback.seek(to: timelineTime(fromOriginal: target))
        HapticFeedbackManager.shared.softImpact()
    }

    private func snapTimeLabel(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, (tenths % 600) / 10, tenths % 10)
    }

    private var timelineSection: some View {
        HStack(spacing: 0) {
            gutter
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let scroll = RecordingTimelineScroll.placement(
                    playhead: displayOriginal, zoom: zoom, duration: duration, viewportWidth: width)
                let visualHighlight = isTimelineDragging ? activeSnapHit : markerAtPlayhead
                let isSnappedStyle = visualHighlight != nil
                ZStack(alignment: .topLeading) {
                    // 半透明底（被删区域由 gap 覆盖层表达）
                    Color.themeGray900.opacity(0.25)
                    // 轨道内容（随播放头平移；不滚出自己的两头，见 RecordingTimelineScroll）
                    TrackContent(
                        segments: segments,
                        selectedID: selectedSegmentID,
                        thumbnails: assetInfo.thumbnails,
                        waveforms: assetInfo.waveforms,
                        laneStates: laneStates,
                        dubTakes: dubTakes,
                        dubGrowingEnd: dubTake?.end,
                        captions: captions,
                        sceneCuts: assetInfo.sceneCuts,
                        duration: duration,
                        zoom: zoom,
                        totalHeight: timelineHeight,
                        highlightedHit: visualHighlight,
                        onSegmentTap: { id, original in
                            guard !dubbing else { return }
                            if playback.isPlaying { playback.pause() }
                            selectedSegmentID = id
                            t = original
                            playback.seek(to: timelineTime(fromOriginal: original))
                        },
                        onHandleDrag: { index, isStart, g in handleTrim(index: index, isStart: isStart, g: g) },
                        onHandleEnd: {
                            trimDragBase = nil
                            isTimelineDragging = false
                            activeSnapHit = nil
                            lastSnapHitKey = nil
                        },
                        onCaptionTap: { cap in
                            pushUndo()
                            editingCaption = cap
                        },
                        onSeekOriginal: { original in
                            guard !dubbing else { return }
                            if playback.isPlaying { playback.pause() }
                            selectSegment(at: original)
                            t = original
                            playback.seek(to: timelineTime(fromOriginal: original))
                            HapticFeedbackManager.shared.softImpact()
                        })
                    .frame(width: duration * zoom, alignment: .topLeading)
                    .offset(x: scroll.content)
                    .gesture(panGesture(width: width))

                    // 拖动命中吸附时的浅蓝竖向光带 + 顶部「已吸附」小胶囊（#240）
                    if isTimelineDragging, let hit = activeSnapHit {
                        let snapX = scroll.content + CGFloat(hit.time * zoom)
                        Rectangle()
                            .fill(Color.themeBlue500.opacity(0.30))
                            .frame(width: 9, height: timelineHeight)
                            .offset(x: snapX - 4.5)
                            .allowsHitTesting(false)

                        Text("已吸附 · \(hit.kind.label) \(snapTimeLabel(hit.time))")
                            .font(.themeCaptionSmall)
                            .monospacedDigit()
                            .foregroundColor(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.themeBlue600.opacity(0.92)))
                            .overlay(Capsule().stroke(Color.themeBlue400, lineWidth: 1))
                            .position(x: min(max(68, snapX), max(68, width - 68)), y: 11)
                            .allowsHitTesting(false)
                    }

                    // 播放头（可拖动）：停在转场/开口或吸附命中时变蓝，否则纯白
                    Rectangle()
                        .fill(isSnappedStyle ? Color.themeBlue500 : Color.white)
                        .frame(width: 2, height: timelineHeight)
                        .offset(x: scroll.playhead - 1)
                        .allowsHitTesting(false)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isSnappedStyle ? Color.themeBlue500 : Color.white)
                        .frame(width: 12, height: 15)
                        .shadow(color: isSnappedStyle ? Color.themeBlue500.opacity(0.85) : Color.black.opacity(0.55), radius: isSnappedStyle ? 5 : 2)
                        .offset(x: scroll.playhead - 6, y: 2)
                        .allowsHitTesting(false)
                    Rectangle()
                        .fill(Color.clear)
                        .frame(width: 24, height: timelineHeight)
                        .contentShape(Rectangle())
                        .offset(x: scroll.playhead - 12)
                        .gesture(playheadDrag(width: width))
                }
                .onAppear {
                    // 记录视口宽度并尝试自动适配缩放（时长通常此刻还在分析，onChange 会兜底）
                    viewportWidth = width
                    fitZoomIfNeeded(duration: duration)
                }
            }
            .frame(height: timelineHeight)
        }
        .background(Color(red: 14/255, green: 21/255, blue: 36/255))
        // 滚轮/触控板横向滚动浏览时间线（跨越转场、开口/停顿或片段边界时轻震）
        .onScrollWheel { event in
            guard !dubbing else { return }
            let delta = event.scrollingDeltaX != 0 ? event.scrollingDeltaX : event.scrollingDeltaY
            guard delta != 0 else { return }
            if playback.isPlaying { playback.pause() }
            let base = displayOriginal
            let original = min(duration, max(0, base - Double(delta) / zoom))
            if crossedLandmark(from: base, to: original) {
                HapticFeedbackManager.shared.softImpact()
            }
            selectSegment(at: original)
            t = original
            playback.seek(to: timelineTime(fromOriginal: original))
        }
        .overlay(
            captionEditor.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        )
    }

    /// 剪映式自动适配：打开时缩放到整片刚好可见（短视频放大、长视频缩小到下限）。
    /// 留白和时间线的滚动用同一个数：放完正好贴着两边、不用滚。
    private func fitZoomIfNeeded(duration: Double) {
        guard !zoomFitted, duration > 0.2, viewportWidth > 100 else { return }
        zoom = min(400, max(10, Double(viewportWidth - RecordingTimelineScroll.inset * 2) / duration))
        zoomFitted = true
    }

    /// 倍速播放：音调补偿（变速不变调），重建播放后经 defaultRate 保持
    private func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        player.defaultRate = rate
        player.currentItem?.audioTimePitchAlgorithm = .timeDomain
        if player.timeControlStatus == .playing {
            player.rate = rate
        }
    }

    /// 滚轮跨越任一片段边界、画面转场或开口/停顿点时给一次轻震动反馈
    private func crossedLandmark(from old: Double, to new: Double) -> Bool {
        let lo = min(old, new), hi = max(old, new)
        if segments.contains(where: { ($0.start > lo && $0.start < hi) || ($0.end > lo && $0.end < hi) }) {
            return true
        }
        if assetInfo.sceneCuts.contains(where: { $0 > lo && $0 < hi }) {
            return true
        }
        return assetInfo.waveforms.contains { lane in
            lane.voiceMarkers.contains { $0.time > lo && $0.time < hi }
        }
    }

    /// 把手修剪：以拖拽起手时的分段快照为基准，统一吸附到转场、开口/停顿、播放头与相邻段边界
    private func handleTrim(index: Int, isStart: Bool, g: DragGesture.Value) {
        guard !dubbing, segments.indices.contains(index) else { return }
        if playback.isPlaying { playback.pause() }
        if trimDragBase == nil {
            trimDragBase = segments
            lastSnapHitKey = nil
            isTimelineDragging = true
            pushUndo()
        }
        guard var base = trimDragBase, base.indices.contains(index) else { return }
        var seg = base[index]
        let delta = Double(g.translation.width) / zoom
        let threshold = V2RecordingSnap.pixelThreshold(zoom: zoom)
        let candidates = snapCandidates(excludingSegmentIndex: index, includePlayhead: true)
        var hit: V2RecordingSnap.Hit?

        if isStart {
            let prevEnd = index > 0 ? base[index - 1].end : 0
            let upper = seg.end - 0.5
            let proposed = min(upper, max(prevEnd, seg.start + delta))
            if snapEnabled {
                hit = V2RecordingSnap.hit(
                    proposed: proposed,
                    lowerBound: prevEnd,
                    upperBound: upper,
                    candidates: candidates,
                    threshold: threshold
                )
            }
            seg.start = hit?.time ?? proposed
        } else {
            let nextStart = index < base.count - 1 ? base[index + 1].start : duration
            let lower = seg.start + 0.5
            let proposed = max(lower, min(nextStart, seg.end + delta))
            if snapEnabled {
                hit = V2RecordingSnap.hit(
                    proposed: proposed,
                    lowerBound: lower,
                    upperBound: nextStart,
                    candidates: candidates,
                    threshold: threshold
                )
            }
            seg.end = hit?.time ?? proposed
        }
        base[index] = seg
        segments = base
        updateSnapFeedback(hit: hit)
    }

    private var timelineHeight: CGFloat {
        RecordingTimelineMetrics.totalHeight(
            audioCount: laneStates.count,
            hasDub: !dubTakes.isEmpty || dubbing,
            hasCaptions: !captions.isEmpty
        )
    }

    /// 左侧轨头（画面 / 各音轨含一键调响与 0–400% 音量胶囊 / 配音 / 字幕）
    private var gutter: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("画面")
                    .font(.themeCaptionSmall)
                    .foregroundColor(.themeTextSecondary)
                Spacer()
            }
            .padding(.horizontal, 6)
            .padding(.top, 20)
            .frame(width: RecordingTimelineMetrics.gutterWidth, height: RecordingTimelineMetrics.visualHeight)

            ForEach(assetInfo.waveforms.indices, id: \.self) { i in
                RecordingLaneHeaderRow(
                    label: assetInfo.waveforms[i].label,
                    color: assetInfo.waveforms[i].color,
                    recommendedBoostGain: assetInfo.waveforms[i].recommendedBoostGain,
                    allowsBoost: true,
                    state: Binding(
                        get: { laneStates.indices.contains(i) ? laneStates[i] : AudioLaneState() },
                        set: { if laneStates.indices.contains(i) { laneStates[i] = $0 } }
                    ),
                    isPopoverOpen: Binding(
                        get: { volumePopoverLane == i },
                        set: { volumePopoverLane = $0 ? i : (volumePopoverLane == i ? nil : volumePopoverLane) }
                    ),
                    onCommitUndo: { pushUndo() }
                )
            }

            if !dubTakes.isEmpty || dubbing {
                RecordingLaneHeaderRow(
                    label: "配音",
                    color: dubColor,
                    recommendedBoostGain: 1.0,
                    allowsBoost: false,
                    state: $dubState,
                    isPopoverOpen: Binding(
                        get: { volumePopoverLane == -1 },
                        set: { volumePopoverLane = $0 ? -1 : (volumePopoverLane == -1 ? nil : volumePopoverLane) }
                    ),
                    onCommitUndo: { pushUndo() }
                )
            }

            if !captions.isEmpty {
                HStack {
                    Text("字幕").font(.themeCaptionSmall).foregroundColor(capColor)
                    Spacer()
                }
                .padding(.horizontal, 6)
                .frame(width: RecordingTimelineMetrics.gutterWidth, height: RecordingTimelineMetrics.laneStep)
            }
        }
        .background(Color.themeGray900.opacity(0.4))
    }

    // MARK: 手势

    private func scrubWithSnap(proposed: Double) {
        let clamped = min(duration, max(0, proposed))
        let hit: V2RecordingSnap.Hit? = snapEnabled
            ? V2RecordingSnap.hit(
                proposed: clamped,
                lowerBound: 0,
                upperBound: duration,
                candidates: snapCandidates(),
                threshold: V2RecordingSnap.pixelThreshold(zoom: zoom)
            )
            : nil
        let target = hit?.time ?? clamped
        updateSnapFeedback(hit: hit)
        selectSegment(at: target)
        t = target
        playback.seek(to: timelineTime(fromOriginal: target))
    }

    private func panGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { g in
                guard !dubbing else { return }
                if playback.isPlaying { playback.pause() }
                // 以起手时的原始时间为基准（t 会随移动更新，不能作基准）
                if panBaseOriginal == nil {
                    panBaseOriginal = displayOriginal
                    isTimelineDragging = true
                    lastSnapHitKey = nil
                }
                guard let base = panBaseOriginal else { return }
                let proposed = base - Double(g.location.x - g.startLocation.x) / zoom
                scrubWithSnap(proposed: proposed)
            }
            .onEnded { _ in
                panBaseOriginal = nil
                isTimelineDragging = false
                activeSnapHit = nil
                lastSnapHitKey = nil
            }
    }

    private func playheadDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                guard !dubbing else { return }
                if playback.isPlaying { playback.pause() }
                if panBaseOriginal == nil {
                    panBaseOriginal = displayOriginal
                    isTimelineDragging = true
                    lastSnapHitKey = nil
                }
                guard let base = panBaseOriginal else { return }
                let proposed = base + Double(g.location.x - g.startLocation.x) / zoom
                scrubWithSnap(proposed: proposed)
            }
            .onEnded { _ in
                panBaseOriginal = nil
                isTimelineDragging = false
                activeSnapHit = nil
                lastSnapHitKey = nil
            }
    }

    // MARK: 剪辑动作

    private var canSplit: Bool {
        guard let idx = selectedIndex else { return false }
        let seg = segments[idx]
        return displayOriginal > seg.start + 0.3 && displayOriginal < seg.end - 0.3
    }

    private var canTrimLeft: Bool {
        guard let idx = selectedIndex else { return false }
        let seg = segments[idx]
        return displayOriginal > seg.start + 0.3 && displayOriginal < seg.end - 0.5
    }

    private var canTrimRight: Bool {
        guard let idx = selectedIndex else { return false }
        let seg = segments[idx]
        return displayOriginal > seg.start + 0.5 && displayOriginal < seg.end - 0.3
    }

    private func splitAtPlayhead() {
        guard let idx = selectedIndex, canSplit else { return }
        pushUndo()
        selectedSegmentID = segments[idx].id
        let seg = segments[idx]
        segments.replaceSubrange(idx...idx, with: [
            EditSegment(start: seg.start, end: displayOriginal),
            EditSegment(start: displayOriginal, end: seg.end),
        ])
        selectedSegmentID = segments[idx].id
    }

    private func trimSelectedLeft() {
        guard let idx = selectedIndex, canTrimLeft else { return }
        pushUndo()
        segments[idx].start = min(displayOriginal, segments[idx].end - 0.5)
        t = segments[idx].start
        playback.seek(to: timelineTime(fromOriginal: t))
    }

    private func trimSelectedRight() {
        guard let idx = selectedIndex, canTrimRight else { return }
        pushUndo()
        segments[idx].end = max(displayOriginal, segments[idx].start + 0.5)
        t = segments[idx].end
        playback.seek(to: timelineTime(fromOriginal: t))
    }

    /// 播放头移动后，选中态跟随当前所在片段，避免“白框选中 A、分割实际作用于 B”的认知冲突。
    private func selectSegment(at original: Double) {
        if let idx = segments.firstIndex(where: { original >= $0.start && original <= $0.end }) {
            selectedSegmentID = segments[idx].id
        } else if let next = segments.firstIndex(where: { $0.start >= original }) {
            selectedSegmentID = segments[next].id
        } else {
            selectedSegmentID = segments.last?.id
        }
    }

    private func deleteSelected() {
        guard segments.count >= 2, let idx = selectedIndex else { return }
        pushUndo()
        segments.remove(at: idx)
        selectedSegmentID = segments[min(idx, segments.count - 1)].id
    }

    private func snapshot() -> EditorSnapshot {
        EditorSnapshot(
            segments: segments,
            laneStates: laneStates,
            dubState: dubState,
            dubTakes: dubTakes,
            captions: captions,
            captionsOn: captionsOn,
            selectedSegmentID: selectedSegmentID)
    }

    private func restore(_ snapshot: EditorSnapshot) {
        segments = snapshot.segments
        laneStates = snapshot.laneStates
        dubState = snapshot.dubState
        dubTakes = snapshot.dubTakes
        captions = snapshot.captions
        captionsOn = snapshot.captionsOn
        selectedSegmentID = snapshot.selectedSegmentID.flatMap { id in
            segments.contains(where: { $0.id == id }) ? id : nil
        } ?? segments.last?.id
        schedulePlaybackRebuild()
    }

    private func pushUndo() {
        undoStack.append(snapshot())
        redoStack.removeAll()
        if undoStack.count > 30 { undoStack.removeFirst() }
    }

    private func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(snapshot())
        restore(prev)
    }

    private func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(snapshot())
        restore(next)
    }

    // MARK: 配音

    private func toggleDub() {
        guard !dubBusy else { return }
        if !dubbing {
            startDub()
        } else {
            stopDub()
        }
    }

    private func startDub() {
        guard !dubBusy else { return }
        dubBusy = true
        // 麦克风授权（录制时未开麦的用户首次配音会走到这）
        dubStartTask = Task {
            let granted = await Self.requestMicPermission()
            guard !Task.isCancelled else {
                dubBusy = false
                dubStartTask = nil
                return
            }
            guard granted else {
                ScreenshotService.shared.announceRecordingError("麦克风权限未授予，无法配音")
                dubBusy = false
                dubStartTask = nil
                return
            }
            let recorder = V2DubRecorder()
            recorder.onLevel = { level in
                Task { @MainActor in dubLevel = level }
            }
            do {
                let url = try recorder.start()
                dubRecorder = recorder
                let take = DubTake(start: t, end: t, fileURL: url)
                pushUndo()
                dubTake = take
                dubTakes.append(take)
                playback.seek(to: timelineTime(fromOriginal: t))
                playback.toggleUnlessPlaying()
                dubBusy = false
                dubStartTask = nil
            } catch {
                ScreenshotService.shared.announceRecordingError("配音启动失败：\(error.localizedDescription)")
                dubBusy = false
                dubStartTask = nil
            }
        }
    }

    private func stopDub() {
        guard let recorder = dubRecorder, let take = dubTake else { return }
        dubBusy = true
        playback.pause()
        dubTake = nil
        dubLevel = 0
        Task {
            if let url = await recorder.stop() {
                if take.end - take.start < 0.4 {
                    try? FileManager.default.removeItem(at: url)
                    dubTakes.removeAll { $0.id == take.id }
                    ScreenshotService.shared.announceRecordingError("配音太短，已丢弃")
                } else {
                    if let idx = dubTakes.firstIndex(where: { $0.id == take.id }) {
                        dubTakes[idx].fileURL = url
                        dubTakes[idx].end = take.end
                    }
                    DiagnosticCenter.info("Recording", String(format: "配音完成：%.1fs → %@", take.end - take.start, url.lastPathComponent))
                }
            } else {
                dubTakes.removeAll { $0.id == take.id }
            }
            dubRecorder = nil
            dubBusy = false
            schedulePlaybackRebuild()
        }
    }

    /// 关闭编辑器时不能让麦克风录音器脱离界面继续运行；未完成的配音直接丢弃。
    private func cancelDubbingIfNeeded() {
        guard let recorder = dubRecorder else { return }
        dubRecorder = nil
        dubTake = nil
        dubBusy = false
        dubLevel = 0
        Task {
            if let url = await recorder.stop() {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private static func requestMicPermission() async -> Bool {
        if #available(macOS 14.0, *) {
            return await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        }
        return true
    }

    // MARK: 字幕

    private var canTranscribe: Bool {
        !dubTakes.isEmpty || assetInfo.waveforms.contains { $0.label == "麦克风" }
    }

    private func toggleCaptions() {
        pushUndo()
        if captions.isEmpty {
            generateCaptions()
        } else {
            captionsOn.toggle()
        }
    }

    private func generateCaptions() {
        captionBusy = true
        Task {
            do {
                var chunks: [CaptionChunk] = []
                if !dubTakes.isEmpty {
                    for take in dubTakes {
                        let raw = try await V2CaptionTranscriber.transcribe(fileURL: take.fileURL, offset: take.start)
                        chunks += raw.map { CaptionChunk(start: $0.start, end: $0.end, text: $0.text) }
                    }
                } else {
                    // 无配音：把原片的麦克风轨导出成临时 m4a 再识别
                    let tempURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent("QuiteNote-Cap-\(UUID().uuidString).m4a")
                    let asset = AVURLAsset(url: fileURL)
                    if let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) {
                        session.outputURL = tempURL
                        session.outputFileType = .m4a
                        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                            session.exportAsynchronously { cont.resume() }
                        }
                        if session.status == .completed {
                            let raw = try await V2CaptionTranscriber.transcribe(fileURL: tempURL, offset: 0)
                            chunks = raw.map { CaptionChunk(start: $0.start, end: $0.end, text: $0.text) }
                        }
                        try? FileManager.default.removeItem(at: tempURL)
                    }
                    if chunks.isEmpty {
                        throw NSError(domain: "QuiteNote.Caption", code: 3,
                                      userInfo: [NSLocalizedDescriptionKey: "没有可识别的音频（录屏时未开麦克风、也没有配音）"])
                    }
                }
                captions = chunks.sorted { $0.start < $1.start }
                captionsOn = true
                DiagnosticCenter.info("Recording", "字幕生成完成：\(captions.count) 条")
            } catch {
                ScreenshotService.shared.announceRecordingError(error.localizedDescription)
            }
            captionBusy = false
        }
    }

    /// 字幕编辑弹层
    @ViewBuilder
    private var captionEditor: some View {
        if let cap = editingCaption {
            VStack(spacing: 10) {
                Text("编辑字幕（\(timeLabel(cap.start)) – \(timeLabel(cap.end))）")
                    .font(.themeCaption)
                    .foregroundColor(.themeTextSecondary)
                TextField("字幕内容", text: Binding(
                    get: { editingCaption?.text ?? cap.text },
                    set: { newValue in
                        if let idx = captions.firstIndex(where: { $0.id == cap.id }) {
                            captions[idx].text = newValue
                        }
                    }))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 320)
                HStack {
                    Button("删除这条") {
                        captions.removeAll { $0.id == cap.id }
                        editingCaption = nil
                    }
                    .foregroundColor(.themeRed400)
                    Spacer()
                    Button("完成") { editingCaption = nil }
                        .keyboardShortcut(.defaultAction)
                }
                .buttonStyle(.borderless)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.themeGray900))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.themeBorderSubtle))
            .padding(20)
        }
    }

    // MARK: 合成与导出

    private func schedulePlaybackRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, !isExporting, !dubbing else { return }
            await rebuildPlayback()
        }
    }

    private func rebuildPlayback() async {
        let wasPlaying = playback.isPlaying
        let originalNow = originalTime(fromTimeline: playback.currentTime)
        hasBuiltEditedComposition = true

        if hasEdits || !dubTakes.isEmpty || laneStates.contains(where: { $0.muted || abs($0.volume - 1) > 0.01 }),
           let built = try? await buildComposition() {
            let item = AVPlayerItem(asset: built.composition)
            item.audioMix = built.mix
            player.replaceCurrentItem(with: item)
        } else {
            player.replaceCurrentItem(with: AVPlayerItem(asset: AVURLAsset(url: fileURL)))
        }

        playback.seek(to: timelineTime(fromOriginal: originalNow))
        if wasPlaying {
            playback.playWhenReady()
            if playbackRate != 1 {
                player.rate = playbackRate
            }
        }
    }

    /// 合成 = 分段视频 + 各音轨（静音/音量）+ 配音轨（映射到成片时间轴）
    private func buildComposition() async throws -> (composition: AVMutableComposition, mix: AVAudioMix?)? {
        let asset = AVURLAsset(url: fileURL)
        guard let videoSource = (try? await asset.loadTracks(withMediaType: .video))?.first,
              !segments.isEmpty else { return nil }

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }

        // 所有保留段必须按成片顺序连续插入；每次都插到 .zero 会让片段相互前插，
        // 导致分割/删除后预览顺序与时间线顺序不一致。
        var insertionTime = CMTime.zero
        for seg in segments {
            let range = CMTimeRange(start: CMTime(seconds: seg.start, preferredTimescale: 600),
                                    end: CMTime(seconds: seg.end, preferredTimescale: 600))
            try? videoTrack.insertTimeRanges([NSValue(timeRange: range)], of: [videoSource], at: insertionTime)
            insertionTime = insertionTime + range.duration
        }

        var mixParams: [AVMutableAudioMixInputParameters] = []
        let totalTimeline = keepDuration

        func registerVolume(_ state: AudioLaneState, track: AVCompositionTrack) {
            if let p = RecordingAudioBoost.makeAudioMixParameters(
                track: track,
                volume: state.volume,
                softLimiter: state.softLimiter,
                duration: totalTimeline
            ) {
                mixParams.append(p)
            }
        }

        // 源音轨：优先使用后台分析结果；用户如果在分析完成前就开始剪辑，
        // 直接从原资产加载，避免“剪辑后音频消失”。
        let sourceAudioTracks: [AVAssetTrack]
        if !assetInfo.audioTracks.isEmpty {
            sourceAudioTracks = assetInfo.audioTracks
        } else {
            sourceAudioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        }
        for (i, source) in sourceAudioTracks.enumerated() {
            let state = laneStates.indices.contains(i) ? laneStates[i] : AudioLaneState()
            guard !state.muted else { continue }
            guard let audioTrack = composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            var audioInsertionTime = CMTime.zero
            for seg in segments {
                let range = CMTimeRange(start: CMTime(seconds: seg.start, preferredTimescale: 600),
                                        end: CMTime(seconds: seg.end, preferredTimescale: 600))
                try? audioTrack.insertTimeRanges([NSValue(timeRange: range)], of: [source], at: audioInsertionTime)
                audioInsertionTime = audioInsertionTime + range.duration
            }
            registerVolume(state, track: audioTrack)
        }

        // 配音：每段 take 与各保留段求交，按映射位置插入（对齐成片时间轴）
        if !dubState.muted {
            for take in dubTakes {
                let dubAsset = AVURLAsset(url: take.fileURL)
                guard let dubSource = (try? await dubAsset.loadTracks(withMediaType: .audio))?.first,
                      let audioTrack = composition.addMutableTrack(
                        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                for seg in segments {
                    let s = max(seg.start, take.start)
                    let e = min(seg.end, take.end)
                    guard e - s > 0.05 else { continue }
                    let srcRange = CMTimeRange(start: CMTime(seconds: s - take.start, preferredTimescale: 600),
                                               duration: CMTime(seconds: e - s, preferredTimescale: 600))
                    let at = CMTime(seconds: timelineTime(fromOriginal: s), preferredTimescale: 600)
                    try? audioTrack.insertTimeRanges([NSValue(timeRange: srcRange)], of: [dubSource], at: at)
                }
                registerVolume(dubState, track: audioTrack)
            }
        }

        let mix = mixParams.isEmpty ? nil : {
            let m = AVMutableAudioMix()
            m.inputParameters = mixParams
            return m
        }()
        return (composition, mix)
    }

    /// 字幕烧录：装载字幕到自定义合成器（AVCoreAnimationTool 已从 macOS 26 SDK 移除）
    private func captionVideoComposition(for composition: AVMutableComposition) async -> AVVideoComposition? {
        guard captionsOn, !captions.isEmpty,
              let videoTrack = composition.tracks(withMediaType: .video).first,
              let size = try? await videoTrack.load(.naturalSize),
              size.width > 0 else { return nil }

        var loaded: [(CMTimeRange, String)] = []
        for cap in captions {
            let start = timelineTime(fromOriginal: cap.start)
            let end = timelineTime(fromOriginal: cap.end)
            guard end - start > 0.1 else { continue }
            loaded.append((CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                        duration: CMTime(seconds: end - start, preferredTimescale: 600)),
                           cap.text))
        }
        guard !loaded.isEmpty else { return nil }
        V2CaptionCompositor.activeCaptions = loaded

        let vc = AVMutableVideoComposition()
        vc.renderSize = size
        vc.frameDuration = CMTime(value: 1, timescale: 30)
        vc.customVideoCompositorClass = V2CaptionCompositor.self
        return vc
    }

    private func exportCurrentVersion() async throws -> URL {
        guard let built = try await buildComposition() else {
            throw V2TrimExporter.TrimError.exportFailed("内容为空")
        }
        let burn = await captionVideoComposition(for: built.composition)
        let trimmedURL = try await V2TrimExporter.export(
            composition: built.composition,
            audioMix: built.mix,
            videoComposition: burn)

        do {
            let directory: URL
            // 成片和原片落到同一个导出目录：已选的目录 → 「下载」→ 都没有才弹面板（#198）。
            // 跑在主线程的并发任务里，面板走 InTask 版本（#196）
            switch await UserExportDirectory.resolveForAutomaticExportInTask() {
            case .success(let resolved):
                directory = resolved
            case .failure(let error):
                throw error
            }
            return try V2RecordingFileFinalizer.finalizeEdited(
                tempURL: trimmedURL, sourceURL: fileURL, directory: directory)
        } catch {
            try? FileManager.default.removeItem(at: trimmedURL)
            throw error
        }
    }

    private func exportFinal() {
        guard !isExporting, !dubbing, !dubBusy else { return }
        isExporting = true

        Task {
            do {
                let outputURL = try await exportCurrentVersion()
                DiagnosticCenter.info("Recording", "成片导出完成（保留原片）：\(outputURL.lastPathComponent)")
                V2RecordingPreviewController.shared.show(fileURL: outputURL)
            } catch {
                ScreenshotService.shared.announceRecordingError(error.localizedDescription)
            }
            isExporting = false
        }
    }

    // MARK: 底栏

    /// 已开一键调响的音轨摘要（如「 · 麦克风已调响 319%」）
    private var boostedSummary: String {
        zip(assetInfo.waveforms.indices, laneStates).compactMap { index, state -> String? in
            guard state.isBoosted else { return nil }
            let label = assetInfo.waveforms.indices.contains(index) ? assetInfo.waveforms[index].label : "音频"
            return " · \(label)已调响 \(Int((state.volume * 100).rounded()))%"
        }.joined()
    }

    private var footer: some View {
        HStack(spacing: ThemeSpacing.px3.rawValue) {
            let removed = duration - keepDuration
            let dubSec = dubTakes.reduce(0.0) { $0 + $1.end - $1.start }
            Text("成片 \(timeLabel(keepDuration)) · \(segments.count) 段"
                 + (removed > 0.05 ? " · 已删 \(String(format: "%.1f", removed))s" : "")
                 + (dubSec > 0.05 ? " · 配音 \(Int(dubSec))s" : "")
                 + (captions.isEmpty ? "" : " · 字幕 \(captions.count) 条")
                 + boostedSummary)
                .font(.themeCaptionSmall)
                .monospacedDigit()
                .foregroundColor(hasEdits || !captions.isEmpty || !boostedSummary.isEmpty ? .themeYellow500 : .themeTextTertiary)

            Spacer()

            Button(action: copyPath) {
                Text(copied ? "已复制" : "复制路径")
                    .font(.themeCaptionSmall).fixedSize()
                    .foregroundColor(copied ? .themeStatusSuccess : .themeTextSecondary)
            }.buttonStyle(.plain)
            Button(action: { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }) {
                Label("在 Finder 中显示", systemImage: "folder")
                    .font(.themeCaptionSmall)
                    .fixedSize()
                    .foregroundColor(.themeTextSecondary)
            }.buttonStyle(.plain)
            // 导出 GIF（#202）。不配图标：这条底栏里「复制路径」「关闭」也是纯文字
            Button(action: exportGIF) {
                Text(gifExporting ? "正在转 GIF…" : "导出 GIF")
                    .font(.themeCaptionSmall)
                    .fixedSize()
                    .foregroundColor(gifExporting ? .themeTextTertiary : .themeTextSecondary)
            }
            .buttonStyle(.plain)
            .disabled(isExporting || gifExporting || dubbing || dubBusy)
            Button(action: saveToNotes) {
                Label(savedToNotes ? "已存入闪记" : (hasUnsavedChanges ? "导出并存入闪记" : "存入闪记"),
                      systemImage: savedToNotes ? "checkmark.circle.fill" : "tray.and.arrow.down.fill")
                    .font(.themeCaption)
                    .fixedSize()
            }
            .buttonStyle(.borderedProminent)
            .tint(savedToNotes ? .themeStatusSuccess : .themeBlue600)
            .controlSize(.small)
            .disabled(savedToNotes || isExporting || dubbing || dubBusy)
            Button(action: {
                NotificationCenter.default.post(name: NSNotification.Name("RequestCloseRecordingEditor"), object: nil)
            }) {
                Text("关闭").font(.themeCaptionSmall).fixedSize()
                    .foregroundColor(.themeTextSecondary)
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, ThemeSpacing.px4.rawValue)
        .padding(.vertical, ThemeSpacing.px2.rawValue)
        .background(Color.themeGray800.opacity(0.5))
    }

    /// 导出 GIF（#202）：没改动直接转原片；有改动先按当前剪辑导出一份临时成片再转（转完删掉），
    /// GIF 落到导出目录、进剪贴板，进度走轻提示
    private func exportGIF() {
        guard !isExporting, !gifExporting, !dubbing, !dubBusy else { return }
        isExporting = true
        Task {
            do {
                if hasUnsavedChanges {
                    guard let built = try await buildComposition() else {
                        throw V2TrimExporter.TrimError.exportFailed("内容为空")
                    }
                    let burn = await captionVideoComposition(for: built.composition)
                    let temporary = try await V2TrimExporter.export(
                        composition: built.composition, audioMix: built.mix, videoComposition: burn)
                    // 成片和原片落到同一个导出目录（#198）；跑在主线程的并发任务里，面板走 InTask 版本（#196）
                    switch await UserExportDirectory.resolveForAutomaticExportInTask() {
                    case .success(let directory):
                        V2GIFExportController.shared.start(
                            movieURL: temporary,
                            outputURL: V2GIFExportController.editedGIFURL(for: fileURL, in: directory),
                            removeSourceWhenDone: true)
                    case .failure(let error):
                        try? FileManager.default.removeItem(at: temporary)
                        throw error
                    }
                } else {
                    V2GIFExportController.shared.start(
                        movieURL: fileURL,
                        outputURL: V2GIFExportController.gifURL(for: fileURL, in: fileURL.deletingLastPathComponent()))
                }
            } catch {
                ScreenshotService.shared.announceRecordingError(error.localizedDescription)
            }
            isExporting = false
        }
    }

    private func requestClose() {
        guard !isExporting, !dubbing, !dubBusy else { return }
        if hasUnsavedChanges {
            showCloseConfirmation = true
        } else {
            V2RecordingPreviewController.shared.close()
        }
    }

    private func copyPath() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(fileURL.path, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
        }
    }

    private func saveToNotes() {
        guard !savedToNotes, !isExporting, !dubbing, !dubBusy else { return }
        let shouldExport = hasUnsavedChanges
        isExporting = true

        Task {
            do {
                let outputURL = shouldExport ? try await exportCurrentVersion() : fileURL
                ScreenshotService.shared.saveRecordingToFlashNotes(fileURL: outputURL, duration: keepDuration)
                savedToNotes = true
                DiagnosticCenter.info("Recording", "录屏已存入闪记：\(outputURL.lastPathComponent)")
            } catch {
                ScreenshotService.shared.announceRecordingError(error.localizedDescription)
            }
            isExporting = false
        }
    }

    /// 精确到 0.1 秒（控制条播放头用）：吸附到转场 / 开口停顿时能看清落点
    private func timeLabelPrecise(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, (tenths % 600) / 10, tenths % 10)
    }

    private func timeLabel(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - 播放辅助

private extension V2PlaybackModel {
    func toggleUnlessPlaying() {
        if !isPlaying {
            playFromZeroIfNeededAndPlay()
        }
    }

    func playFromZeroIfNeededAndPlay() {
        if let itemDuration = player.currentItem?.duration,
           CMTIME_IS_NUMERIC(itemDuration),
           currentTime >= itemDuration.seconds - 0.05 {
            player.seek(to: .zero)
            currentTime = 0
        }
        player.play()
    }
}

// MARK: - 轨道内容（track 坐标系，宽 = duration × zoom）

private struct TrackContent: View {
    let segments: [EditSegment]
    let selectedID: UUID?
    let thumbnails: [NSImage]
    let waveforms: [V2RecordingAssetInfo.WaveformTrack]
    let laneStates: [AudioLaneState]
    let dubTakes: [DubTake]
    let dubGrowingEnd: Double?
    let captions: [CaptionChunk]
    let sceneCuts: [Double]
    let duration: Double
    let zoom: Double
    let totalHeight: CGFloat
    let highlightedHit: V2RecordingSnap.Hit?
    /// 片段点击同时完成“选中 + 定位”，避免外层时间线再抢一次点击。
    var onSegmentTap: ((UUID, Double) -> Void)?
    var onHandleDrag: ((Int, Bool, DragGesture.Value) -> Void)?
    var onHandleEnd: (() -> Void)?
    var onCaptionTap: ((CaptionChunk) -> Void)?
    var onSeekOriginal: ((Double) -> Void)?
    @State private var hoveredSegmentID: UUID?

    private var highlightedCutTime: Double? {
        guard let hit = highlightedHit, hit.kind == .sceneCut else { return nil }
        return hit.time
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ruler
            thumbs
            waveLanes
            dubLane
            captionLane
            gapOverlays
            segmentFrames
            RecordingVoiceMarkersOverlay(
                waveforms: waveforms,
                zoom: zoom,
                highlightedHit: highlightedHit,
                onSeek: { onSeekOriginal?($0) }
            )
            RecordingSceneMarkersOverlay(
                sceneCuts: sceneCuts,
                zoom: zoom,
                totalHeight: totalHeight,
                highlightedTime: highlightedCutTime,
                onSeek: { onSeekOriginal?($0) }
            )
        }
    }

    // MARK: 刻度尺（自适应）

    private var ruler: some View {
        Canvas { context, size in
            let labelStep: Double = zoom >= 60 ? 1 : zoom >= 25 ? 5 : 10
            let minorStep = labelStep / 5
            var sec: Double = 0
            while sec <= duration + 0.001 {
                let x = sec * zoom
                let major = abs(sec.truncatingRemainder(dividingBy: labelStep)) < 0.001
                let h: CGFloat = major ? 9 : 4
                let path = Path(CGRect(x: x, y: RecordingTimelineMetrics.rulerHeight - h, width: 1, height: h))
                context.fill(path, with: .color(major ? Color(red: 107/255, green: 121/255, blue: 148/255) : Color(red: 61/255, green: 74/255, blue: 104/255)))
                if major {
                    let label = "\(Int(sec / 60)):\(String(format: "%02d", Int(sec.truncatingRemainder(dividingBy: 60))))"
                    context.draw(Text(label).font(.system(size: 9.5)).foregroundColor(Color(red: 139/255, green: 149/255, blue: 171/255)),
                                 at: CGPoint(x: x, y: 6),
                                 anchor: RecordingTimelineScroll.labelAnchor(x: x, contentWidth: size.width))
                }
                sec += minorStep
            }
        }
        .frame(height: RecordingTimelineMetrics.rulerHeight)
    }

    private var thumbs: some View {
        // 剪映式平铺：格子宽度 ≈ 画面自然比例（44pt 高 ≈ 78pt 宽），数量按轨道长度算，
        // 从采样图里就近取样——不再是均分细条
        let naturalWidth: CGFloat = RecordingTimelineMetrics.thumbHeight * 16 / 9
        let trackWidth = duration * zoom
        let count = max(1, Int((trackWidth / naturalWidth).rounded()))
        let cellWidth = trackWidth / CGFloat(count)
        return HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { i in
                let sampleIndex = min(thumbnails.count - 1,
                                       i * max(1, thumbnails.count) / max(1, count))
                if thumbnails.indices.contains(sampleIndex) {
                    Image(nsImage: thumbnails[sampleIndex])
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: cellWidth, height: RecordingTimelineMetrics.thumbHeight)
                        .clipped()
                } else {
                    Color.themeGray700.frame(width: cellWidth, height: RecordingTimelineMetrics.thumbHeight)
                }
            }
        }
        .frame(width: trackWidth, height: RecordingTimelineMetrics.thumbHeight, alignment: .topLeading)
        .clipped()
        .padding(.top, RecordingTimelineMetrics.thumbTop)
    }

    // MARK: 波形轨

    @ViewBuilder
    private var waveLanes: some View {
        ForEach(waveforms.indices, id: \.self) { i in
            let state = laneStates.indices.contains(i) ? laneStates[i] : AudioLaneState()
            let lane = waveforms[i]
            RecordingWaveformCanvas(
                values: lane.values,
                speechRanges: lane.speechRanges,
                duration: duration,
                volume: state.volume,
                muted: state.muted,
                softLimiter: state.softLimiter,
                color: lane.color
            )
            .frame(width: duration * zoom, height: RecordingTimelineMetrics.laneHeight)
            .offset(y: RecordingTimelineMetrics.laneTop(at: i))
        }
    }

    @ViewBuilder
    private var dubLane: some View {
        if !dubTakes.isEmpty {
            ForEach(dubTakes) { take in
                let end = (take.id == dubTakes.last?.id && dubGrowingEnd != nil) ? dubGrowingEnd! : take.end
                RoundedRectangle(cornerRadius: 5)
                    .fill(dubColor.opacity(0.35))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(dubColor, lineWidth: 1.5))
                    .frame(width: max(6, (end - take.start) * zoom), height: RecordingTimelineMetrics.laneHeight)
                    .offset(x: take.start * zoom,
                            y: RecordingTimelineMetrics.laneTop(at: waveforms.count))
            }
        }
    }

    @ViewBuilder
    private var captionLane: some View {
        #if LEGACY_CI_SDK
        // The macOS 15 type checker cannot compile the full timeline in CI.
        EmptyView()
        #else
        if !captions.isEmpty {
            let laneY = RecordingTimelineMetrics.visualHeight
                + CGFloat(waveforms.count) * RecordingTimelineMetrics.laneStep
                + (dubTakes.isEmpty ? 0 : RecordingTimelineMetrics.laneStep) + 2
            ForEach(captions) { cap in
                CaptionLaneItem(
                    caption: cap,
                    zoom: zoom,
                    laneY: laneY,
                    color: capColor,
                    onTap: { onCaptionTap?(cap) }
                )
            }
        }
        #endif
    }

    #if !LEGACY_CI_SDK
    private struct CaptionLaneItem: View {
        let caption: CaptionChunk
        let zoom: Double
        let laneY: CGFloat
        let color: Color
        let onTap: () -> Void

        var body: some View {
            let duration = caption.end - caption.start
            let width = max(CGFloat(30), CGFloat(duration * zoom))
            let x = CGFloat(caption.start * zoom)
            Text(caption.text)
                .font(.system(size: 9.5))
                .foregroundColor(Color(red: 169 / 255, green: 232 / 255, blue: 191 / 255))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 5)
                .frame(width: width, height: 22, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.15)))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(color.opacity(0.55), lineWidth: 1)
                )
                .offset(x: x, y: laneY)
                .onTapGesture(perform: onTap)
        }
    }
    #endif

    // MARK: 被删空隙

    @ViewBuilder
    private var gapOverlays: some View {
        let topY = RecordingTimelineMetrics.rulerHeight
        let bottomY = RecordingTimelineMetrics.visualHeight
            + CGFloat(waveforms.count) * RecordingTimelineMetrics.laneStep
            + (dubTakes.isEmpty ? 0 : RecordingTimelineMetrics.laneStep) + 6
        let gaps = complement(of: segments, in: 0...duration)
        ForEach(gaps.indices, id: \.self) { i in
            let gap = gaps[i]
            let gapWidth = max(1, (gap.upperBound - gap.lowerBound) * zoom)
            ZStack {
                Color.themeYellow600.opacity(0.14)
                Rectangle()
                    .stroke(Color.themeYellow500.opacity(0.82),
                            style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                if gapWidth > 52 {
                    Text(gapWidth > 110 ? "已删除 · ⌘Z 恢复" : "已删除")
                        .font(.themeCaptionSmall)
                        .foregroundColor(.themeYellow300)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .fixedSize()
                }
            }
            .frame(width: gapWidth, height: bottomY - topY)
            .offset(x: gap.lowerBound * zoom, y: topY)
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture().onEnded { tap in
                    let original = gap.lowerBound + Double(tap.location.x) / zoom
                    onSeekOriginal?(min(gap.upperBound, max(gap.lowerBound, original)))
                }
            )
            .help("已删除区域 · ⌘Z 恢复")
        }
    }

    /// [0, d] 减去 segments 的补集
    private func complement(of segments: [EditSegment], in range: ClosedRange<Double>) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        var cursor = range.lowerBound
        for seg in segments.sorted(by: { $0.start < $1.start }) {
            if seg.start > cursor { result.append(cursor...min(seg.start, range.upperBound)) }
            cursor = max(cursor, seg.end)
        }
        if cursor < range.upperBound { result.append(cursor...range.upperBound) }
        return result.filter { $0.upperBound - $0.lowerBound > 0.02 }
    }

    // MARK: 段白框与把手

    @ViewBuilder
    private var segmentFrames: some View {
        let frameTop = RecordingTimelineMetrics.rulerHeight + 3
        let frameHeight = RecordingTimelineMetrics.visualHeight - frameTop
            + CGFloat(waveforms.count) * RecordingTimelineMetrics.laneStep
            + (dubTakes.isEmpty ? 0 : RecordingTimelineMetrics.laneStep)
        ForEach(segments.indices, id: \.self) { i in
            let seg = segments[i]
            let isSelected = seg.id == selectedID
            let isHovered = seg.id == hoveredSegmentID
            // 白框主体：填充整段矩形作为点击热区；选中态高亮明显（亮边+白罩+把手）
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(isSelected ? 0.10 : (isHovered ? 0.06 : 0.001)))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isSelected ? Color.white : Color.white.opacity(isHovered ? 0.9 : 0.55),
                                lineWidth: isSelected ? 3 : (isHovered ? 2 : 1.5))
                        .shadow(color: isSelected ? .white.opacity(0.6) : .clear, radius: 3)
                )
                .frame(width: seg.length * zoom, height: frameHeight)
                .offset(x: seg.start * zoom, y: frameTop)
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture().onEnded { tap in
                        let localTime = min(seg.length, max(0, Double(tap.location.x) / zoom))
                        onSegmentTap?(seg.id, seg.start + localTime)
                    }
                )
                .onHover { hovering in
                    hoveredSegmentID = hovering ? seg.id : nil
                }

            if isSelected {
                TrimHandleView()
                    .offset(x: seg.start * zoom - 13, y: RecordingTimelineMetrics.thumbTop + 9)
                    .gesture(handleDrag(index: i, isStart: true))
                TrimHandleView()
                    .offset(x: seg.end * zoom - 13, y: RecordingTimelineMetrics.thumbTop + 9)
                    .gesture(handleDrag(index: i, isStart: false))
            }
        }
    }

    private func handleDrag(index: Int, isStart: Bool) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in onHandleDrag?(index, isStart, g) }
            .onEnded { _ in onHandleEnd?() }
    }

    private var dubColor: Color { Color(red: 245/255, green: 158/255, blue: 11/255) }
    private var capColor: Color { Color(red: 34/255, green: 197/255, blue: 94/255) }
}

private struct TrimHandleView: View {
    var body: some View {
        ZStack {
            Color.clear
            RoundedRectangle(cornerRadius: 3)
                .fill(Color.white)
                .frame(width: 14, height: 46)
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.black.opacity(0.2), lineWidth: 1))
                .shadow(color: .black.opacity(0.4), radius: 2)
        }
        // 视觉把手保持 14pt，实际拖拽热区扩到 26pt，降低精准点击要求。
        .frame(width: 26, height: 46)
            .contentShape(Rectangle())
    }
}

private struct AudioLevelBars: View {
    let level: Float
    let color: Color

    var body: some View {
        HStack(spacing: 1.5) {
            ForEach(0..<3, id: \.self) { i in
                Capsule()
                    .fill(Color.white)
                    .frame(width: 2.5, height: barHeight(i))
            }
        }
        .frame(height: 14, alignment: .bottom)
        .animation(.linear(duration: 0.08), value: level)
    }

    private func barHeight(_ index: Int) -> CGFloat {
        let thresholds: [Float] = [0.04, 0.22, 0.5]
        let spans: [Float] = [0.28, 0.4, 0.5]
        let value = max(0, min(1, (level - thresholds[index]) / spans[index]))
        return 3 + CGFloat(value) * 11
    }
}
