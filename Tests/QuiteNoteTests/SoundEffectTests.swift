import XCTest
@testable import QuiteNote

/// 假播放器：记录每一次 play，不发声
private final class MockSoundPlayer: SoundPlaying {
    static func load(name: String) -> MockSoundPlayer? { MockSoundPlayer(name: name) }

    let name: String
    private(set) var playCount = 0

    init(name: String) { self.name = name }

    func play() {
        playCount += 1
    }
}

/// 界面音效第一批的行为测试（全部使用假播放器与可控时钟，不真发声）
@MainActor
final class SoundEffectTests: XCTestCase {

    private static let prefKeys = ["soundEnabled", "soundCopyEnabled"]
    private var savedPrefs: [String: Any?] = [:]
    private var now: TimeInterval = 1_000
    private var loadedPlayers: [String: MockSoundPlayer] = [:]
    private var loadCallCounts: [String: Int] = [:]
    private var unavailableNames: Set<String> = []
    /// 默认同步派发（断言不用等队列）；单个用例可以换成「只记录不执行」看派发本身
    private var dispatched: [() -> Void] = []
    private var dispatchMode: DispatchMode = .sync
    private enum DispatchMode { case sync, record }
    private var manager: SoundEffectManager!

    override func setUp() {
        super.setUp()
        TestStorageIsolation.activate
        let defaults = UserDefaults.standard
        savedPrefs = [:]
        for key in Self.prefKeys {
            savedPrefs[key] = defaults.object(forKey: key)
            defaults.removeObject(forKey: key)
        }
        now = 1_000
        loadedPlayers = [:]
        loadCallCounts = [:]
        unavailableNames = []
        dispatched = []
        dispatchMode = .sync

        manager = SoundEffectManager(
            loader: { [weak self] name in
                guard let self else { return nil }
                self.loadCallCounts[name, default: 0] += 1
                if self.unavailableNames.contains(name) { return nil }
                let player = MockSoundPlayer(name: name)
                self.loadedPlayers[name] = player
                return player
            },
            clock: { [weak self] in self?.now ?? 0 },
            dispatch: { [weak self] block in
                switch self?.dispatchMode ?? .sync {
                case .sync: block()
                case .record: self?.dispatched.append(block)
                }
            }
        )
        manager.isRecordingActive = { false }
    }

    override func tearDown() {
        manager = nil
        let defaults = UserDefaults.standard
        for (key, old) in savedPrefs {
            if let old {
                defaults.set(old, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        super.tearDown()
    }

    // MARK: - 默认值与偏好

    func testDefaultPreferencesMatchSpec() {
        let prefs = PreferencesManager.shared
        XCTAssertTrue(prefs.soundEnabled, "默认启用音效")
        XCTAssertTrue(prefs.soundCopyEnabled, "默认开启复制提示音")
        for key in Self.prefKeys {
            XCTAssertTrue(PreferencesManager.resettableKeys.contains(key), "resetAll 漏了 \(key)")
        }
    }

    // MARK: - 映射表与真实系统音效名

    func testEveryEffectHasMappingAndLoadsFromSystemSounds() {
        XCTAssertEqual(Set(SoundEffectManager.mappings.keys), Set(SoundEffectManager.Effect.allCases))
        for effect in SoundEffectManager.Effect.allCases {
            let name = effect.soundName
            XCTAssertNotNil(
                SystemSoundPlayer.load(name: name),
                "系统音效「\(name)」不存在（\(effect.rawValue)）"
            )
        }
    }

    // MARK: - 开关

    func testMasterSwitchOffMutesAllEffects() {
        PreferencesManager.shared.setSoundEnabled(false)
        for effect in SoundEffectManager.Effect.allCases {
            manager.play(effect)
        }
        XCTAssertTrue(loadedPlayers.isEmpty, "总开关关闭时任何效果都不应播放")
    }

    func testCopySoundSwitchOffOnlyMutesCapture() {
        PreferencesManager.shared.setSoundCopyEnabled(false)

        manager.play(.capture)
        XCTAssertNil(loadedPlayers[SoundEffectManager.Effect.capture.soundName], "复制音关闭时 .capture 不应播")

        for effect in SoundEffectManager.Effect.allCases where effect != .capture {
            manager.play(effect)
            let player = loadedPlayers[effect.soundName]
            XCTAssertEqual(player?.playCount, 1, "复制音关闭不应影响 \(effect.rawValue)")
        }
    }

    // MARK: - 录屏静音

    func testRecordingActiveSuppressesAllEffects() {
        manager.isRecordingActive = { true }

        for effect in SoundEffectManager.Effect.allCases {
            manager.play(effect)
        }
        XCTAssertTrue(loadedPlayers.isEmpty, "录屏进行中不应播放任何提示音")

        // 录屏结束后恢复播放
        manager.isRecordingActive = { false }
        manager.play(.recordStop)
        XCTAssertEqual(loadedPlayers[SoundEffectManager.Effect.recordStop.soundName]?.playCount, 1)
    }

    // MARK: - 节流（120ms）

    func testThrottleSkipsRapidDuplicateAndAllowsAfterWindow() {
        manager.play(.capture)
        let player = loadedPlayers[SoundEffectManager.Effect.capture.soundName]
        XCTAssertEqual(player?.playCount, 1)

        // 100ms < 120ms：应被跳过
        now += 0.10
        manager.play(.capture)
        XCTAssertEqual(player?.playCount, 1, "120ms 内的第二次同效果应被节流")

        // 跨过 120ms 边界（累计 0.12s）：恢复播放
        now += 0.02
        manager.play(.capture)
        XCTAssertEqual(player?.playCount, 2, "达到 120ms 后应恢复播放")
    }

    func testThrottleIsPerEffect() {
        manager.play(.capture)
        now += 0.01
        manager.play(.paste)
        XCTAssertEqual(loadedPlayers[SoundEffectManager.Effect.capture.soundName]?.playCount, 1)
        XCTAssertEqual(loadedPlayers[SoundEffectManager.Effect.paste.soundName]?.playCount, 1)
    }

    // MARK: - suppressNextCapture（吞一次 + 2 秒过期）

    func testSuppressNextCaptureSwallowsExactlyOnceWithinWindow() {
        manager.suppressNextCapture()

        // 有效期内第一次 .capture：被吞
        now += 0.3
        manager.play(.capture)
        XCTAssertNil(loadedPlayers[SoundEffectManager.Effect.capture.soundName], "抑制窗口内第一次 .capture 应被吞")

        // 紧接着第二次 .capture（哪怕没过 2 秒、也没过 120ms——上一次没播所以不计节流）：正常播
        now += 0.05
        manager.play(.capture)
        XCTAssertEqual(loadedPlayers[SoundEffectManager.Effect.capture.soundName]?.playCount, 1, "suppressNextCapture 只应吞恰好一次")
    }

    func testSuppressNextCaptureExpiresAfterTwoSeconds() {
        manager.suppressNextCapture()

        now += SoundEffectManager.captureSuppressWindow
        manager.play(.capture)
        XCTAssertEqual(
            loadedPlayers[SoundEffectManager.Effect.capture.soundName]?.playCount, 1,
            "超过 2 秒后抑制应自动过期"
        )
    }

    func testSuppressNextCaptureDoesNotAffectOtherEffects() {
        manager.suppressNextCapture()
        manager.play(.shutter)
        XCTAssertEqual(loadedPlayers[SoundEffectManager.Effect.shutter.soundName]?.playCount, 1)

        // 紧随其后的 .capture 仍被吞
        now += 0.4
        manager.play(.capture)
        XCTAssertNil(loadedPlayers[SoundEffectManager.Effect.capture.soundName])
    }

    // MARK: - 缓存

    func testReusesCachedPlayerPerSoundName() {
        manager.play(.capture)
        manager.play(.error)
        manager.play(.save)
        now += 0.5
        manager.play(.capture)

        XCTAssertEqual(loadCallCounts["Tink"], 1, "同一系统音效只应登记一次并缓存")
        XCTAssertEqual(loadCallCounts["Basso"], 1)
        XCTAssertEqual(loadCallCounts["Glass"], 1)
        XCTAssertEqual(loadedPlayers["Tink"]?.playCount, 2)
        XCTAssertEqual(loadedPlayers["Basso"]?.playCount, 1)
    }

    // MARK: - 音效缺失降级

    func testMissingSystemSoundSkipsSilentlyAndRecordsOnce() {
        let missingName = SoundEffectManager.Effect.error.soundName
        unavailableNames.insert(missingName)

        manager.play(.error)
        now += 0.5
        manager.play(.error)

        XCTAssertNil(loadedPlayers[missingName])
        XCTAssertTrue(manager.unavailableSounds.contains(missingName))
    }

    // MARK: - 通知联动

    func testClipboardEntryAddedNotificationPlaysCapture() {
        QuiteNoteNotification.post(.clipboardEntryAdded, object: nil, userInfo: ["id": UUID()])
        // 监听器挂在主队列上（即使从主线程 post 也是异步派发）：等主队列排空再断言
        let drained = expectation(description: "主队列已排空")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 1)

        XCTAssertEqual(
            loadedPlayers[SoundEffectManager.Effect.capture.soundName]?.playCount, 1,
            "收到 .clipboardEntryAdded 通知应触发 .capture"
        )
    }

    // MARK: - 纯函数决策

    func testDecidePureFunctionOrderOfPrecedence() {
        let base = SoundEffectManager.PlaybackQuery(
            effect: .capture,
            enabled: true,
            copyEnabled: true,
            isRecordingActive: false,
            captureSuppressed: false,
            lastPlayedAt: nil,
            now: 10
        )

        var q = base; q.enabled = false; q.isRecordingActive = true
        XCTAssertEqual(SoundEffectManager.decide(q), .skip(.disabled))

        q = base; q.copyEnabled = false; q.isRecordingActive = true
        XCTAssertEqual(SoundEffectManager.decide(q), .skip(.copySoundDisabled))

        q = base; q.isRecordingActive = true; q.captureSuppressed = true
        XCTAssertEqual(SoundEffectManager.decide(q), .skip(.recordingActive))

        q = base; q.captureSuppressed = true; q.lastPlayedAt = 9.99
        XCTAssertEqual(SoundEffectManager.decide(q), .skip(.captureSuppressed))

        q = base; q.lastPlayedAt = 9.95
        XCTAssertEqual(SoundEffectManager.decide(q), .skip(.throttled))

        XCTAssertEqual(SoundEffectManager.decide(base), .play)
    }

    // MARK: - 发声不占主线程（2026-12-03 测试机实锤：进程内初始化 CoreAudio 会卡主线程 ≥ 2 秒）

    func testPlaybackIsDispatchedNotInline() {
        dispatchMode = .record
        manager.play(.save)
        // 决策做完了，但播放器还没被碰——发声是派到后台的
        XCTAssertEqual(loadedPlayers["Glass"]?.playCount, 0)
        XCTAssertEqual(dispatched.count, 1)
        dispatched.forEach { $0() }
        XCTAssertEqual(loadedPlayers["Glass"]?.playCount, 1)
    }

    func testThrottleCountsAtDispatchTimeEvenWhilePlaybackQueueIsBusy() {
        dispatchMode = .record
        manager.play(.save)
        now += 0.05
        manager.play(.save)   // 后台还没出声，连点也只派发一次
        XCTAssertEqual(dispatched.count, 1)
    }
}
