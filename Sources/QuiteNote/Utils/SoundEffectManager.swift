import AppKit
import AudioToolbox

/// 跑在 XCTest 进程里时不真发声：`swift test` 跑在开发机 / 测试机上，不该突然响
private let soundSilencedForTestRunner = NSClassFromString("XCTestCase") != nil

/// 音效播放器的最小抽象（包一层 AudioServices 系统音效；单测用假对象）
protocol SoundPlaying: AnyObject {
    /// 按系统音效名（`/System/Library/Sounds/<name>.aiff`）登记；文件不存在返回 nil
    static func load(name: String) -> Self?
    func play()
}

/// macOS 系统音效播放器，走 `AudioServicesPlaySystemSound`（由系统的声音服务在进程外播放）。
///
/// 为什么不用 `NSSound` / `AVAudioPlayer`：它们在本进程里初始化 CoreAudio、直接打开音频设备。App 带着
/// hardened runtime + `com.apple.security.device.audio-input`（录屏要麦克风）时，这一步会触发麦克风授权框，
/// 并且卡到用户点掉为止——哪怕只是放一声提示音（2026-12-03 在测试机 GUI 会话里用探针 App 实锤：
/// 同一个带权利的签名身份，AVAudioPlayer 第一次 `play()` 弹「想要访问麦克风」并阻塞，AudioServices 两次都不弹）。
/// AudioServices 的代价是没有音量接口：响度跟随系统「提示音」音量。
final class SystemSoundPlayer: SoundPlaying {
    private let soundID: SystemSoundID

    private init(soundID: SystemSoundID) {
        self.soundID = soundID
    }

    static func load(name: String) -> SystemSoundPlayer? {
        let url = URL(fileURLWithPath: "/System/Library/Sounds/\(name).aiff")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var soundID: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(url as CFURL, &soundID) == noErr else { return nil }
        // 当作界面提示音：跟随系统设置的「提示音音量」，用户关掉「播放用户界面音效」时也一起安静
        var isUISound: UInt32 = 1
        AudioServicesSetProperty(kAudioServicesPropertyIsUISound, UInt32(MemoryLayout<SystemSoundID>.size), &soundID,
                                 UInt32(MemoryLayout<UInt32>.size), &isUISound)
        return SystemSoundPlayer(soundID: soundID)
    }

    func play() {
        guard !soundSilencedForTestRunner else { return }
        AudioServicesPlaySystemSound(soundID)
    }
}

/// 界面音效（第一批：复制 / 粘贴 / 保存 / 快门 / 录屏开始 / 录屏结束 / 出错）。
///
/// 全部用 macOS 系统音效，不打包资源。用法：`SoundEffectManager.shared.play(.capture)`（主线程）。
/// 播不播由纯函数 `decide` 决定，顺序固定：
/// 总开关 → 「复制时响」→ 录屏静音 → 下一次捕获抑制 → 同效果 120ms 节流。
/// 响度跟随系统「提示音」音量，App 内不单独调（见 `SystemSoundPlayer` 的说明）。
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

        /// 本效果对应的系统音效名；表里缺这一行时退回 Tink（`SoundEffectTests` 钉住每个效果都有行）
        var soundName: String {
            SoundEffectManager.mappings[self] ?? "Tink"
        }
    }

    /// 效果 → `/System/Library/Sounds` 下的文件名（不带 .aiff）。一行一个效果，换音色只改这张表。
    /// 名字必须真实存在（`SoundEffectTests` 逐个登记验证），写错只会静默跳过并告警一次。
    nonisolated static let mappings: [Effect: String] = [
        .capture:     "Tink",
        .paste:       "Sosumi",
        .save:        "Glass",
        .shutter:     "Pop",
        .recordStart: "Morse",
        .recordStop:  "Bottle",
        .error:       "Basso",
    ]

    /// 同一个效果两次播放的最小间隔（连续 ⌘C 时不叠音；AudioServices 也停不下来，只能靠节流）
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
        case play
        case skip(SkipReason)

        enum SkipReason: Equatable {
            case disabled
            case copySoundDisabled
            case recordingActive
            case captureSuppressed
            case throttled
        }
    }

    /// 播不播。只做判断，不碰音频、不读偏好——单测直接喂输入。
    nonisolated static func decide(_ query: PlaybackQuery) -> PlaybackDecision {
        guard query.enabled else { return .skip(.disabled) }
        if query.effect == .capture, !query.copyEnabled { return .skip(.copySoundDisabled) }
        // 录屏期间一律静音：提示音会被麦克风录进视频
        guard !query.isRecordingActive else { return .skip(.recordingActive) }
        if query.captureSuppressed { return .skip(.captureSuppressed) }
        if let last = query.lastPlayedAt, query.now - last < throttleInterval {
            return .skip(.throttled)
        }
        return .play
    }

    // MARK: - 状态

    /// 录屏是否进行中。默认接 `V2RecordingController` 的真实状态（`isRunning` 含倒计时 / 起流 /
    /// 录制 / 暂停 / 收尾），单测注入常值。
    var isRecordingActive: @MainActor () -> Bool = { V2RecordingController.shared.isRunning }

    /// 发声队列：登记 / 播放只在这条串行队列上跑，主线程不等任何系统音频服务
    nonisolated static let playbackQueue = DispatchQueue(label: "com.quitenote.sound.playback", qos: .userInitiated)

    /// 按系统音效名取播放器（默认系统音效；单测注入假对象）
    private let loader: (String) -> SoundPlaying?
    /// 单调时钟（单测注入固定时间，节流 / 抑制过期的用例不用真等）
    private let clock: () -> TimeInterval
    /// 把一段「真正发声」的工作派到后台（单测注入同步执行 / 只记录不执行）
    private let dispatch: (@escaping () -> Void) -> Void

    /// 已登记的播放器，按音效名缓存（多个效果共用同一个音时也只登记一次）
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
        dispatch: @escaping (@escaping () -> Void) -> Void = { SoundEffectManager.playbackQueue.async(execute: $0) }
    ) {
        self.loader = loader
        self.clock = clock
        self.dispatch = dispatch
        // ⌘C 捕获音：监听历史库的「新条目入列」通知，不碰 ClipboardMonitor 的轮询热路径
        clipboardObserver = QuiteNoteNotification.observe(.clipboardEntryAdded, observer: self) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.play(.capture)
            }
        }
        let prefs = PreferencesManager.shared
        DiagnosticCenter.info("Sound", "界面音效已启动：总开关 \(prefs.soundEnabled ? "开" : "关") · 复制时响 \(prefs.soundCopyEnabled ? "开" : "关")")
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

    /// 播放一个效果（主线程）。播不播由 `decide` 决定；真正的 `play()` 派到后台队列。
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
            isRecordingActive: isRecordingActive(),
            captureSuppressed: captureSuppressed,
            lastPlayedAt: lastPlayedAt[effect],
            now: timestamp
        ))

        guard decision == .play else { return }
        guard let player = player(for: effect) else { return }
        // 节流按「派发时刻」记：后台队列即使还没轮到，连点也不会攒出一串音
        lastPlayedAt[effect] = timestamp
        dispatch {
            player.play()
        }
    }

    /// 取播放器（按音效名缓存）。找不到就静默跳过：同名只告警一次，不刷日志。
    private func player(for effect: Effect) -> SoundPlaying? {
        let name = effect.soundName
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
