import SwiftUI
import AppKit
import UserNotifications
import Combine
import UniformTypeIdentifiers

@main
struct MainApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            if let store = appDelegate.recordStore, let bluetooth = appDelegate.bluetoothManager {
                PreferencesView(store: store, bluetooth: bluetooth)
            } else {
                // 如果还没有初始化完成，显示一个占位符
                EmptyView()
            }
        }
    }
}

extension QuickEntryService.Environment {
    /// 真机环境：接到现有的保存 / 截图 / 面板入口（主线程上下文：面板控制器是 @MainActor）
    @MainActor
    static func live(store: RecordStore, floatingPanel: FloatingPanelController?) -> QuickEntryService.Environment {
        QuickEntryService.Environment(
            addRecord: { content, hash, sourceApp, sourceUrl, type in
                store.addRecord(content: content, hash: hash, sourceApp: sourceApp, sourceUrl: sourceUrl, type: type) != nil
            },
            startScreenshot: {
                ScreenshotService.shared.startScreenshot()
            },
            startScrollCapture: { rect in
                // 开发变体的 quitenote://scrollcapture 路由（#258）：跳过框选，直接对矩形拼接。
                // 矩形按主屏局部坐标解释（这个路由是给自动化 / 快捷指令用的，多屏取主屏）
                // 路由解析那边已经只在开发变体里认，这里再关一道门（2026-12-24 审查）
                guard Bundle.main.bundleIdentifier == "com.quitenote.app.dev" else { return }
                let screen = NSScreen.main ?? NSScreen.screens.first
                guard let screen else { return }
                if #available(macOS 14.0, *) {
                    ScrollCaptureController.shared.start(selection: rect, screen: screen)
                }
            },
            startDevRecording: { rect, includeSelf in
                // 开发变体的 quitenote://dev-record：给「录下来给我看」的验证用。
                // 走正式的录屏流程（ScreenCaptureKit、权限稳定）。不动用户的倒计时偏好。
                // includeSelf = true 时本应用的界面也录进去（录 App 自己的 UI 时用）
                guard Bundle.main.bundleIdentifier == "com.quitenote.app.dev" else { return }
                let screen = NSScreen.main ?? NSScreen.screens.first
                guard let screen else { return }
                // 成片落盘后拷一份到固定位置：「下载」目录是 TCC 保护区，自动化脚本读不到
                V2RecordingController.shared.onRecordingLanded = { url in
                    let dest = URL(fileURLWithPath: "/tmp/qn-dev-recording.mp4")
                    try? FileManager.default.removeItem(at: dest)
                    do {
                        try FileManager.default.copyItem(at: url, to: dest)
                        DiagnosticCenter.info("Recording", "dev-record 成片已拷到 \(dest.path)")
                    } catch {
                        DiagnosticCenter.warning("Recording", "dev-record 成片拷贝失败：\(error.localizedDescription)")
                    }
                }
                V2RecordingController.shared.start(selection: rect, screen: screen, excludeSelf: !includeSelf)
            },
            stopDevRecording: {
                guard Bundle.main.bundleIdentifier == "com.quitenote.app.dev" else { return }
                V2RecordingController.shared.stop()
            },
            stopDevScrollCapture: { label in
                // 开发变体的 quitenote://dev-scroll-stop：和按 Esc 一样结束会话。
                // 给自动化验「起流途中取消」用：两条 URL 之间只隔几十毫秒，云机上合成按键的时序做不到这么准；
                // 带label 时成品按这个名字存进诊断目录，云机上验收成品不用再模拟 ⌘S
                guard Bundle.main.bundleIdentifier == "com.quitenote.app.dev" else { return }
                if #available(macOS 14.0, *) {
                    ScrollCaptureController.shared.finish(label: label ?? "result")
                }
            },
            showPanel: {
                floatingPanel?.ensureVisibleOnLaunch()
            },
            search: { query in
                floatingPanel?.ensureVisibleOnLaunch()
                // 先让面板从浮球恢复再送搜索词：恢复是瞬时换内容，下一拍写搜索框最稳
                DispatchQueue.main.async {
                    QuiteNoteNotification.post(.quickEntrySearch, userInfo: ["query": query])
                }
            },
            showHistory: {
                ClipboardHistoryPanelController.shared.show()
            },
            openURL: { url in
                NSWorkspace.shared.open(url)
            },
            hint: { text in
                store.postLightHint(text)
            },
            writesEnabled: {
                PreferencesManager.shared.allowExternalURLEntry
            },
            log: { level, message in
                switch level {
                case "warning": DiagnosticCenter.warning("QuickEntry", message)
                case "error": DiagnosticCenter.error("QuickEntry", message)
                default: DiagnosticCenter.info("QuickEntry", message)
                }
            }
        )
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBarController: StatusBarController?
    private var floatingPanelController: FloatingPanelController?
    private var devCoreServiceMonitor: DevCoreServiceMonitor?
    private var clipboard: ClipboardService?
    private var shortcuts: KeyboardShortcutManager?
    private var uiEvidenceCapture: UIEvidenceCaptureService?
    private var cancellables = Set<AnyCancellable>()

    // 公开的 store 和 bluetooth 属性供 PreferencesView 使用
    var recordStore: RecordStore!
    var bluetoothManager: BluetoothManager!

    /// 快捷入口收件口的实际存放处（第一次有外部 URL 进来时才建）
    private var quickEntryStorage: QuickEntryService?

    /// 应用启动回调：初始化状态栏与悬浮窗
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 诊断中心最先启动：检测上次异常退出 + 崩溃捕获 + 卡死看门狗 + 文件日志
        DiagnosticCenter.shared.start()

        // 系统「服务」菜单：登记接收者。要尽早——服务消息可能在启动还没走完时就送到
        NSApp.servicesProvider = self

        // Sparkle 在线更新：启动后台检查（appcast 比对，有新版时自动弹窗 +
        // UpdateManager.updateAvailable 驱动主面板顶栏更新按钮）
        // App Store 沙盒版不用 Sparkle（商店版更新走 ASC）
        #if !APP_STORE
        UpdateManager.shared.startBackgroundChecks()
        #endif

        // 权限只在用户主动使用对应功能时请求：启动不得跳转系统设置或中断首次体验。

        // 初始化贴纸管理器
        _ = StickyNoteManager.shared

        // ⭐ 预加载符号配置，避免首次点击延迟
        print("[DEBUG] 预加载符号配置...")
        _ = SymbolConfigManager.shared

        let bundleID = Bundle.main.bundleIdentifier ?? "unknown"
        print("[DEBUG] 应用启动中...")
        print("[DEBUG] Bundle ID: \(bundleID)")

        NSApp.setActivationPolicy(.accessory)
        uiEvidenceCapture = UIEvidenceCaptureService()
        uiEvidenceCapture?.start()

        let store = RecordStore()
        let bluetooth = BluetoothManager()

        clipboard = ClipboardService(store: store)
        self.recordStore = store
        self.bluetoothManager = bluetooth
        // 便利贴 ↔ 记录的保存/更新直接走 store（同步调用、用返回值判断成败）
        StickyNoteManager.shared.recordStore = store

        let heatmapVM = HeatmapViewModel(store: store)
        let ai = AIService()
        store.attachAI(service: ai)

        // 将 RecordStore 注入到 ScreenshotService
        ScreenshotService.shared.attachRecordStore(store)

        // 轻提示 HUD（#191）：lightHint 通道从第一次提交起就没有视图在读，18 处提示全是哑的。
        // 默认贴主屏底部，录制/截图会话期间由控制器挪到控制条上方（提示贴条）
        store.$lightHint
            .receive(on: DispatchQueue.main)
            .sink { LightHintHUD.shared.show($0) }
            .store(in: &cancellables)

        // ⚠️ 配置截图时的窗口隐藏逻辑：截图开始前把悬浮窗 / 浮球收起来（免得被截进画面），
        // 会话的任何出口都经 V2ScreenshotController.close() 把它原样放回
        ScreenshotService.shared.onWillStartScreenshot = { [weak self] in
            print("[DEBUG AppDelegate] 截图即将开始，收起悬浮窗")
            // 轻提示浮层和截图遮罩同级：先收掉，免得被截进画面（#191）
            LightHintHUD.shared.dismiss()
            self?.floatingPanelController?.hideForScreenshot()
        }
        ScreenshotService.shared.onDidFinishScreenshot = { [weak self] in
            print("[DEBUG AppDelegate] 截图已结束，放回悬浮窗")
            self?.floatingPanelController?.restoreAfterScreenshot()
        }
        // 录屏收尾（#195）：录屏界面收掉后前台要是还留在本 App，还给录屏前用户正在用的应用
        ScreenshotService.shared.onRecordingUIDidClose = { [weak self] in
            self?.floatingPanelController?.handFocusBackAfterRecording()
        }

        // Discover the SwiftPM resource bundle without calling load(): this is
        // a resource-only bundle, so Bundle.load() logs "Cannot find executable".
        let lucideBundleURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/LucideIcons_LucideIcons.bundle")
        if Bundle(url: lucideBundleURL) != nil {
            print("[DEBUG] LucideIcons bundle loaded explicitly from Contents/Frameworks.")
        } else {
            print("[DEBUG] Failed to explicitly load LucideIcons bundle from Contents/Frameworks.")
        }

        // 不在启动关键路径运行图标诊断。Lucide 的诊断只用于开发期，
        // 且不能因为可选资源包缺失阻断 App 启动；图标本身会从已打包资源
        // 目录安全加载。

        print("[DEBUG] 创建状态栏控制器...")
        statusBarController = StatusBarController(store: store, bluetooth: bluetooth, toggleAction: { [weak self] in
            self?.toggleFloating()
        }, forceShowAction: { [weak self] in
            print("[DEBUG] 状态栏触发：强制显示")
            self?.floatingPanelController?.ensureVisibleOnLaunch()
        })

        print("[DEBUG] 创建悬浮窗控制器...")
        floatingPanelController = FloatingPanelController(store: store, heatmapVM: heatmapVM, bluetooth: bluetooth)
        if floatingPanelController == nil {
            print("[DEBUG] FATAL: FloatingPanelController init failed (nil)")
        } else {
            print("[DEBUG] FloatingPanelController created successfully")
        }
        
        print("[DEBUG] 自动显示悬浮窗...")
        DispatchQueue.main.async {
            if let controller = self.floatingPanelController {
                print("[DEBUG] Calling ensureVisibleOnLaunch from startup")
                controller.ensureVisibleOnLaunch()
            } else {
                print("[DEBUG] FATAL: Cannot show window, controller is nil")
            }
        }
        
        // 发送系统通知（仅在 app bundle 中运行时）
        // swift run 时没有 bundle，访问 UNUserNotificationCenter 会崩溃
        if Bundle.main.bundlePath.contains(".app") {
            print("[DEBUG] 发送系统通知...")
            let content = UNMutableNotificationContent()
            content.title = L("notification.started.title", fallback: "Quite Note is running")
            content.body = L("notification.started.body", fallback: "Quite Note is ready to capture and organize your notes.")
            content.sound = .default

            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { error in
                if let error = error {
                    print("[DEBUG] Failed to deliver notification: \(error)")
                }
            }
        }

        NotificationCenter.default.addObserver(self, selector: #selector(onToggleHistory(_:)), name: QuiteNoteNotification.bluetoothToggleHistory.name, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(onBluetoothScreenshot), name: QuiteNoteNotification.bluetoothCaptureScreenshot.name, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(onScreenshotTriggered), name: NSNotification.Name("qn.screenshot.trigger"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(onRerecordLastRecording), name: NSNotification.Name("qn.recording.rerecordLastSelection"), object: nil)
        // P2.2: 监听图标缓存清除请求
        NotificationCenter.default.addObserver(self, selector: #selector(onClearIconCache), name: NSNotification.Name("ClearIconCache"), object: nil)

        shortcuts = KeyboardShortcutManager()
        shortcuts?.recordStore = store
        shortcuts?.onTogglePanel = { [weak self] in self?.toggleFloating() }
        shortcuts?.onToggleAI = { store.enableAI.toggle(); store.savePreferences(); store.postToast(store.enableAI ? "AI 已开启" : "AI 已关闭", type: "info") }
        shortcuts?.onForceCenter = { [weak self] in 
            self?.floatingPanelController?.forceCenterWindow()
            print("[DEBUG] 已触发强制窗口居中快捷键")
        }
        shortcuts?.onCaptureClipboard = {
            QuiteNoteNotification.post(.bluetoothCaptureClipboard)
        }
        shortcuts?.onBulkSummarize = { 
            store.bulkResummarize()
        }
        shortcuts?.onExport = { [weak self] in
            self?.exportMarkdownWithSavePanel()
        }
        shortcuts?.onOpenSettings = { [weak self] in
            self?.floatingPanelController?.showSettings()
        }
        shortcuts?.onQuit = {
            NSApp.terminate(nil)
        }
        shortcuts?.onGlobalPaste = { [weak self] in
            self?.handleGlobalPaste()
        }
        shortcuts?.onScreenshot = {
            // 使用统一截图入口
            ScreenshotService.shared.startScreenshot()
        }
        shortcuts?.onStopRecording = {
            guard V2RecordingController.shared.isRunning else { return }
            DiagnosticCenter.info("Recording", "全局停止快捷键触发（⌥⌘.）")
            V2RecordingController.shared.stop()
        }
        shortcuts?.onTogglePauseRecording = {
            V2RecordingController.shared.togglePause()          // 只在录制中有效（内部有判断）
        }
        shortcuts?.onCancelRecording = {
            guard V2RecordingController.shared.isRunning else { return }
            V2RecordingController.shared.requestCancel()        // 连按两次才算
        }
        // Carbon 回调里同步调（和别的热键一样不跳 async：macOS 26 的激活归因会丢）
        shortcuts?.onRerecordLastSelection = {
            V2RecordingController.shared.startWithLastSelection()
        }
        shortcuts?.onOpenClipboardHistory = {
            ClipboardHistoryPanelController.shared.toggle()
        }
        shortcuts?.onOpenAppLauncher = {
            AppLauncherPanelController.shared.toggle()
        }
        shortcuts?.onNewStickyNote = { StickyNoteManager.shared.createNewNote() }
        shortcuts?.onToggleStickySpacePin = { StickyNoteManager.shared.toggleSpacePinning() }
        shortcuts?.start()

        // 剪贴板历史：接入闪记 + 加载历史 + 启动 OCR 队列 + 按设置同步监控
        ClipboardFlashNoteService.shared.recordStore = store
        ClipboardHistoryPanelController.shared.onOpenFlashNote = { [weak self] recordID in
            self?.floatingPanelController?.showWithoutCentering()
            QuiteNoteNotification.post(.expandRecord, object: recordID)
        }
        ClipboardHistoryStore.shared.loadIfNeeded()
        _ = ClipboardOCRQueue.shared
        // 界面音效：首次访问即挂上 ⌘C 捕获音的监听（和 OCR 队列监听同一条「新条目入列」通知）
        _ = SoundEffectManager.shared
        ClipboardMonitor.shared.syncWithPreferences()

        // Dev-only: observe the launchd-managed core. It never launches a second process.
        devCoreServiceMonitor = DevCoreServiceMonitor()
        devCoreServiceMonitor?.startObserving()

        // 观察配置变化，更新快捷键缓存
        PreferencesManager.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // 延迟一小段时间等待 UserDefaults 更新完成
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self?.shortcuts?.refresh()
                    ClipboardMonitor.shared.syncWithPreferences()
                }
            }
            .store(in: &cancellables)
        
        // 快捷指令动作 / 服务菜单 → 同一个收件口（URL scheme 用的也是它）
        QuickEntryRelay.install { [weak self] result, source in
            self?.quickEntry.perform(result, source: source) ?? .failed(.malformedURL)
        }

        print("[DEBUG] 应用启动完成")
    }

    // MARK: - 快捷入口（URL scheme）

    /// 收件口：第一次用到时才建（那时 store 和悬浮窗都已就绪）
    @MainActor
    private var quickEntry: QuickEntryService {
        if let existing = quickEntryStorage { return existing }
        let created = QuickEntryService(environment: .live(store: recordStore, floatingPanel: floatingPanelController))
        quickEntryStorage = created
        return created
    }

    /// 系统「服务」菜单的接收方法（Info.plist `NSServices` 的 `NSMessage`）：别的 App 里选中文字 → 服务 →
    /// 「存入 Quite Note」时系统调用，App 没在跑会先被拉起来。只收纯文本；交给和 URL scheme 同一个收件口。
    /// 这里可能早于 `applicationDidFinishLaunching` 结束，所以经 `QuickEntryRelay` 等 App 就绪。
    @objc func saveSelectionToQuiteNote(_ pasteboard: NSPasteboard, userData: String, error: NSErrorPointer) -> Bool {
        let text = pasteboard.string(forType: .string) ?? ""
        Task { @MainActor in
            if await QuickEntryRelay.dispatch(QuickEntryCommand.servicesSave(text: text), source: .services) == nil {
                DiagnosticCenter.error("QuickEntry", "服务菜单写入失败：App 没能在 10 秒内启动完成")
            }
        }
        return true
    }

    /// 快捷入口的唯一入口：系统把 `quitenote://…` 交给 App 时调用（两个版本都带，解析与执行在 QuickEntry/）。
    ///
    /// 走 AppKit 通道而不是 SwiftUI 的 `onOpenURL`：本应用只有 `Settings` 一个场景，而 `Settings`
    /// 没有 `onOpenURL`（编译器实锤：value of type 'Settings<…>' has no member 'onOpenURL'），
    /// 挂在设置窗口的视图上又只有窗口开着时才收得到。
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            receiveExternalURL(url)
        }
    }

    /// 收件在主线程：收件要碰主面板和偏好
    private func receiveExternalURL(_ url: URL) {
        Task { @MainActor [weak self] in
            _ = self?.quickEntry.handle(url)
        }
    }

    /// 导出必须经过系统保存面板，确保 App Sandbox 获得用户选择的文件授权。
    private func exportMarkdownWithSavePanel() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "QuiteNote_Export.md"
        panel.title = "导出 Quite Note 记录"
        panel.prompt = "导出"

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            // 整库导出是异步的：保存位置定下来之后才开始读库
            self.recordStore.exportMarkdown { result in
                RecordMarkdownExport.write(result, to: url, store: self.recordStore) { url in
                    self.recordStore.postLightHint("导出成功：\(url.lastPathComponent)")
                }
            }
        }
    }

    /// 处理粘贴事件（无输入框聚焦时）
    private func handleGlobalPaste() {
        // 1. 检查当前焦点是否在文本输入框中
        if let focusedView = NSApp.keyWindow?.firstResponder,
           focusedView is NSTextView || focusedView is NSTextField {
            // 如果焦点在文本输入框中，不处理，让系统默认粘贴行为生效
            return
        }
        
        // 2. 只有当鼠标悬停在悬浮窗或浮球上时，才允许全局粘贴自动采集
        // 这是为了防止用户在其他应用中正常粘贴时，也被 Quite Note 误抓取
        guard let floatingPanel = floatingPanelController, floatingPanel.isMouseOverPanel() else {
            return
        }
        
        // 获取剪贴板内容
        let pasteboard = NSPasteboard.general
        switch ClipboardService.globalPastePayload(on: pasteboard) {
        case .text(let text):
            savePastedText(text)
        case .image:
            savePastedImage(from: pasteboard)
        case .none:
            // 典型场景是在别的 App 里粘贴文件：不弹面板，只在面板本来就露着时给个提示，
            // 免得用户以为对着浮球按了 ⌘V 没生效
            recordStore.postLightHint("剪贴板里没有可保存的文本或图片")
            return
        }
        
        // 显示悬浮窗（如果当前未显示）
        DispatchQueue.main.async { [weak self] in
            // 如果已经在展开模式，不需要重新调用 ensureVisibleOnLaunch(forceCenter: true)
            // 只需要确保窗口可见即可
            self?.floatingPanelController?.showWithoutCentering()
        }
    }

    /// 悬停浮球按 ⌘V：文本 / 链接 → 正式记录
    private func savePastedText(_ text: String) {
        // 创建新记录
        let (sourceApp, sourceUrl) = ClipboardService.getSourceInfo()
        let hash = ClipboardService.sha1(text)
        // 判断是否为纯URL，如果是则设置为.url类型
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let recordType: RecordType = ClipboardService.isPureURL(trimmedText) ? .url : .text
        recordStore.addRecord(content: text, hash: hash, sourceApp: sourceApp, sourceUrl: sourceUrl, type: recordType)
    }

    /// 悬停浮球按 ⌘V：图片 → 图片闪记（与剪贴板历史里的「⌘S 加入闪记」同一条路）。
    /// 读剪贴板必须在主线程；PNG 编码 + 哈希是重活，放后台，回到主线程再写记录。
    private func savePastedImage(from pasteboard: NSPasteboard) {
        guard let image = ClipboardMonitor.image(from: pasteboard) else {
            Task { @MainActor in SoundEffectManager.shared.play(.error) }
            recordStore.postLightHint("图片读取失败")
            return
        }
        let sourceApp = ClipboardService.pasteboardSourceAppName(pasteboard)
        // recordStore 是隐式解包可选：直接赋值会退化成可选，后台闭包里要的是解好的实例
        guard let store = recordStore else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            let payload = ClipboardImagePayload.payload(for: image)
            Task { @MainActor in
                let history = ClipboardHistoryStore.shared
                let known = payload.flatMap {
                    ClipboardFlashNoteService.imageEntry(matchingContentHash: $0.hash, in: history.entries)
                }
                if ClipboardFlashNoteService.shared.saveClipboardImage(image: image, payload: payload, sourceApp: sourceApp) != nil {
                    store.postLightHint(known?.savedRecordID == nil ? "图片已加入闪记" : "这张图已经在闪记里")
                } else {
                    SoundEffectManager.shared.play(.error)
                    store.postLightHint("图片过大，没能保存")
                }
            }
        }
    }
    
    /// 切换悬浮窗显示/隐藏，包含动效
    private func toggleFloating() {
        print("[DEBUG] toggleFloating called")
        guard let floating = floatingPanelController else {
            print("[DEBUG] ERROR: floatingPanelController is nil")
            return 
        }
        print("[DEBUG] 状态栏触发：切换悬浮窗")
        if floating.isVisible {
            print("[DEBUG] 当前可见，执行隐藏")
            floating.hide()
        } else {
            print("[DEBUG] 当前不可见，执行确保可见并居中")
            floating.ensureVisibleOnLaunch()
        }
    }

    /// 蓝牙"唤起历史"事件处理：展开或收起悬浮窗
    @objc private func onToggleHistory(_ note: Notification) {
        toggleFloating()
    }

    /// 蓝牙按钮截图事件处理：触发截图功能
    @objc private func onBluetoothScreenshot() {
        print("[DEBUG] 蓝牙按钮触发截图")
        // 使用统一截图入口
        ScreenshotService.shared.startScreenshot()
    }

    @objc private func onScreenshotTriggered() {
        print("[DEBUG] 快捷键/菜单栏触发截图")
        // 使用统一截图入口
        ScreenshotService.shared.startScreenshot()
    }

    /// 菜单栏「再录一次」（#200）。热键那条路直接接 shortcuts?.onRerecordLastSelection
    @MainActor
    @objc private func onRerecordLastRecording() {
        V2RecordingController.shared.startWithLastSelection()
    }

    // P2.2: 清除图标缓存
    @objc private func onClearIconCache() {
        print("[DEBUG] 清除图标缓存")
        LucideView.clearCache()
        recordStore?.postToast("图标缓存已清除", type: "success")
    }

    deinit {
        cancellables.removeAll()
        NotificationCenter.default.removeObserver(self)
    }
}
