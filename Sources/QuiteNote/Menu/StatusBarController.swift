import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers

/// 菜单栏图标与菜单管理，含快捷入口与状态指示
final class StatusBarController {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let store: RecordStore
    private let bluetooth: BluetoothManager
    private let toggleAction: () -> Void
    private let forceShowAction: () -> Void
    private var cancellables = Set<AnyCancellable>()
    /// 启动器快捷键冲突提示项（菜单重建时更新引用，menuWillOpen 刷新可见性）
    private weak var launcherConflictItem: NSMenuItem?
    /// 「再录一次」菜单项（#200）：没录过时藏起来（menuWillOpen 刷新可见性）
    private weak var rerecordItem: NSMenuItem?
    /// 菜单 delegate 代理（NSMenu.delegate 弱引用，这里强持有生命周期）
    private lazy var menuWillOpenProxy: MenuWillOpenProxy = {
        let proxy = MenuWillOpenProxy()
        proxy.onWillOpen = { [weak self] in
            self?.launcherConflictItem?.isHidden = !KeyboardShortcutManager.launcherShortcutConflict
            self?.rerecordItem?.isHidden = PreferencesManager.shared.lastRecordingSelection == nil
        }
        return proxy
    }()

    /// 初始化状态栏与菜单结构
    init(store: RecordStore, bluetooth: BluetoothManager, toggleAction: @escaping () -> Void, forceShowAction: @escaping () -> Void) {
        self.store = store
        self.bluetooth = bluetooth
        self.toggleAction = toggleAction
        self.forceShowAction = forceShowAction
        setupMenu()
        
        store.$enableAI
            .sink { [weak self] _ in self?.setupMenu() }
            .store(in: &cancellables)
        
        // 监听记录变化，更新菜单
        store.$records
            .sink { [weak self] _ in self?.setupMenu() }
            .store(in: &cancellables)
            
        // 监听偏好设置变化，更新快捷键
        PreferencesManager.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // 延迟一帧确保数据已更新
                DispatchQueue.main.async {
                    self?.setupMenu()
                }
            }
            .store(in: &cancellables)
    }

    /// 「新建贴纸」菜单项的 keyEquivalent / keyEquivalentModifierMask——纯函数，单测钉死。
    /// 由偏好计算（与 Carbon 热键注册同一套归一化：key 小写、修饰键只留 ⌘⌥⇧⌃）；
    /// 禁用（空键）时 keyEquivalent 为空，菜单项不显示快捷键但仍可点击
    static func newStickyNoteMenuShortcut(key: String, flags: Int) -> (keyEquivalent: String, modifierMask: NSEvent.ModifierFlags) {
        let registration = KeyboardShortcutManager.hotkeyRegistration(key: key, flags: flags)
        return (keyEquivalent: registration.key, modifierMask: registration.modifiers)
    }

    /// 构建菜单与状态更新
    private func setupMenu() {
        // 尝试从多个来源加载图标
        let icon: NSImage? = {
            // 1. 优先尝试加载生成的 PNG
            if let path = Bundle.main.path(forResource: "StatusBarIcon", ofType: "png"),
               let image = NSImage(contentsOfFile: path) {
                image.isTemplate = true
                return image
            }
            // 2. 尝试命名加载
            if let image = NSImage(named: "StatusBarIcon") {
                image.isTemplate = true
                return image
            }
            // 3. 备选方案：系统图标
            let sparkles = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Quite Note")
            sparkles?.isTemplate = true
            return sparkles
        }()

        if let icon = icon {
            // 状态栏标准高度通常为 22pt，图标建议 16x16 或 18x18
            icon.size = NSSize(width: 18, height: 18)
            statusItem.button?.image = icon
            statusItem.button?.imagePosition = .imageLeft
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        
        // 记录统计信息
        let today = Calendar.current.startOfDay(for: Date())
        let todayRecords = store.records.filter { $0.createdAt >= today }
        let statsTitle = String(
            format: L("menu.stats", fallback: "Records: %ld total, %ld today"),
            locale: Locale.current,
            store.records.count,
            todayRecords.count
        )
        let statsInfo = NSMenuItem(title: statsTitle, action: nil, keyEquivalent: "")
        statsInfo.isEnabled = false
        menu.addItem(statsInfo)
        
        menu.addItem(NSMenuItem.separator())
        let toggle = NSMenuItem(title: L("menu.togglePanel", fallback: "Show/Hide Floating Panel"), action: #selector(onToggle), keyEquivalent: "r")
        toggle.keyEquivalentModifierMask = [.option, .command]
        toggle.target = self
        toggle.isEnabled = true
        menu.addItem(toggle)
        
        let force = NSMenuItem(title: L("menu.forceCenter", fallback: "Show and Center Window"), action: #selector(onForceShow), keyEquivalent: "R")
        force.keyEquivalentModifierMask = [.option, .command, .shift]
        force.target = self
        force.isEnabled = true
        menu.addItem(force)
        
        // 新建贴纸：快捷键动态读偏好（与设置 → 便利贴 共用同一组键，默认 ⌥⇧⌘N）；
        // 禁用（空键）时 keyEquivalent 为空，菜单项不显示快捷键但仍可点击
        let newStickyShortcut = Self.newStickyNoteMenuShortcut(
            key: PreferencesManager.shared.stickyNoteShortcut,
            flags: PreferencesManager.shared.stickyNoteShortcutFlags
        )
        let newSticky = NSMenuItem(title: L("menu.newSticky", fallback: "New Sticky Note"), action: #selector(onNewStickyNote), keyEquivalent: newStickyShortcut.keyEquivalent)
        newSticky.keyEquivalentModifierMask = newStickyShortcut.modifierMask
        newSticky.target = self
        newSticky.isEnabled = true
        menu.addItem(newSticky)
        
        let capture = NSMenuItem(title: L("menu.captureClipboard", fallback: "Capture Current Clipboard"), action: #selector(onCapture), keyEquivalent: "c")
        capture.keyEquivalentModifierMask = [.option, .command]
        capture.target = self
        capture.isEnabled = true
        menu.addItem(capture)

        // 剪贴板历史（快捷键动态读取，与设置页共用同一 UserDefaults 键）
        let clipboardKey = PreferencesManager.shared.clipboardOpenShortcut
        let clipboardFlags = NSEvent.ModifierFlags(rawValue: UInt(PreferencesManager.shared.clipboardOpenShortcutFlags))
        let clipboardHistory = NSMenuItem(title: L("menu.clipboardHistory", fallback: "Clipboard History"), action: #selector(onOpenClipboardHistory), keyEquivalent: clipboardKey)
        clipboardHistory.keyEquivalentModifierMask = clipboardFlags
        clipboardHistory.target = self
        clipboardHistory.isEnabled = true
        menu.addItem(clipboardHistory)

        // 应用启动器（快捷键动态读取，默认 ⌥空格）
        let launcherKey = PreferencesManager.shared.launcherOpenShortcut
        let launcherFlags = NSEvent.ModifierFlags(rawValue: UInt(PreferencesManager.shared.launcherOpenShortcutFlags))
        let appLauncher = NSMenuItem(title: L("menu.appLauncher", fallback: "App Launcher"), action: #selector(onOpenAppLauncher), keyEquivalent: launcherKey)
        appLauncher.keyEquivalentModifierMask = launcherFlags
        appLauncher.target = self
        appLauncher.isEnabled = true
        menu.addItem(appLauncher)

        // ⌥空格被其他应用占用时（Carbon -9868 全局唯一：Raycast/Alfred 等先注册即持有），
        // 此前只有设置页和诊断日志可见，用户无感知——菜单栏给出直达换键入口。
        // 可见性在 menuWillOpen 时刷新（冲突可能被 1.5s 重试化解）
        let launcherConflict = NSMenuItem(title: "⚠️ 启动器快捷键被其他应用占用，点击更换…", action: #selector(openLauncherShortcutSettings), keyEquivalent: "")
        launcherConflict.target = self
        launcherConflict.isEnabled = true
        launcherConflict.isHidden = !KeyboardShortcutManager.launcherShortcutConflict
        menu.addItem(launcherConflict)
        launcherConflictItem = launcherConflict
        menu.delegate = menuWillOpenProxy

        // 动态读取截图快捷键
        let screenshotShortcut = PreferencesManager.shared.screenshotShortcut
        let screenshotFlags = NSEvent.ModifierFlags(rawValue: UInt(PreferencesManager.shared.screenshotShortcutFlags))
        
        let screenshot = NSMenuItem(title: L("menu.captureScreenshot", fallback: "Capture Screenshot"), action: #selector(onScreenshot), keyEquivalent: screenshotShortcut)
        screenshot.keyEquivalentModifierMask = screenshotFlags
        screenshot.target = self
        screenshot.isEnabled = true
        menu.addItem(screenshot)

        // 再录一次：沿用上次录的区域直接开录（⌥⌘⇧S，#200）
        let rerecord = NSMenuItem(title: L("menu.rerecordLastRecording", fallback: "Record Last Region Again"),
                                  action: #selector(onRerecordLastRecording), keyEquivalent: "s")
        rerecord.keyEquivalentModifierMask = [.option, .command, .shift]
        rerecord.target = self
        rerecord.isHidden = PreferencesManager.shared.lastRecordingSelection == nil
        menu.addItem(rerecord)
        rerecordItem = rerecord

        let bulk = NSMenuItem(title: L("menu.bulkSummarize", fallback: "Summarize 3 Records"), action: #selector(onBulkSummarize), keyEquivalent: "a")
        bulk.keyEquivalentModifierMask = [.option, .command]
        bulk.target = self
        bulk.isEnabled = true
        menu.addItem(bulk)
        let aiToggle = NSMenuItem(
            title: store.enableAI
                ? L("menu.aiOn", fallback: "AI Auto Summary: On")
                : L("menu.aiOff", fallback: "AI Auto Summary: Off"),
            action: #selector(onToggleAI),
            keyEquivalent: "a"
        )
        aiToggle.keyEquivalentModifierMask = [.shift, .option, .command]
        aiToggle.target = self
        aiToggle.isEnabled = true
        menu.addItem(aiToggle)
        let export = NSMenuItem(title: L("menu.exportMarkdown", fallback: "Export All Records as Markdown"), action: #selector(onExport), keyEquivalent: "e")
        export.keyEquivalentModifierMask = [.option, .command]
        export.target = self
        export.isEnabled = true
        menu.addItem(export)
        menu.addItem(NSMenuItem.separator())

        // 🧪 开发工具
        let testHeader = NSMenuItem(title: "开发工具", action: nil, keyEquivalent: "")
        testHeader.isEnabled = false
        menu.addItem(testHeader)

        let algoTest = NSMenuItem(title: "🧪 运行算法对比测试", action: #selector(onAlgorithmTest), keyEquivalent: "t")
        algoTest.keyEquivalentModifierMask = [.option, .command]
        algoTest.target = self
        algoTest.isEnabled = true
        menu.addItem(algoTest)
        menu.addItem(NSMenuItem.separator())

        // 最近记录快速访问
        let recentRecords = Array(store.records.sorted(by: { $0.createdAt > $1.createdAt }).prefix(5))
        if !recentRecords.isEmpty {
            let recentHeader = NSMenuItem(title: L("menu.recentRecords", fallback: "Recent Records"), action: nil, keyEquivalent: "")
            recentHeader.isEnabled = false
            menu.addItem(recentHeader)
            
            for (index, record) in recentRecords.enumerated() {
                let preview = String(record.content.prefix(30))
                let title = (record.summary?.isEmpty ?? true) ? preview : "\(record.summary?.prefix(30) ?? "")"
                let menuItem = NSMenuItem(title: "\(index + 1). \(title)", action: #selector(onOpenRecentRecord(_:)), keyEquivalent: "")
                menuItem.target = self
                menuItem.tag = index // 使用tag存储记录索引
                menuItem.toolTip = record.content
                menu.addItem(menuItem)
            }
            menu.addItem(NSMenuItem.separator())
        }
        
        // 高级功能
        let clearAll = NSMenuItem(title: L("menu.clearAll", fallback: "Clear All Records"), action: #selector(onClearAll), keyEquivalent: "")
        clearAll.target = self
        clearAll.isEnabled = !store.records.isEmpty
        menu.addItem(clearAll)
        
        menu.addItem(NSMenuItem.separator())

        // 开机自启动（状态每次重建菜单时从登录项注册表实时读取）
        let launch = NSMenuItem(title: "开机时启动", action: #selector(onToggleLaunchAtLogin), keyEquivalent: "")
        launch.target = self
        launch.isEnabled = true
        launch.state = PreferencesManager.shared.launchAtLogin ? .on : .off
        menu.addItem(launch)

        let feedback = NSMenuItem(title: "用户反馈…", action: #selector(openFeedback), keyEquivalent: "")
        feedback.target = self
        feedback.isEnabled = true
        menu.addItem(feedback)
        let checkUpdate = NSMenuItem(title: "检查更新…", action: #selector(onCheckForUpdates), keyEquivalent: "")
        checkUpdate.target = self
        checkUpdate.isEnabled = true
        menu.addItem(checkUpdate)
        let prefs = NSMenuItem(title: "偏好设置", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        prefs.isEnabled = true
        menu.addItem(prefs)
        let about = NSMenuItem(title: "关于 QuiteNote", action: #selector(onAbout), keyEquivalent: "")
        about.target = self
        menu.addItem(about)
        let quit = NSMenuItem(title: "退出应用", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        quit.isEnabled = true
        menu.addItem(quit)
        statusItem.menu = menu
    }

    /// 菜单：显示/隐藏悬浮窗
    @objc private func onToggle() {
        print("[DEBUG] 状态栏菜单点击：显示/隐藏悬浮窗")
        toggleAction()
    }

    /// 菜单：强制显示
    @objc private func onForceShow() {
        print("[DEBUG] 状态栏菜单点击：强制显示并居中")
        forceShowAction()
    }

    @objc private func onNewStickyNote() {
        StickyNoteManager.shared.createNewNote()
    }

    /// 菜单：打开设置
    @objc private func openSettings() {
        QuiteNoteNotification.post(.showSettings)
    }

    /// 菜单：启动器快捷键冲突 → 直达启动器设置 tab 换键
    @objc private func openLauncherShortcutSettings() {
        QuiteNoteNotification.post(.showSettings, object: nil, userInfo: ["tab": "launcher"])
    }

    /// 菜单：用户反馈（打开设置并直接切到反馈 Tab；SettingsOverlayView onAppear 读取该 flag）
    @objc private func openFeedback() {
        UserDefaults.standard.set(true, forKey: "qn.openFeedbackTabOnShow")
        QuiteNoteNotification.post(.showSettings)
    }

    /// 菜单：切换开机自启动（设置失败时给出原因提示，菜单勾选态回读系统实际状态）
    @objc private func onToggleLaunchAtLogin() {
        let target = !PreferencesManager.shared.launchAtLogin
        if PreferencesManager.shared.setLaunchAtLogin(target) {
            store.postToast(target ? "开机自启动已开启" : "开机自启动已关闭")
        } else if PreferencesManager.shared.loginItemNeedsApproval {
            store.postToast("需在「系统设置 → 通用 → 登录项」中允许 QuiteNote", type: "error")
        } else {
            store.postToast("开机自启动设置失败，请稍后重试", type: "error")
        }
        setupMenu()
    }

    /// 菜单：退出应用
    @objc private func quit() { NSApp.terminate(nil) }

    /// 菜单：批量重新提炼
    @objc private func onBulkSummarize() { store.bulkResummarize() }

    /// 菜单：通过系统保存面板导出所有记录为 Markdown
    @objc private func onExport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "QuiteNote_Export.md"
        panel.title = "导出 Quite Note 记录"
        panel.prompt = "导出"

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            // 整库导出是异步的：保存位置定下来之后才开始读库
            self.store.exportMarkdown { result in
                RecordMarkdownExport.write(result, to: url, store: self.store) { url in
                    self.store.postLightHint("导出成功：\(url.lastPathComponent)")
                }
            }
        }
    }

    /// 菜单：采集剪贴板（触发与硬件按钮一致的逻辑）
    @objc private func onCapture() { QuiteNoteNotification.post(.bluetoothCaptureClipboard) }

    /// 菜单：打开剪贴板历史面板
    @objc private func onOpenClipboardHistory() {
        Task { @MainActor in
            ClipboardHistoryPanelController.shared.toggle()
        }
    }

    /// 菜单：打开应用启动器面板
    @objc private func onOpenAppLauncher() {
        Task { @MainActor in
            AppLauncherPanelController.shared.toggle()
        }
    }

    @objc private func onToggleAI() {
        store.enableAI.toggle()
        store.savePreferences()
        store.postToast(store.enableAI ? "AI 已开启" : "AI 已关闭")
        setupMenu()
    }

    @objc private func onScreenshot() {
        // 通过 NotificationCenter 发送截图通知，让 MainApp 处理
        NotificationCenter.default.post(name: NSNotification.Name("qn.screenshot.trigger"), object: nil)
    }

    @objc private func onRerecordLastRecording() {
        NotificationCenter.default.post(name: NSNotification.Name("qn.recording.rerecordLastSelection"), object: nil)
    }
    
    @objc private func onOpenRecentRecord(_ sender: NSMenuItem) {
        let recentRecords = Array(store.records.sorted(by: { $0.createdAt > $1.createdAt }).prefix(5))
        guard sender.tag < recentRecords.count else { return }
        
        let record = recentRecords[sender.tag]
        
        // 显示悬浮窗并展开特定记录
        forceShowAction()
        
        // 通过通知展开特定记录
        QuiteNoteNotification.post(.expandRecord, object: record.id)
    }
    
    /// 菜单：清空所有记录
    @objc private func onClearAll() {
        let alert = NSAlert()
        alert.messageText = "确认清空所有记录"
        alert.informativeText = "此操作不可撤销，将永久删除所有记录。"
        alert.alertStyle = .critical
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清空")
        
        if alert.runModal() == .alertSecondButtonReturn {
            store.clearAll()
            setupMenu() // 更新菜单状态
        }
    }

    /// 菜单：运行算法对比测试（已移除拼接功能）
    @objc private func onAlgorithmTest() {
        let alert = NSAlert()
        alert.messageText = "功能已移除"
        alert.informativeText = "拼接功能已被移除，现在只保存原始帧到临时文件夹。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "确定")
        alert.runModal()
    }

    /// 菜单：检查更新（Sparkle 手动检查，无新版弹「已是最新」提示）。菜单动作在主线程。
    @MainActor
    @objc private func onCheckForUpdates() {
        UpdateManager.shared.checkForUpdates()
    }

    /// 菜单：关于应用
    @objc private func onAbout() {
        let alert = NSAlert()
        alert.messageText = "QuiteNote"
        // 版本号与 Info.plist 同源（CFBundleShortVersionString，由 build 脚本从 git tag 写入）
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        alert.informativeText = "版本 \(version)\n\n一个简洁的剪切板历史记录和AI提炼工具\n\n© 2025 QuiteNote Team"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "确定")
        alert.runModal()
    }

    deinit {
        cancellables.removeAll()
    }
}

/// 菜单打开时刷新冲突提示可见性（launcherShortcutConflict 可能被延迟重试化解/复现）。
/// StatusBarController 非 NSObject，用代理对象桥接 NSMenuDelegate（menu.delegate 弱引用，需自持）
private final class MenuWillOpenProxy: NSObject, NSMenuDelegate {
    var onWillOpen: () -> Void = {}
    func menuWillOpen(_ menu: NSMenu) { onWillOpen() }
}
