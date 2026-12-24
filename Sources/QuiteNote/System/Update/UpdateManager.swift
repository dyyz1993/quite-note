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
    /// 手动检查进行中（按钮转圈）
    @Published private(set) var checkInProgress = false
    /// 更新包下载 / 安装进行到哪一步（顶栏按钮的圆环进度）
    @Published private(set) var downloadPhase: UpdateDownloadPhase = .idle

    /// 当前版本号（与 Info.plist 同源）
    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    /// 后台周期检查失败后的补查。手动检查失败不补查（用户在场，可以直接再点）。
    /// 节奏：失败后 10 分钟在后台补查一次，最多连试 5 次（覆盖约 50 分钟的短故障，比如代理重启 /
    /// CDN 抖动）；成功、确认无新版即清零。App 退出 Timer 自然消失。
    /// 哪些错误算失败、补不补查，见 UpdateRetryPolicy。
    private var retrySchedule = UpdateRetrySchedule()
    private let retryDelaySeconds: TimeInterval = 600
    private var manualCheckInProgress = false
    #if !APP_STORE
    private var retryTimer: Timer?
    #endif

    /// 启动静默检查（App 启动完成后调用一次；Sparkle 自身按 SUAutomaticallyUpdate/周期调度）
    func startBackgroundChecks() {
        #if !APP_STORE
        // 开发变体的 Info.plist 没有 SUFeedURL（build-app.sh --dev 不写）：不碰 Sparkle，
        // 否则它会拿不到源而空转、手动检查时弹 feed 错误（#255）
        guard Self.hasUpdateFeed(in: Bundle.main.infoDictionary) else {
            DiagnosticCenter.info("Update", "本构建没有配置更新源（SUFeedURL），在线更新不启动")
            return
        }
        DiagnosticCenter.info("Update", "后台检查已启动（周期 \(updater.updateCheckInterval)s）")
        _ = updater
        #endif
    }

    /// Info.plist 里有没有有效的更新源。纯函数，方便单测（不碰 Sparkle 单例）。
    /// 非 http(s) 或没 host 都算没配——Sparkle 对非法 feed 会直接抛错。
    nonisolated static func hasUpdateFeed(in info: [String: Any]?) -> Bool {
        guard let raw = info?["SUFeedURL"] as? String,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host != nil else { return false }
        return true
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
        // 开发变体：没有更新源，说明清楚，而不是让 Sparkle 报 feed 错误
        guard Self.hasUpdateFeed(in: Bundle.main.infoDictionary) else {
            let alert = NSAlert()
            alert.messageText = "开发版不参与在线更新"
            alert.informativeText = "当前版本 \(currentVersion)。开发版由 build-app.sh --dev 构建，在线更新会把正式版装进来，所以已关闭。"
            alert.addButton(withTitle: "确定")
            alert.runModal()
            return
        }
        manualCheckInProgress = true
        cancelRetry()
        DiagnosticCenter.info("Update", "手动检查更新（当前版本 \(currentVersion)）")
        checkInProgress = true
        updater.checkForUpdates()
        #endif
    }

    /// 12-03 / 12-04 连续漏更的修复：周期检查撞上失败窗口时，不再静默等下一个周期。
    private func cancelRetry() {
        retrySchedule.reset()
        cancelRetryTimer()
    }

    /// 每轮检查会话结束时来报一次，由它决定补不补查。
    /// Sparkle 在「没有新版本」时也走 didAbortWithError（带 SUNoUpdateError）——
    /// 1.12.0 把它当失败去重试，见 UpdateRetryPolicy
    private func finishSession(with error: (domain: String, code: Int)?, manual: Bool) {
        manualCheckInProgress = false
        switch retrySchedule.sessionEnded(with: error, startedManually: manual) {
        case .noRetry:
            cancelRetry()
        case .retry(let attempt):
            DiagnosticCenter.warning("Update", "后台检查失败，\(Int(retryDelaySeconds / 60)) 分钟后在后台补查（第 \(attempt)/\(retrySchedule.maxAttempts) 次）")
            scheduleRetryTimer()
        case .gaveUp:
            cancelRetry()
            DiagnosticCenter.warning("Update", "后台补查已连续失败 \(retrySchedule.maxAttempts) 次，放弃这一轮；等下一个检查周期")
        }
    }

    private func cancelRetryTimer() {
        #if !APP_STORE
        retryTimer?.invalidate()
        retryTimer = nil
        #endif
    }

    private func scheduleRetryTimer() {
        #if !APP_STORE
        retryTimer?.invalidate()
        // target/selector 而不是闭包：@MainActor 类里的 Timer 闭包会把 self 推成
        // NSObject（actor 隔离检查），target/selector 走主 runloop 天然在主线程
        retryTimer = Timer.scheduledTimer(timeInterval: retryDelaySeconds, target: self,
                                          selector: #selector(retryTick), userInfo: nil, repeats: false)
        #endif
    }

    #if !APP_STORE
    /// Timer 的补查触发点（主 runloop 回调）。必须走后台入口：checkForUpdates() 是
    /// 用户主动检查的入口，会弹「正在检查更新」和结果窗口——1.12.0 每 10 分钟弹一次就是这么来的
    @objc private func retryTick() {
        retryTimer = nil
        guard updater.automaticallyChecksForUpdates else { return }   // 用户中途关了自动检查
        DiagnosticCenter.info("Update", "后台补查第 \(retrySchedule.attempts) 次")
        updater.checkForUpdatesInBackground()
    }
    #endif

    fileprivate func updaterDidFindUpdate(_ version: String?) {
        availableVersion = version
        updateAvailable = version != nil
        checkInProgress = false
    }

    fileprivate func updaterDidFinishCheck() {
        checkInProgress = false
    }
}

extension UpdateManager: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        DiagnosticCenter.info("Update", "发现新版本 \(item.displayVersionString)")
        finishSession(with: nil, manual: manualCheckInProgress)
        updaterDidFindUpdate(item.displayVersionString.isEmpty ? item.versionString : item.displayVersionString)
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        DiagnosticCenter.info("Update", "已是最新（\(currentVersion)）")
        finishSession(with: nil, manual: manualCheckInProgress)
        updaterDidFindUpdate(nil)
    }

    /// 每轮检查会话结束时都走这里，包括「没有新版本」（带 SUNoUpdateError）——
    /// 后者不是失败，不能拿去补查（1.12.0 的每 10 分钟弹窗就是这么来的）
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let ns = error as NSError
        if !UpdateRetryPolicy.isNoUpdate(domain: ns.domain, code: ns.code) {
            DiagnosticCenter.warning("Update", "检查中止: \(error.localizedDescription)")
        }
        finishSession(with: (ns.domain, ns.code), manual: manualCheckInProgress)
        updaterDidFinishCheck()
    }
}
