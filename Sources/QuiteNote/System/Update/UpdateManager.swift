import AppKit
import Foundation
import Sparkle
import Combine

/// 应用在线更新管理器（Sparkle 封装，单例）。
///
/// 三个消费方：状态栏菜单「检查更新…」、设置页「检查更新」按钮、
/// 主面板顶栏的蓝色更新按钮（有新版本时才出现；下载/安装中变成圆环进度 + 百分比）。
/// 更新清单 = https://dyyz1993.github.io/quite-note/appcast.xml（CI 发版时自动刷新）。
@MainActor
final class UpdateManager: NSObject, ObservableObject {
    static let shared = UpdateManager()

    /// Sparkle 核心驱动。懒创建：测试进程/单元测试上下文不触碰 updater。
    #if !APP_STORE
    private lazy var updater: SPUUpdater = {
        // 弹窗仍然是 Sparkle 的标准界面；外面这层转发壳只把下载进度抄送一份给顶栏按钮
        let driver = UpdateProgressUserDriver(hostBundle: Bundle.main, delegate: nil) { [weak self] phase in
            self?.downloadPhase = phase
        } onFoundPassively: { [weak self] item in
            self?.handlePassivelyFoundUpdate(item)
        }
        let updater = SPUUpdater(hostBundle: Bundle.main, applicationBundle: Bundle.main, userDriver: driver, delegate: self)
        do {
            try updater.start()
            DiagnosticCenter.info("Update", "Sparkle 启动：feed=\(updater.feedURL?.absoluteString ?? "nil")，自动检查=\(updater.automaticallyChecksForUpdates ? 1 : 0)，周期=\(updater.updateCheckInterval)s")
        } catch {
            DiagnosticCenter.error("Update", "Sparkle 启动失败: \(error.localizedDescription)")
        }
        return updater
    }()
    #endif

    /// 是否检测到新版本（驱动主面板顶栏更新按钮的显隐）
    @Published private(set) var updateAvailable = false
    /// 待安装的新版本号（如 "1.5.0"，无则 nil）
    @Published private(set) var availableVersion: String?
    /// 新版的变更说明（来自 appcast 条目内嵌的 changelog 文本，供顶栏悬停卡显示）
    @Published private(set) var availableReleaseNotes: String?
    /// 手动检查进行中（按钮转圈）
    @Published private(set) var checkInProgress = false
    /// 更新包下载 / 安装进行到哪一步（顶栏按钮的圆环进度）
    @Published private(set) var downloadPhase: UpdateDownloadPhase = .idle

    /// 当前版本号（与 Info.plist 同源）
    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    /// 后台周期检查失败后的自动重试。手动检查失败不进重试循环（用户在场，可以直接再点）。
    /// 节奏：失败后 10 分钟重试，最多连试 5 次（覆盖约 50 分钟的短故障，比如代理重启 /
    /// CDN 抖动）；成功或确认无新版即清零。App 退出 Timer 自然消失。
    private var retryTimer: Timer?
    private var retryCount = 0
    private var manualCheckInProgress = false
    private let retryDelaySeconds: TimeInterval = 600
    private let maxRetries = 5

    /// 启动静默检查（App 启动完成后调用一次；Sparkle 自身按 SUAutomaticallyUpdate/周期调度）
    func startBackgroundChecks() {
        #if !APP_STORE
        DiagnosticCenter.info("Update", "后台检查已启动（周期 \(updater.updateCheckInterval)s）")
        _ = updater
        #endif
    }

    /// 手动检查更新（菜单/设置页/顶栏按钮）。无新版时 Sparkle 弹「已是最新」提示。
    /// App Store 沙盒版：Sparkle 不可用，直接弹「已是最新」不触发检查。
    func checkForUpdates() {
        #if APP_STORE
        let alert = NSAlert()
        alert.messageText = "已是最新版本"
        alert.informativeText = "当前版本 \(currentVersion)（App Store 版更新请前往 App Store）"
        alert.addButton(withTitle: "确定")
        alert.runModal()
        #else
        manualCheckInProgress = true
        cancelRetry()
        DiagnosticCenter.info("Update", "手动检查更新（当前版本 \(currentVersion)）")
        checkInProgress = true
        updater.checkForUpdates()
        #endif
    }

    /// 12-03 / 12-04 连续漏更的修复：周期检查撞上失败窗口时，不再静默等下一个周期。
    private func cancelRetry() {
        retryTimer?.invalidate()
        retryTimer = nil
        retryCount = 0
    }

    private func scheduleRetryIfNeeded(after reason: String) {
        #if !APP_STORE
        guard !manualCheckInProgress else { return }   // 手动检查失败：用户在场，直接再点
        guard retryCount < maxRetries else {
            DiagnosticCenter.warning("Update", "自动重试已连续失败 \(maxRetries) 次，放弃本轮；等下一个检查周期")
            return
        }
        retryCount += 1
        DiagnosticCenter.warning("Update", "检查失败（\(reason)），\(Int(retryDelaySeconds / 60)) 分钟后自动重试（第 \(retryCount)/\(maxRetries) 次）")
        retryTimer?.invalidate()
        // target/selector 而不是闭包：@MainActor 类里的 Timer 闭包会把 self 推成
        // NSObject（actor 隔离检查），target/selector 走主 runloop 天然在主线程
        retryTimer = Timer.scheduledTimer(timeInterval: retryDelaySeconds, target: self,
                                          selector: #selector(retryTick), userInfo: nil, repeats: false)
        #endif
        // App Store 版没有 Sparkle（updater 都不存在），重试机制整体不编译
    }

    #if !APP_STORE
    /// Timer 的重试触发点（主 runloop 回调）
    @objc private func retryTick() {
        DiagnosticCenter.info("Update", "自动重试第 \(retryCount) 次")
        updater.checkForUpdates()
    }
    #endif

    fileprivate func updaterDidFindUpdate(_ version: String?) {
        availableVersion = version
        updateAvailable = version != nil
        checkInProgress = false
    }

    /// 后台发现新版且不弹窗时，把 changelog 文本留下（顶栏悬停卡用）
    fileprivate func handlePassivelyFoundUpdate(_ item: SUAppcastItem) {
        availableReleaseNotes = item.itemDescription
    }

    fileprivate func updaterDidFinishCheck() {
        checkInProgress = false
    }
}

extension UpdateManager: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        DiagnosticCenter.info("Update", "发现新版本 \(item.displayVersionString)")
        availableReleaseNotes = item.itemDescription
        cancelRetry()
        manualCheckInProgress = false
        updaterDidFindUpdate(item.displayVersionString.isEmpty ? item.versionString : item.displayVersionString)
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        DiagnosticCenter.info("Update", "已是最新（\(currentVersion)）")
        cancelRetry()
        manualCheckInProgress = false
        updaterDidFindUpdate(nil)
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        DiagnosticCenter.warning("Update", "检查中止: \(error.localizedDescription)")
        // 手动标记在这里清：手动失败不触发重试（用户在场），但不能一直挂着——
        // 否则之后的周期检查失败会被误判成手动而静默不重试
        manualCheckInProgress = false
        scheduleRetryIfNeeded(after: error.localizedDescription)
        updaterDidFinishCheck()
    }

    func updater(_ updater: SPUUpdater, failedToAppcastWithError error: Error) {
        DiagnosticCenter.warning("Update", "appcast 拉取失败: \(error.localizedDescription)")
        scheduleRetryIfNeeded(after: "appcast: \(error.localizedDescription)")
    }
}
