import Foundation
import AppKit
import Combine
import ServiceManagement

struct LastRecordingSelection {
    let normalizedRect: CGRect
    let displayID: CGDirectDisplayID
}

final class PreferencesManager: ObservableObject {
    static let shared = PreferencesManager()
    private let d = UserDefaults.standard

    private init() {
        migratePromptsIfNeeded()
        migrateAIConnectionIfNeeded()
    }

    private func migrateAIConnectionIfNeeded() {
        guard d.object(forKey: "aiConnectionKind") == nil else { return }
        // Existing users can have an unconfigured legacy model key but a saved
        // Keychain credential, so both places must stay authoritative.
        let hasLegacyModel = d.object(forKey: "openAIBaseURL") != nil ||
            d.object(forKey: "openAIModel") != nil
        let hasLegacyKey = KeychainHelper.shared.read(
            service: "QuiteNote",
            account: "openai_api_key"
        ) != nil
        let kind: AIConnectionKind = (hasLegacyModel || hasLegacyKey) ? .customOpenAI : .magpie
        d.set(kind.rawValue, forKey: "aiConnectionKind")
    }

    private func migratePromptsIfNeeded() {
        let oldSysDefault1 = "你是一个专业的问题分析助手。请仔细分析以下文本，提炼出其中的核心问题或关键点。严格输出以下 JSON 字段，不要包含多余文本：{\"title\":不超过{titleLimit}字的问题标题,\"summary\":不超过{summaryLimit}字的问题总结,\"confidence\":0-1 之间置信度，仅数字}"
        let oldSysDefault2 = """
        你是一个专业的内容分析助手，擅长对各种文本内容（包括但不限于 URL、API Key、密钥、代码片段、技术文档、日常随笔等）进行分类和总结。
        
        请按照以下格式返回 JSON 结果：
        1. **title**: 概括内容的核心，不超过 {titleLimit} 字。如果是 API Key 或密钥，标题应指明其用途或来源（如 "OpenAI API Key"）。
        2. **summary**: 提炼核心要点，不超过 {summaryLimit} 字。如果是代码，说明其功能；如果是密钥，提醒安全存储。
        3. **tags**: 识别内容的分类。
        4. **keywords**: 提取 3-10 个精细化的搜索关键词。
           - 必须以 # 开头（如 #APIKey, #SwiftUI, #Deployment）。
           - 关键词应包含具体的技术栈、工具名或业务场景。
           - 总数不得超过 10 个。
        5. **confidence**: 0-1 之间的分析置信度。

        严格输出 JSON 格式，字段如下：{"title": string, "summary": string, "confidence": number, "tags": [string], "keywords": [string]}
        """
        
        let _ = "请分析以下文本，提炼出其中的内容核心：\n\n{content}\n\n只返回 JSON，确保分析精准且聚焦。"
        
        let currentSys = d.string(forKey: "aiSystemPrompt")
        if currentSys == oldSysDefault1 || currentSys == oldSysDefault2 {
            d.removeObject(forKey: "aiSystemPrompt")
        }
        
        if d.string(forKey: "aiUserPrompt") == "请分析以下文本，提炼出其中的问题或关键点：\n\n{content}\n\n只返回 JSON，确保标题和总结都聚焦于问题本身。" {
            d.removeObject(forKey: "aiUserPrompt")
        }
    }

    // 新安装默认关闭，避免用户未明确同意时自动把剪贴板内容发送给第三方 AI。
    var enableAI: Bool { d.object(forKey: "enableAI") == nil ? false : d.bool(forKey: "enableAI") }
    var titleLimit: Int { max(15, d.integer(forKey: "titleLimit")) }
    var summaryTrigger: Int { max(0, d.integer(forKey: "summaryTrigger")) }
    var summaryLimit: Int { max(50, d.integer(forKey: "summaryLimit")) }
    var dedupEnabled: Bool { d.object(forKey: "dedupEnabled") == nil ? true : d.bool(forKey: "dedupEnabled") }
    var maxScreenshots: Int { let v = d.integer(forKey: "maxScreenshots"); return v == 0 ? 200 : v }
    var debounceSeconds: Int { let v = d.integer(forKey: "debounceSeconds"); return v == 0 ? 1 : v }
    var windowLock: Bool { d.object(forKey: "windowLock") == nil ? false : d.bool(forKey: "windowLock") }
    var animationsEnabled: Bool { d.object(forKey: "animationsEnabled") == nil ? true : d.bool(forKey: "animationsEnabled") }
    var rememberWindowPosition: Bool { d.object(forKey: "rememberWindowPosition") == nil ? true : d.bool(forKey: "rememberWindowPosition") }

    // 界面音效（SoundEffectManager）：总开关 / ⌘C 捕获提示音单独开关。响度跟随系统「提示音」音量，
    // App 内不单独存音量（走 AudioServices 系统音效，没有音量接口，见 SoundEffectManager）
    var soundEnabled: Bool { d.object(forKey: "soundEnabled") == nil ? true : d.bool(forKey: "soundEnabled") }
    var soundCopyEnabled: Bool { d.object(forKey: "soundCopyEnabled") == nil ? true : d.bool(forKey: "soundCopyEnabled") }

    // 快捷入口：允许其它 App / 网页通过 URL scheme（quitenote://save）写入记录。默认开；
    // 关着时 save 路由只给一条轻提示并回 x-cancel，不写任何数据（设计稿 4.2）
    var allowExternalURLEntry: Bool { d.object(forKey: "allowExternalURLEntry") == nil ? true : d.bool(forKey: "allowExternalURLEntry") }
    func setAllowExternalURLEntry(_ v: Bool) {
        objectWillChange.send()
        d.set(v, forKey: "allowExternalURLEntry")
        DiagnosticCenter.info("QuickEntry", v ? "已允许 URL scheme 写入" : "已禁止 URL scheme 写入")
    }
    var attachmentsPath: String? { d.string(forKey: "attachmentsPath") }
    var preferredEditor: String { d.string(forKey: "preferredEditor") ?? "System Default" }

    // 截图设置
    var screenshotShortcut: String { d.string(forKey: "screenshotShortcut") ?? "s" }
    var screenshotShortcutFlags: Int { d.object(forKey: "screenshotShortcutFlags") == nil ? Int(NSEvent.ModifierFlags([.command, .shift]).rawValue) : d.integer(forKey: "screenshotShortcutFlags") }
    var screenshotSaveToClipboard: Bool { d.object(forKey: "screenshotSaveToClipboard") == nil ? true : d.bool(forKey: "screenshotSaveToClipboard") }
    /// 截图会话开始时收起悬浮窗（主面板 / 浮球）。**默认不收起**（用户 2026-12-06 拍板：
    /// 「默认展示出来就可以了，默认不隐藏」——有时候就是要截 App 自己）；想要旧行为的
    /// 在设置里打开这个开关
    var screenshotHideOverlayWindows: Bool { d.bool(forKey: "screenshotHideOverlayWindows") }

    var openAIBaseURL: String { d.string(forKey: "openAIBaseURL") ?? "https://api.openai.com/v1" }
    var openAIModel: String { d.string(forKey: "openAIModel") ?? "gpt-4o-mini" }
    var magpieBaseURL: String {
        let value = d.string(forKey: "magpieBaseURL") ?? "http://127.0.0.1:3425"
        return value.isEmpty ? "http://127.0.0.1:3425" : value
    }
    var magpieModelID: String? {
        let value = d.string(forKey: "magpieModelID")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty == false) ? value : nil
    }
    var aiConnectionKind: AIConnectionKind {
        AIConnectionKind(rawValue: d.string(forKey: "aiConnectionKind") ?? "") ?? .magpie
    }
    
    // AI 提示词配置
    var aiSystemPrompt: String { 
        d.string(forKey: "aiSystemPrompt") ?? """
        你是一个专业的内容分析助手，擅长对各种文本内容（包括但不限于 URL、API Key、密钥、代码片段、技术文档、日常随笔等）进行多维度分类和总结。
        
        请按照以下格式返回 JSON 结果：
        1. **title**: 概括内容的核心，不超过 {titleLimit} 字。如果是 API Key 或密钥，标题应指明其用途或来源（如 "OpenAI API Key"）。
        2. **summary**: 提炼核心要点，不超过 {summaryLimit} 字。如果是代码，说明其功能；如果是密钥，提醒安全存储。
        3. **tags**: 识别内容的分类标签。请从以下维度进行考虑：
           - **内容属性**: 如 [代码, 文档, 密钥, 配置, 链接, 笔记]
           - **技术/工具**: 如 [Swift, Python, OpenAI, AWS, Git]
           - **业务/场景**: 如 [支付, 认证, 部署, 需求, 学习]
           识别规则：识别内容的分类，**严禁包含 # 符号**。
        4. **keywords**: 提取 3-10 个精细化的搜索关键词。
           - **必须以 # 开头**（如 #APIKey, #SwiftUI, #Deployment）。
           - 关键词应包含具体的技术栈、工具名或业务场景。
           - 总数不得超过 10 个。
        5. **confidence**: 0-1 之间的分析置信度。

        严格输出 JSON 格式，字段如下：{"title": string, "summary": string, "confidence": number, "tags": [string], "keywords": [string]}
        """ 
    }
    var aiUserPrompt: String { 
        d.string(forKey: "aiUserPrompt") ?? "请分析以下文本，提炼出其中的内容核心：\n\n{content}\n\n只返回 JSON，确保分析精准且聚焦。" 
    }

    func setEnableAI(_ v: Bool) { d.set(v, forKey: "enableAI") }
    func setTitleLimit(_ v: Int) { d.set(v, forKey: "titleLimit") }
    func setSummaryTrigger(_ v: Int) { d.set(v, forKey: "summaryTrigger") }
    func setSummaryLimit(_ v: Int) { d.set(v, forKey: "summaryLimit") }
    func setDedupEnabled(_ v: Bool) { d.set(v, forKey: "dedupEnabled") }
    func setMaxScreenshots(_ v: Int) { d.set(v, forKey: "maxScreenshots") }
    func setWindowLock(_ v: Bool) { d.set(v, forKey: "windowLock") }
    func setAnimationsEnabled(_ v: Bool) { d.set(v, forKey: "animationsEnabled") }
    func setRememberWindowPosition(_ v: Bool) { d.set(v, forKey: "rememberWindowPosition") }
    // 开关变化落日志：用户报「没声音」时能直接看出是不是关过
    func setSoundEnabled(_ v: Bool) {
        d.set(v, forKey: "soundEnabled")
        DiagnosticCenter.info("Sound", v ? "界面音效已开启" : "界面音效已关闭")
    }
    func setSoundCopyEnabled(_ v: Bool) {
        d.set(v, forKey: "soundCopyEnabled")
        DiagnosticCenter.info("Sound", v ? "复制提示音已开启" : "复制提示音已关闭")
    }

    // MARK: - 开机自启动（macOS 13+ SMAppService）
    // 状态以系统登录项注册表为准（不落 UserDefaults）：用户可能在「系统设置 → 通用 → 登录项」里手动增删，
    // 只存 UserDefaults 会与系统实际状态脱节。resetAll() 也不动它——系统级注册不属于应用内偏好。

    /// 登录项是否已注册
    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }
    /// 系统要求用户到登录项列表里手动放行（注册被挂起）
    var loginItemNeedsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    /// 设置开机自启动；返回是否成功，失败时调用方应回读 `launchAtLogin` 回退 UI
    @discardableResult
    func setLaunchAtLogin(_ v: Bool) -> Bool {
        let service = SMAppService.mainApp
        guard v != (service.status == .enabled) else { return true }
        do {
            if v {
                try service.register()
            } else {
                try service.unregister()
            }
            DiagnosticCenter.info("App", v ? "开机自启动已开启" : "开机自启动已关闭")
            return true
        } catch {
            DiagnosticCenter.error("App", "开机自启动设置失败: \(error.localizedDescription)")
            return false
        }
    }
    func setAttachmentsPath(_ v: String?) { d.set(v, forKey: "attachmentsPath") }
    func setPreferredEditor(_ v: String) {
        d.set(v, forKey: "preferredEditor")
        if !v.hasPrefix("/") {
            SecurityScopedBookmarkStore.shared.remove(forKey: "preferredEditorBookmark")
        }
    }

    @discardableResult
    func setPreferredEditor(_ url: URL) -> Bool {
        guard SecurityScopedBookmarkStore.shared.save(url, forKey: "preferredEditorBookmark") else {
            return false
        }
        d.set(url.path, forKey: "preferredEditor")
        return true
    }

    func setScreenshotShortcut(_ v: String) { 
        objectWillChange.send()
        d.set(v, forKey: "screenshotShortcut") 
    }
    func setScreenshotShortcutFlags(_ v: Int) { 
        objectWillChange.send()
        d.set(v, forKey: "screenshotShortcutFlags") 
    }
    func setScreenshotSaveToClipboard(_ v: Bool) { d.set(v, forKey: "screenshotSaveToClipboard") }
    func setScreenshotHideOverlayWindows(_ v: Bool) { d.set(v, forKey: "screenshotHideOverlayWindows") }

    // 截图、录屏和快剪成片共用的导出目录。空字符串表示首次导出时必须让用户选择目录。
    var screenshotSaveDirectory: String { d.string(forKey: "screenshotSaveDirectory") ?? "" }
    @discardableResult
    func setScreenshotSaveDirectory(_ v: String) -> Bool {
        guard !v.isEmpty else { return setScreenshotSaveDirectory(nil) }
        return setScreenshotSaveDirectory(URL(fileURLWithPath: (v as NSString).expandingTildeInPath,
                                              isDirectory: true))
    }

    /// 同时持久化安全作用域书签，确保下次启动仍能按用户所选目录导出。
    @discardableResult
    func setScreenshotSaveDirectory(_ url: URL?) -> Bool {
        if let url, !SecurityScopedBookmarkStore.shared.save(url, forKey: UserExportDirectory.bookmarkKey) {
            DiagnosticCenter.error("Save", "保存导出目录授权失败")
            return false
        }
        objectWillChange.send()
        d.set(url?.path ?? "", forKey: "screenshotSaveDirectory")
        if url == nil { SecurityScopedBookmarkStore.shared.remove(forKey: UserExportDirectory.bookmarkKey) }
        return true
    }

    // 保存截图文件后自动复制绝对路径到剪贴板
    var screenshotCopyPathAfterSave: Bool { d.object(forKey: "screenshotCopyPathAfterSave") == nil ? true : d.bool(forKey: "screenshotCopyPathAfterSave") }

    // MARK: - 剪贴板历史（PRD：本地 Alfred 式剪贴板历史）

    /// 总开关（默认开，但首次引导未确认前不捕获——见 clipboardOnboarded）
    var clipboardHistoryEnabled: Bool { d.object(forKey: "clipboardHistoryEnabled") == nil ? true : d.bool(forKey: "clipboardHistoryEnabled") }
    /// 首次引导是否已确认（确认前监控不启动，PRD 4.1）
    var clipboardOnboarded: Bool { d.bool(forKey: "clipboardOnboarded") }
    /// 暂停截止时间（"暂停 1 小时/到明天"用；nil = 未暂停）
    var clipboardPausedUntil: Date? { d.object(forKey: "clipboardPausedUntil") as? Date }
    /// 是否处于暂停中
    var isClipboardPaused: Bool {
        if let until = clipboardPausedUntil { return Date() < until }
        return false
    }

    // 记录内容开关（PRD 8.2）
    var clipboardRecordText: Bool { d.object(forKey: "clipboardRecordText") == nil ? true : d.bool(forKey: "clipboardRecordText") }
    var clipboardRecordImage: Bool { d.object(forKey: "clipboardRecordImage") == nil ? true : d.bool(forKey: "clipboardRecordImage") }
    var clipboardRecordLink: Bool { d.object(forKey: "clipboardRecordLink") == nil ? true : d.bool(forKey: "clipboardRecordLink") }
    var clipboardRecordFile: Bool { d.object(forKey: "clipboardRecordFile") == nil ? true : d.bool(forKey: "clipboardRecordFile") }
    var clipboardRecordSourceApp: Bool { d.object(forKey: "clipboardRecordSourceApp") == nil ? true : d.bool(forKey: "clipboardRecordSourceApp") }

    // 图片 OCR（PRD 8.3）
    var clipboardEnableOCR: Bool { d.object(forKey: "clipboardEnableOCR") == nil ? true : d.bool(forKey: "clipboardEnableOCR") }
    var clipboardOCRChinese: Bool { d.object(forKey: "clipboardOCRChinese") == nil ? true : d.bool(forKey: "clipboardOCRChinese") }
    var clipboardOCREnglish: Bool { d.object(forKey: "clipboardOCREnglish") == nil ? true : d.bool(forKey: "clipboardOCREnglish") }
    var clipboardOCRAutoRetry: Bool { d.object(forKey: "clipboardOCRAutoRetry") == nil ? true : d.bool(forKey: "clipboardOCRAutoRetry") }

    // 打开历史面板快捷键（PRD 6：默认 ⇧⌘V，可配置）
    var clipboardOpenShortcut: String { d.string(forKey: "clipboardOpenShortcut") ?? "v" }
    var clipboardOpenShortcutFlags: Int { d.object(forKey: "clipboardOpenShortcutFlags") == nil ? Int(NSEvent.ModifierFlags([.command, .shift]).rawValue) : d.integer(forKey: "clipboardOpenShortcutFlags") }

    // 打开应用启动器快捷键（默认 ⌥空格，可配置；与 Alfred/Raycast 同键位会注册失败并在设置页提示）
    var launcherOpenShortcut: String { d.string(forKey: "launcherOpenShortcut") ?? " " }
    var launcherOpenShortcutFlags: Int { d.object(forKey: "launcherOpenShortcutFlags") == nil ? Int(NSEvent.ModifierFlags([.option]).rawValue) : d.integer(forKey: "launcherOpenShortcutFlags") }

    // 便利贴快捷键（可配置；空字符串 = 禁用）。默认值集中在这里，设置页「恢复默认」与单测共用
    //
    // 来历：这两个热键原先在 StickyNoteManager.setupShortcuts() 里用 Carbon 硬编码注册
    //（⌘⇧N / ⌥⌘P），不归 KeyboardShortcutManager 管——设置里看不到、不能改、不能关。
    // Carbon 热键是系统级独占：⌘⇧N 注册后 Finder 的「新建文件夹」直接失效。
    // 收归统一管理时「新建」默认值改为 ⌥⇧⌘N：Finder 把带 N 的两键修饰组合全占了——
    // ⌘⇧N 新建文件夹、⌃⌘N 用所选项目新建文件夹、⌥⌘N 新建智能文件夹（⌥⌘N 还是 Xcode 的 New Group）；
    // 「固定到所有 Space」沿用 ⌥⌘P。
    // 老用户没有这两个键的存量值（以前是硬编码），升级后直接落到新默认值，无需迁移。
    static let defaultStickyNoteShortcut = "n"
    static let defaultStickyNoteShortcutFlags = Int(NSEvent.ModifierFlags([.option, .shift, .command]).rawValue)
    static let defaultStickySpacePinShortcut = "p"
    static let defaultStickySpacePinShortcutFlags = Int(NSEvent.ModifierFlags([.option, .command]).rawValue)

    /// 新建便利贴的全局热键按键（默认 ⌥⇧⌘N）
    var stickyNoteShortcut: String { d.string(forKey: "stickyNoteShortcut") ?? Self.defaultStickyNoteShortcut }
    var stickyNoteShortcutFlags: Int { d.object(forKey: "stickyNoteShortcutFlags") == nil ? Self.defaultStickyNoteShortcutFlags : d.integer(forKey: "stickyNoteShortcutFlags") }
    /// 切换「固定到所有 Space」的全局热键按键（默认 ⌥⌘P，作用于当前聚焦的便利贴）
    var stickySpacePinShortcut: String { d.string(forKey: "stickySpacePinShortcut") ?? Self.defaultStickySpacePinShortcut }
    var stickySpacePinShortcutFlags: Int { d.object(forKey: "stickySpacePinShortcutFlags") == nil ? Self.defaultStickySpacePinShortcutFlags : d.integer(forKey: "stickySpacePinShortcutFlags") }

    // 历史保留策略（PRD 4.3 / 8.5）
    var clipboardMaxEntries: Int { let v = d.integer(forKey: "clipboardMaxEntries"); return v == 0 ? 500 : v }
    /// 保留天数；0 = 永不过期
    var clipboardRetentionDays: Int { let v = d.integer(forKey: "clipboardRetentionDays"); return v == 0 ? 30 : v }

    /// 排除应用列表（bundleID 前缀匹配；默认覆盖常见密码管理器，PRD 8.6/15）
    var clipboardExcludedBundleIDs: [String] {
        d.stringArray(forKey: "clipboardExcludedBundleIDs") ?? [
            "com.agilebits.onepassword-osx",  // 1Password 7
            "com.1password.1password",        // 1Password 8+
            "com.bitwarden.desktop",          // Bitwarden
            "com.dashlane.Dashlane",          // Dashlane
            "com.apple.keychainaccess",       // 钥匙串访问
        ]
    }

    func setClipboardHistoryEnabled(_ v: Bool) {
        objectWillChange.send()
        d.set(v, forKey: "clipboardHistoryEnabled")
        ClipboardMonitor.shared.syncWithPreferences()
    }
    func setClipboardOnboarded(_ v: Bool) { d.set(v, forKey: "clipboardOnboarded") }
    func setClipboardPausedUntil(_ v: Date?) {
        objectWillChange.send()
        d.set(v, forKey: "clipboardPausedUntil")
        ClipboardMonitor.shared.syncWithPreferences()
    }
    func setClipboardRecordText(_ v: Bool) { d.set(v, forKey: "clipboardRecordText") }
    func setClipboardRecordImage(_ v: Bool) { d.set(v, forKey: "clipboardRecordImage") }
    func setClipboardRecordLink(_ v: Bool) { d.set(v, forKey: "clipboardRecordLink") }
    func setClipboardRecordFile(_ v: Bool) { d.set(v, forKey: "clipboardRecordFile") }
    func setClipboardRecordSourceApp(_ v: Bool) { d.set(v, forKey: "clipboardRecordSourceApp") }
    func setClipboardEnableOCR(_ v: Bool) { d.set(v, forKey: "clipboardEnableOCR") }
    func setClipboardOCRChinese(_ v: Bool) { d.set(v, forKey: "clipboardOCRChinese") }
    func setClipboardOCREnglish(_ v: Bool) { d.set(v, forKey: "clipboardOCREnglish") }
    func setClipboardOCRAutoRetry(_ v: Bool) { d.set(v, forKey: "clipboardOCRAutoRetry") }
    func setClipboardOpenShortcut(_ v: String) {
        objectWillChange.send()
        d.set(v, forKey: "clipboardOpenShortcut")
    }
    func setClipboardOpenShortcutFlags(_ v: Int) {
        objectWillChange.send()
        d.set(v, forKey: "clipboardOpenShortcutFlags")
    }
    func setLauncherOpenShortcut(_ v: String) {
        objectWillChange.send()
        d.set(v, forKey: "launcherOpenShortcut")
    }
    func setLauncherOpenShortcutFlags(_ v: Int) {
        objectWillChange.send()
        d.set(v, forKey: "launcherOpenShortcutFlags")
    }
    func setStickyNoteShortcut(_ v: String) {
        objectWillChange.send()
        d.set(v, forKey: "stickyNoteShortcut")
    }
    func setStickyNoteShortcutFlags(_ v: Int) {
        objectWillChange.send()
        d.set(v, forKey: "stickyNoteShortcutFlags")
    }
    func setStickySpacePinShortcut(_ v: String) {
        objectWillChange.send()
        d.set(v, forKey: "stickySpacePinShortcut")
    }
    func setStickySpacePinShortcutFlags(_ v: Int) {
        objectWillChange.send()
        d.set(v, forKey: "stickySpacePinShortcutFlags")
    }

    /// 新建便利贴的默认底色（StickyNoteColor 的 rawValue；缺省或无法识别的按默认深蓝处理）
    var stickyNoteDefaultColor: String {
        d.string(forKey: "stickyNoteDefaultColor") ?? StickyNoteColor.standard.rawValue
    }
    func setStickyNoteDefaultColor(_ v: StickyNoteColor) {
        objectWillChange.send()
        d.set(v.rawValue, forKey: "stickyNoteDefaultColor")
    }
    func setClipboardMaxEntries(_ v: Int) { d.set(v, forKey: "clipboardMaxEntries") }
    func setClipboardRetentionDays(_ v: Int) { d.set(v, forKey: "clipboardRetentionDays") }
    func setClipboardExcludedBundleIDs(_ v: [String]) { d.set(v, forKey: "clipboardExcludedBundleIDs") }

    // 录屏设置：两路音频独立开关（都关 = 无声录制；都开 = 带解说的会议场景）
    var recordingSystemAudio: Bool { d.object(forKey: "recordingSystemAudio") == nil ? true : d.bool(forKey: "recordingSystemAudio") }
    var recordingMicrophone: Bool { d.object(forKey: "recordingMicrophone") == nil ? false : d.bool(forKey: "recordingMicrophone") }
    /// 鼠标呈现：keep 保留 / hide 隐藏 / highlight 点击高亮（14.2+，旧系统回退保留）
    var recordingCursorMode: String { d.string(forKey: "recordingCursorMode") ?? V2RecordingCursorMode.keep.rawValue }
    /// 录制前倒计时：0 = 关闭；建议教程/演示使用 3 秒
    var recordingCountdownSeconds: Int {
        let value = d.integer(forKey: "recordingCountdownSeconds")
        return [0, 3, 5].contains(value) ? value : 0
    }

    /// 上次录屏区域：按显示器保存归一化坐标，避免分辨率变化或多屏切换时直接复用绝对坐标
    var lastRecordingSelection: LastRecordingSelection? {
        guard let values = d.dictionary(forKey: "lastRecordingSelection"),
              let displayID = values["displayID"] as? NSNumber,
              let x = values["x"] as? NSNumber,
              let y = values["y"] as? NSNumber,
              let width = values["width"] as? NSNumber,
              let height = values["height"] as? NSNumber else {
            return nil
        }

        let rect = CGRect(x: x.doubleValue, y: y.doubleValue,
                          width: width.doubleValue, height: height.doubleValue)
        guard rect.width > 0, rect.height > 0 else { return nil }
        return LastRecordingSelection(normalizedRect: rect,
                                      displayID: CGDirectDisplayID(displayID.uint32Value))
    }

    func setRecordingSystemAudio(_ v: Bool) {
        d.set(v, forKey: "recordingSystemAudio")
        objectWillChange.send()
    }

    func setRecordingMicrophone(_ v: Bool) {
        d.set(v, forKey: "recordingMicrophone")
        objectWillChange.send()
    }

    func setRecordingCursorMode(_ v: V2RecordingCursorMode) {
        d.set(v.rawValue, forKey: "recordingCursorMode")
        objectWillChange.send()
    }

    func setRecordingCountdownSeconds(_ v: Int) {
        d.set([0, 3, 5].contains(v) ? v : 0, forKey: "recordingCountdownSeconds")
        objectWillChange.send()
    }

    // GIF 导出（#202）：帧率 10 / 15，最大宽度 480 / 640；结果条上的 GIF 按钮和快剪里的「导出 GIF」共用
    var recordingGIFFrameRate: Double {
        let value = d.double(forKey: "recordingGIFFrameRate")
        return V2GIFExporter.frameRates.contains(value) ? value : V2GIFExporter.Options.standard.framesPerSecond
    }
    var recordingGIFMaxWidth: Int {
        let value = d.integer(forKey: "recordingGIFMaxWidth")
        return V2GIFExporter.maxWidths.contains(value) ? value : V2GIFExporter.Options.standard.maxWidth
    }

    /// 设置页里的那一档（帧率 × 宽度一起选）；偏好里是两个分开的值，对不上任何一档就当默认档
    var recordingGIFQuality: V2GIFQuality {
        V2GIFQuality.matching(.init(framesPerSecond: recordingGIFFrameRate, maxWidth: recordingGIFMaxWidth)) ?? .smooth
    }

    func setRecordingGIFQuality(_ quality: V2GIFQuality) {
        setRecordingGIFFrameRate(quality.options.framesPerSecond)
        setRecordingGIFMaxWidth(quality.options.maxWidth)
    }

    func setRecordingGIFFrameRate(_ v: Double) {
        d.set(V2GIFExporter.frameRates.contains(v) ? v : V2GIFExporter.Options.standard.framesPerSecond,
              forKey: "recordingGIFFrameRate")
        objectWillChange.send()
    }

    func setRecordingGIFMaxWidth(_ v: Int) {
        d.set(V2GIFExporter.maxWidths.contains(v) ? v : V2GIFExporter.Options.standard.maxWidth,
              forKey: "recordingGIFMaxWidth")
        objectWillChange.send()
    }

    /// 录完直接打开快剪（默认关：控制条原地变成结果条，不抢前台——#197）
    var recordingOpenEditorAfterStop: Bool {
        d.object(forKey: "recordingOpenEditorAfterStop") == nil ? false : d.bool(forKey: "recordingOpenEditorAfterStop")
    }

    func setRecordingOpenEditorAfterStop(_ v: Bool) {
        d.set(v, forKey: "recordingOpenEditorAfterStop")
        objectWillChange.send()
    }

    func setLastRecordingSelection(_ rect: CGRect, on screen: NSScreen) {
        guard rect.width > 0, rect.height > 0,
              screen.frame.width > 0, screen.frame.height > 0,
              let displayNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return
        }

        let size = screen.frame.size
        let normalized = CGRect(x: rect.minX / size.width,
                                y: rect.minY / size.height,
                                width: rect.width / size.width,
                                height: rect.height / size.height)
        d.set([
            "displayID": displayNumber,
            "x": normalized.minX,
            "y": normalized.minY,
            "width": normalized.width,
            "height": normalized.height
        ], forKey: "lastRecordingSelection")
    }

    func resolvedLastRecordingSelection(on screen: NSScreen) -> CGRect? {
        guard let saved = lastRecordingSelection,
              let displayNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              displayNumber.uint32Value == saved.displayID else {
            return nil
        }

        let size = screen.frame.size
        let rect = CGRect(x: saved.normalizedRect.minX * size.width,
                          y: saved.normalizedRect.minY * size.height,
                          width: saved.normalizedRect.width * size.width,
                          height: saved.normalizedRect.height * size.height)
        let screenBounds = CGRect(origin: .zero, size: size)
        let resolved = rect.intersection(screenBounds)
        return resolved.width >= 16 && resolved.height >= 16 ? resolved : nil
    }

    /// 录制控制条被用户拖到哪儿了（#201）：按显示器存归一化坐标；没拖过的屏返回 nil（走自动定位）
    func recordingControlBarPosition(displayID: CGDirectDisplayID) -> V2RecordingControlBarPlacement.Remembered? {
        guard let table = d.dictionary(forKey: Self.recordingControlBarPositionsKey),
              let values = table[String(displayID)] as? [Double], values.count == 2,
              values[0].isFinite, values[1].isFinite else {
            return nil
        }
        return V2RecordingControlBarPlacement.Remembered(x: values[0], y: values[1])
    }

    /// 记住（传 nil = 忘掉，下次回到自动定位）
    func setRecordingControlBarPosition(_ position: V2RecordingControlBarPlacement.Remembered?,
                                        displayID: CGDirectDisplayID) {
        var table = d.dictionary(forKey: Self.recordingControlBarPositionsKey) as? [String: [Double]] ?? [:]
        if let position {
            table[String(displayID)] = [position.x, position.y]
        } else {
            table.removeValue(forKey: String(displayID))
        }
        d.set(table, forKey: Self.recordingControlBarPositionsKey)
    }

    static let recordingControlBarPositionsKey = "recordingControlBarPositions"
    func setScreenshotCopyPathAfterSave(_ v: Bool) {
        objectWillChange.send()
        d.set(v, forKey: "screenshotCopyPathAfterSave")
    }

    func setOpenAIBaseURL(_ v: String) { d.set(v, forKey: "openAIBaseURL") }
    func setOpenAIModel(_ v: String) { d.set(v, forKey: "openAIModel") }
    func setAIConnectionKind(_ v: AIConnectionKind) {
        objectWillChange.send()
        d.set(v.rawValue, forKey: "aiConnectionKind")
    }
    func setMagpieBaseURL(_ v: String) {
        objectWillChange.send()
        d.set(v, forKey: "magpieBaseURL")
    }
    func setMagpieModelID(_ v: String?) {
        objectWillChange.send()
        d.set(v, forKey: "magpieModelID")
    }
    func setAISystemPrompt(_ v: String) { 
        objectWillChange.send()
        d.set(v, forKey: "aiSystemPrompt") 
    }
    func setAIUserPrompt(_ v: String) { 
        objectWillChange.send()
        d.set(v, forKey: "aiUserPrompt") 
    }
    
    /// 重置系统提示词为默认值
    func resetAISystemPrompt() {
        objectWillChange.send()
        d.removeObject(forKey: "aiSystemPrompt")
    }
    
    /// 重置用户提示词为默认值
    func resetAIUserPrompt() {
        objectWillChange.send()
        d.removeObject(forKey: "aiUserPrompt")
    }
    
    /// resetAll() 会清除的全部键。static 是为了让单测按同一份清单保存/恢复，
    /// 不必在测试里再抄一份键名
    static let resettableKeys: [String] = [
        "enableAI", "titleLimit", "summaryTrigger", "summaryLimit",
        "dedupEnabled", "maxScreenshots", "debounceSeconds", "windowLock",
        "animationsEnabled", "rememberWindowPosition", "attachmentsPath",
        "soundEnabled", "soundCopyEnabled",
        "screenshotHideOverlayWindows",
        "attachmentsDirectoryBookmark", "screenshotSaveDirectoryBookmark",
        "screenshotSaveDirectory", "openAIBaseURL", "openAIModel", "aiConnectionKind",
        "magpieBaseURL", "magpieModelID", "aiSystemPrompt", "aiUserPrompt",
        "preferredEditor", "preferredEditorBookmark", "recordingSystemAudio", "recordingMicrophone", "recordingCursorMode",
        "recordingCountdownSeconds", "recordingOpenEditorAfterStop", "lastRecordingSelection",
        PreferencesManager.recordingControlBarPositionsKey, "recordingGIFFrameRate", "recordingGIFMaxWidth",
        "clipboardHistoryEnabled", "clipboardRecordText", "clipboardRecordImage", "clipboardRecordLink",
        "clipboardRecordFile", "clipboardRecordSourceApp", "clipboardEnableOCR", "clipboardOCRChinese",
        "clipboardOCREnglish", "clipboardOCRAutoRetry", "clipboardOpenShortcut", "clipboardOpenShortcutFlags",
        "clipboardMaxEntries", "clipboardRetentionDays", "clipboardExcludedBundleIDs", "clipboardPausedUntil",
        "launcherOpenShortcut", "launcherOpenShortcutFlags",
        "stickyNoteShortcut", "stickyNoteShortcutFlags", "stickySpacePinShortcut", "stickySpacePinShortcutFlags",
        "stickyNoteDefaultColor"
    ]

    /// 重置所有设置为默认值
    func resetAll() {
        objectWillChange.send()
        for key in Self.resettableKeys {
            d.removeObject(forKey: key)
        }
    }
    
    // 搜索历史相关方法
    func stringArray(forKey key: String) -> [String]? {
        return d.stringArray(forKey: key)
    }
    
    func set(_ value: [String], forKey key: String) {
        d.set(value, forKey: key)
    }
    
    // 窗口位置相关方法
    func getWindowPosition() -> NSRect? {
        if let data = d.data(forKey: "windowPosition"),
           let rect = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSValue.self, from: data) {
            return rect.rectValue
        }
        return nil
    }
    
    func setWindowPosition(_ rect: NSRect) {
        if let data = try? NSKeyedArchiver.archivedData(withRootObject: NSValue(rect: rect), requiringSecureCoding: false) {
            d.set(data, forKey: "windowPosition")
        }
    }
    
    // 获取窗口所属屏幕的ID
    func getWindowScreenId() -> String? {
        return d.string(forKey: "windowScreenId")
    }
    
    // 保存窗口所属屏幕的ID
    func setWindowScreenId(_ screenId: String) {
        d.set(screenId, forKey: "windowScreenId")
    }
    
    // 根据屏幕ID查找对应的屏幕
    func getScreenById(_ screenId: String) -> NSScreen? {
        // 首先尝试通过屏幕的本地名称查找
        for screen in NSScreen.screens {
            if screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber == NSNumber(value: Int(screenId) ?? 0) {
                return screen
            }
        }
        
        // 如果找不到，返回主屏幕
        return NSScreen.main
    }
}
