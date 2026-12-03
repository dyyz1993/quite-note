import AppKit
import AVFoundation

/// 跑在 XCTest 进程里时不真发声：`swift test` 跑在开发机 / 测试机上，不该突然响
private let soundSilencedForTestRunner = NSClassFromString("XCTestCase") != nil

/// 音效播放器的最小抽象（包一层 AVAudioPlayer；单测用假对象）
protocol SoundPlaying: AnyObject {
    /// 按系统音效名（`/System/Library/Sounds/<name>.aiff`）载入；找不到返回 nil
    static func load(name: String) -> Self?
    /// 音量 0...1
    var volume: Float { get set }
    /// 预热：把音频队列建好（进程里第一次会初始化 CoreAudio，可能卡好几秒），不发声
    func prepare()
    func stop()
    func play()
}

/// macOS 系统音效播放器。所有方法只在 `SoundEffectManager.playbackQueue` 上被调用。
///
/// 不用 `NSSound`：它底下就是 AVAudioPlayer，而且第一次 `play()` 会在调用线程上同步初始化 CoreAudio
/// （2026-12-03 测试机 hang-sample 实锤：`-[NSSound play]` → `AudioQueueNewOutput` → `HALSystem::InitializeDevices`
/// → `AudioDriverPlugInOpen` → `IOServiceOpen`，主线程卡了 ≥ 2 秒）。
final class SystemSoundPlayer: SoundPlaying {
    private let player: AVAudioPlayer

    private init(player: AVAudioPlayer) {
        self.player = player
    }

    static func load(name: String) -> SystemSoundPlayer? {
        let url = URL(fileURLWithPath: "/System/Library/Sounds/\(name).aiff")
        guard FileManager.default.fileExists(atPath: url.path),
              let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
        return SystemSoundPlayer(player: player)
    }

    var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    func prepare() {
        player.prepareToPlay()
    }

    func stop() {
        player.stop()
    }

    func play() {
        guard !soundSilencedForTestRunner else { return }
        player.play()
    }
}

/// 界面音效（第一批：复制 / 粘贴 / 保存 / 快门 / 录屏开始 / 录屏结束 / 出错）。
///
/// 全部用 macOS 系统音效，不打包资源。用法：`SoundEffectManager.shared.play(.capture)`（主线程）。
/// 播不播由纯函数 `decide` 决定，顺序固定：
/// 总开关 → 「复制时响」→ 录屏静音 → 下一次捕获抑制 → 同效果 120ms 节流 → 音量（全局 × 效果系数）。
///
/// 决策在主线程，**发声在后台串行队列**：进程里第一次出声要初始化 CoreAudio，慢的机器上要好几秒
/// （2026-12-03 测试机实锤卡主线程 ≥ 2 秒，冒烟「点复制后截图遮罩没有收起」）。启动时就在这条队列上
/// 把全部音效预热一遍，用户第一次触发时通常已经就绪。
@MainActor
final class SoundEffectManager {
    static let shared = SoundEffectManager()

    enum Effect: String, CaseIterable {
        /// ⌘C 复制被记进剪贴板历史
        case capture
        /// 从剪贴板历史粘贴
        case paste
        /// ⌘S 加入闪记 / 截图「存入闪记」
        case save
        /// 截图点「复制」的快门
        case shutter
        case recordStart
        case recordStop
        /// 操作失败的提示（错误 toast）
        case error

        /// 本效果对应的映射表那一行；表里缺这一行时退回 Tink（`SoundEffectTests` 钉住每个效果都有行）
        var mapping: Mapping {
            SoundEffectManager.mappings[self] ?? Mapping(sound: "Tink", scale: 1.0)
        }
    }

    /// 映射表的一行：系统音效名 + 相对音量系数
    struct Mapping: Equatable {
        /// `/System/Library/Sounds` 下的文件名（不带 .aiff）
        let sound: String
        /// 相对全局音量的系数 0...1
        let scale: Double
    }

    /// 效果 → 系统音效。一行一个效果，换音色 / 调相对音量只改这张表。
    /// 名字必须真实存在（`SoundEffectTests` 逐个载入验证），写错只会静默跳过并告警一次。
    nonisolated static let mappings: [Effect: Mapping] = [
        .capture:     Mapping(sound: "Tink",    scale: 0.6),
        .paste:       Mapping(sound: "Sosumi",  scale: 1.0),
        .save:        Mapping(sound: "Glass",   scale: 1.0),
        .shutter:     Mapping(sound: "Pop",     scale: 1.0),
        .recordStart: Mapping(sound: "Morse",   scale: 1.0),
        .recordStop:  Mapping(sound: "Bottle",  scale: 1.0),
        .error:       Mapping(sound: "Basso",   scale: 0.5),
    ]

    /// 同一个效果两次播放的最小间隔（连续 ⌘C 时不叠音）
    nonisolated static let throttleInterval: TimeInterval = 0.12
    /// `suppressNextCapture()` 的有效期：截图写进剪贴板后，图片条目要等后台编码完才进历史
    nonisolated static let captureSuppressWindow: TimeInterval = 2.0

    // MARK: - 播放决策（纯函数）

    /// 一次播放请求的全部输入
    struct PlaybackQuery: Equatable {
        var effect: Effect
        /// 设置里的「启用音效」
        var enabled: Bool
        /// 设置里的「复制时响」
        var copyEnabled: Bool
        /// 设置里的全局音量 0...1
        var volume: Double
        /// 录屏进行中（倒计时 / 起流 / 录制 / 暂停 / 收尾）
        var isRecordingActive: Bool
        /// 这一次 `.capture` 在 `suppressNextCapture()` 的有效期内
        var captureSuppressed: Bool
        /// 这个效果上一次真正播出的时刻（单调时钟）；从未播过为 nil
        var lastPlayedAt: TimeInterval?
        /// 当前时刻（单调时钟）
        var now: TimeInterval
    }

    enum PlaybackDecision: Equatable {
        /// 播放；音量 = 全局音量 × 效果系数
        case play(volume: Double)
        case skip(SkipReason)

        enum SkipReason: Equatable {
            case disabled
            case copySoundDisabled
            case recordingActive
            case captureSuppressed
            case throttled
        }
    }

    /// 播不播、多大声。只做判断，不碰 NSSound、不读偏好——单测直接喂输入。
    nonisolated static func decide(_ query: PlaybackQuery) -> PlaybackDecision {
        guard query.enabled else { return .skip(.disabled) }
        if query.effect == .capture, !query.copyEnabled { return .skip(.copySoundDisabled) }
        // 录屏期间一律静音：提示音会被麦克风录进视频
        guard !query.isRecordingActive else { return .skip(.recordingActive) }
        if query.captureSuppressed { return .skip(.captureSuppressed) }
        if let last = query.lastPlayedAt, query.now - last < throttleInterval {
            return .skip(.throttled)
        }
        let scale = mappings[query.effect]?.scale ?? 1.0
        return .play(volume: query.volume * scale)
    }

    // MARK: - 状态

    /// 录屏是否进行中。默认接 `V2RecordingController` 的真实状态（`isRunning` 含倒计时 / 起流 /
    /// 录制 / 暂停 / 收尾），单测注入常值。
    var isRecordingActive: @MainActor () -> Bool = { V2RecordingController.shared.isRunning }

    /// 发声队列：播放器的 prepare / stop / play 只在这条串行队列上跑，主线程永远不等 CoreAudio
    nonisolated static let playbackQueue = DispatchQueue(label: "com.quitenote.sound.playback", qos: .userInitiated)

    /// 按系统音效名取播放器（默认系统音效；单测注入假对象）
    private let loader: (String) -> SoundPlaying?
    /// 单调时钟（单测注入固定时间，节流 / 抑制过期的用例不用真等）
    private let clock: () -> TimeInterval
    /// 把一段「真正发声」的工作派到后台（单测注入同步执行 / 只记录不执行）
    private let dispatch: (@escaping () -> Void) -> Void

    /// 已载入的播放器，按音效名缓存（多个效果共用同一个音时也只载一次）
    private var players: [String: SoundPlaying] = [:]
    /// 各效果上一次真正播出的时刻（被跳过的请求不记）
    private var lastPlayedAt: [Effect: TimeInterval] = [:]
    /// `suppressNextCapture()` 的截止时刻；nil = 没有待吞的捕获
    private var captureSuppressUntil: TimeInterval?
    /// 已告警过「找不到」的音效名（同名只告警一次）
    private(set) var unavailableSounds: Set<String> = []
    private var clipboardObserver: NSObjectProtocol?

    init(
        loader: @escaping (String) -> SoundPlaying? = SystemSoundPlayer.load(name:),
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        prewarm: Bool = true,
        dispatch: @escaping (@escaping () -> Void) -> Void = { SoundEffectManager.playbackQueue.async(execute: $0) }
    ) {
        self.loader = loader
        self.clock = clock
        self.dispatch = dispatch
        // 预热：把全部用到的音效载入并在后台建好音频队列（进程里第一次 = 初始化 CoreAudio）。放在 init 里
        // 而不是等第一次 play：那时用户正等着看结果，卡 1~2 秒就是一次卡顿
        if prewarm {
            let players = Effect.allCases.compactMap { player(for: $0) }
            dispatch { players.forEach { $0.prepare() } }
        }
        // ⌘C 捕获音：监听历史库的「新条目入列」通知，不碰 ClipboardMonitor 的轮询热路径
        clipboardObserver = QuiteNoteNotification.observe(.clipboardEntryAdded, observer: self) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.play(.capture)
            }
        }
        let prefs = PreferencesManager.shared
        DiagnosticCenter.info("Sound", "界面音效已启动：总开关 \(prefs.soundEnabled ? "开" : "关") · 音量 \(Int((prefs.soundVolume * 100).rounded()))% · 复制时响 \(prefs.soundCopyEnabled ? "开" : "关")")
    }

    deinit {
        if let observer = clipboardObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// 吞掉接下来的一次 `.capture`（2 秒内有效）。
    /// 截图「复制」后图片会作为新条目进剪贴板历史，不该在快门之后再响一声捕获音。
    func suppressNextCapture() {
        captureSuppressUntil = clock() + Self.captureSuppressWindow
    }

    /// 播放一个效果（主线程）。是否播、音量多大由 `decide` 决定。
    func play(_ effect: Effect) {
        let timestamp = clock()

        // 抑制只吞「下一次」.capture：有效期内来的这一次即被消费，无论它最终会不会播
        var captureSuppressed = false
        if effect == .capture, let until = captureSuppressUntil {
            captureSuppressUntil = nil
            captureSuppressed = timestamp < until
        }

        let prefs = PreferencesManager.shared
        let decision = Self.decide(PlaybackQuery(
            effect: effect,
            enabled: prefs.soundEnabled,
            copyEnabled: prefs.soundCopyEnabled,
            volume: prefs.soundVolume,
            isRecordingActive: isRecordingActive(),
            captureSuppressed: captureSuppressed,
            lastPlayedAt: lastPlayedAt[effect],
            now: timestamp
        ))

        guard case .play(let volume) = decision else { return }
        guard let player = player(for: effect) else { return }
        // 节流按「派发时刻」记：后台队列即使还在等 CoreAudio，连点也不会攒出一串音
        lastPlayedAt[effect] = timestamp
        dispatch {
            // 上一次还没播完时 play() 不会从头重放，先停再播
            player.stop()
            player.volume = Float(volume)
            player.play()
        }
    }

    /// 取播放器（按音效名缓存）。找不到就静默跳过：同名只告警一次，不刷日志。
    private func player(for effect: Effect) -> SoundPlaying? {
        let name = effect.mapping.sound
        if let cached = players[name] { return cached }
        guard let player = loader(name) else {
            if unavailableSounds.insert(name).inserted {
                DiagnosticCenter.warning("Sound", "系统音效「\(name)」不可用，\(effect.rawValue) 提示音已跳过")
            }
            return nil
        }
        players[name] = player
        return player
    }
}
