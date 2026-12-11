import AppKit
import Foundation

/// 截图、录屏和快剪成片共用的用户可见导出目录。
///
/// App Sandbox 中 `.downloadsDirectory` 会解析到容器目录，不能把它伪装成用户的
/// 「下载」文件夹。沙盒构建的所有对外导出必须来自用户通过系统目录选择器明确授权的目录；
/// 非沙盒构建没选过目录时默认落到真正的「下载」文件夹（`resolveForAutomaticExport`，#198）。
enum UserExportDirectory {
    static let bookmarkKey = "screenshotSaveDirectoryBookmark"

    enum ResolutionError: LocalizedError, Equatable {
        case noDirectorySelected
        case authorizationUnavailable

        var errorDescription: String? {
            switch self {
            case .noDirectorySelected:
                return "请先选择导出目录"
            case .authorizationUnavailable:
                return "导出目录的访问授权已失效，请重新选择目录"
            }
        }
    }

    /// 仅返回已由用户选择并且当前仍可访问的目录；绝不退回到应用沙盒目录。
    static func configuredDirectory() -> Result<URL, ResolutionError> {
        let preferences = PreferencesManager.shared
        guard !preferences.screenshotSaveDirectory.isEmpty else {
            return .failure(.noDirectorySelected)
        }

        guard SecurityScopedBookmarkStore.shared.hasBookmark(forKey: bookmarkKey),
              let url = SecurityScopedBookmarkStore.shared.resolve(forKey: bookmarkKey) else {
            return .failure(.authorizationUnavailable)
        }
        return .success(url)
    }

    /// 获取目录；首次导出或原授权失效时，明确要求用户选择一个目录。
    /// 调用方必须来自用户触发的保存/导出操作。
    static func resolveForUserInitiatedExport() -> Result<URL, ResolutionError> {
        switch configuredDirectory() {
        case .success(let url):
            return .success(url)
        case .failure(let reason):
            return requestDirectory(replacing: reason)
        }
    }

    /// 获取目录；自动导出用（录完、截完就落盘，不是用户点了「导出」）。
    ///
    /// 已选的目录 → 非沙盒构建的「下载」文件夹 → 都没有才弹面板问一次（#198）。
    /// 给事件回调里的调用方用（截图保存）；主线程并发任务里的调用方用 `resolveForAutomaticExportInTask`。
    static func resolveForAutomaticExport() -> Result<URL, ResolutionError> {
        if let resolved = automaticDirectoryWithoutAsking() { return resolved }
        return resolveForUserInitiatedExport()
    }

    /// 同上，给主线程上的并发任务用（录屏收尾、快剪辑辑导出）。在任务里直接 `runModal()`，嵌套的模态循环
    /// 排不进主队列：看门狗会把它记成卡死（#196），任务里排到主队列的活也跟着停摆。
    /// 所以要弹面板时先跳到主 run loop 的回调里再弹（2026-12-10 在 macOS 13 上实测：这样心跳照常）。
    static func resolveForAutomaticExportInTask() async -> Result<URL, ResolutionError> {
        if let resolved = automaticDirectoryWithoutAsking() { return resolved }
        return await resolveForUserInitiatedExportInTask()
    }

    /// 明确要求用户选一个目录的并发版（原因同上）
    static func resolveForUserInitiatedExportInTask() async -> Result<URL, ResolutionError> {
        await withCheckedContinuation { continuation in
            let resolve = { continuation.resume(returning: resolveForUserInitiatedExport()) }
            if Thread.isMainThread {
                RunLoop.main.perform(resolve)
            } else {
                DispatchQueue.main.async { RunLoop.main.perform(resolve) }
            }
        }
    }

    /// 不弹面板就能定的目录；要问用户时返回 nil。默认目录只在这里当场解析，不写进偏好——
    /// 设置页照旧显示「未选择」，用户想改随时去改。来源决策在 `ExportDirectoryPolicy.automaticSource`。
    private static func automaticDirectoryWithoutAsking() -> Result<URL, ResolutionError>? {
        let hasSelectedDirectory = !PreferencesManager.shared.screenshotSaveDirectory.isEmpty
        let bookmark = SecurityScopedBookmarkStore.shared.resolve(forKey: bookmarkKey)
        switch ExportDirectoryPolicy.automaticSource(
            hasSelectedDirectory: hasSelectedDirectory,
            authorizationValid: bookmark != nil,
            isSandboxed: ExportDirectoryPolicy.isSandboxed) {
        case .configured:
            return bookmark.map(Result.success)
        case .defaultDownloads:
            return downloadsDirectoryIfUsable().map(Result.success)
        case .askUser:
            return nil
        }
    }

    /// 非沙盒构建里 `urls(for: .downloadsDirectory)` 就是用户的「下载」；目录不存在就建，建不出来返回 nil
    private static func downloadsDirectoryIfUsable() -> URL? {
        guard !ExportDirectoryPolicy.isSandboxed,
              let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
            return downloads
        } catch {
            DiagnosticCenter.warning("Save", "默认导出目录不可用：\(error.localizedDescription)")
            return nil
        }
    }

    private static func requestDirectory(replacing reason: ResolutionError) -> Result<URL, ResolutionError> {
        // NSOpenPanel 只能在主线程显示。后台调用直接失败，避免阻塞或悄悄写入容器。
        guard Thread.isMainThread else {
            DiagnosticCenter.warning("Save", "导出目录未在主线程请求，已取消导出")
            return .failure(reason)
        }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择此文件夹"
        panel.message = reason == .authorizationUnavailable
            ? "导出目录授权已失效。请重新选择截图、录屏和快剪的保存目录（后续导出将始终保存到这里）。"
            : "请选择截图、录屏和快剪导出的保存目录（后续导出将始终保存到这里）。"

        guard panel.runModal() == .OK, let url = panel.url,
              PreferencesManager.shared.setScreenshotSaveDirectory(url) else {
            return .failure(reason)
        }
        return configuredDirectory()
    }
}
