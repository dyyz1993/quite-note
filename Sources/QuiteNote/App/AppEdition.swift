import Foundation

/// 双版本能力表：App Store 版（商店版）与官网版（Developer ID + 公证）的**唯一**差异声明处。
///
/// 规矩（2026-12-05 立，设计稿 `docs/plans/2026-12-05-quick-entry-and-plugin-editions-design.md` 第 5 节）：
/// - 全仓只允许本文件新增 `#if APP_STORE`。功能代码想知道「商店版有没有某能力」，一律问
///   `AppEdition.current.capabilities`，不要在业务代码里再写编译开关——新写的一处会被
///   `tools/validate_edition_guards.py` 拦下（PR 的 CI 里跑）。
/// - 现有的 `#if APP_STORE`（启动器 / 在线更新 / 全局 ⌘V 监听，共 11 个文件）不一次性重构：
///   改到哪迁到哪，迁一处就从校验脚本的白名单里删一行。
/// - 两版保持同一个 bundle ID（`com.quitenote.app`），不能共存；换版看到的是空库。
enum AppEdition {
    /// App Store 版：沙盒、不能下载或安装额外代码（审核指南 2.4.5(iv)）、更新走 App Store
    case appStore
    /// 官网版：Developer ID 签名 + 公证、Sparkle 在线更新，可以有插件与按需运行时
    case direct

    /// 当前进程编译的是哪一版。`-D APP_STORE` 由 `./build-app.sh --app-store` 注入。
    static let current: AppEdition = {
        #if APP_STORE
        return .appStore
        #else
        return .direct
        #endif
    }()

    /// 当前版本的能力（功能代码只问这里）
    static var capabilities: EditionCapabilities { current.capabilities }
}

/// 一版 App 的能力清单。字段只增不改义；要加新差异，先在这里加字段、补两套预设、补 `AppEditionTests`。
struct EditionCapabilities: Equatable {
    /// 在线更新走哪里
    enum UpdateChannel: Equatable {
        /// 商店版：App Store 自己更新，包里不能带 Sparkle
        case appStore
        /// 官网版：Sparkle（appcast）
        case sparkle
    }

    /// 是否支持外部插件（第二步落地；商店版受审核指南 2.4.5(iv) 限制永远 false）
    let supportsExternalPlugins: Bool
    /// 是否允许按需下载运行时（Bun / npm 插件；商店版同上永远 false）
    let canDownloadRuntime: Bool
    /// 更新方式
    let updateChannel: UpdateChannel
    /// 对外显示名（设置页、反馈来源等；不叫「开源版」——许可证禁转售）
    let displayName: String

    /// 官网版预设
    static let direct = EditionCapabilities(
        supportsExternalPlugins: false,   // 第二步（插件）落地时改 true
        canDownloadRuntime: false,       // 第三步（按需 Bun）落地时改 true
        updateChannel: .sparkle,
        displayName: "官网版"
    )

    /// App Store 版预设
    static let appStore = EditionCapabilities(
        supportsExternalPlugins: false,
        canDownloadRuntime: false,
        updateChannel: .appStore,
        displayName: "App Store 版"
    )
}

extension AppEdition {
    /// 这一版对应的能力预设
    var capabilities: EditionCapabilities {
        switch self {
        case .appStore: return .appStore
        case .direct: return .direct
        }
    }
}
