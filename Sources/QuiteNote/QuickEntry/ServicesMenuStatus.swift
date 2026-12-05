import AppKit
import Foundation

/// 系统「服务」菜单里「存入 Quite Note」这一项的启用状态（只读）。
///
/// 系统默认不勾选新 App 提供的服务：装完以后它在「系统设置 → 键盘 → 键盘快捷键… → 服务 → 文本」里是未勾选的，
/// 各 App 的「服务」菜单里也就看不到它；勾一次以后沙盒 / 非沙盒的宿主里都能用
/// （2026-12-06 测试机 macOS 13.7.8 实测：文本编辑右键 → 服务 → 存入 Quite Note，记录入库）。
/// 勾选状态记在系统服务管理器（pbs）的偏好里，这里只读它来给设置页显示「已启用 / 还没勾选」。
///
/// 不替用户写这份偏好：直接写和系统设置里点一下不等价（实测写进去的不生效，系统设置里仍是未勾选），
/// 也没有能直接开到「服务」列表的地址（`?Services` / `?shortcuts` 都试过）。所以设置页只负责把
/// 「键盘」面板打开，勾选这一下留给用户。
enum ServicesMenuStatus {
    enum State: Equatable {
        /// 右键菜单和「服务」菜单里都勾着
        case enabled
        /// 两处只勾了一处：另一个菜单里看不到
        case partial
        /// 没勾（系统默认）
        case disabled
        /// 读不到这份偏好（比如读别人偏好的路径不通）——设置页不显示状态，只留步骤
        case unknown
    }

    static let preferenceDomain = "pbs"
    static let statusKey = "NSServicesStatus"
    static let menuTitle = "存入 Quite Note"
    static let message = "saveSelectionToQuiteNote"
    /// 系统设置的「键盘」面板（macOS 13 起都是这个标识；「服务」列表在它里面的「键盘快捷键…」里）
    static let settingsPaneURL = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!

    /// 系统设置写出来的键是 `<bundle id> - <菜单名> - <NSMessage>`
    static func entryKey(bundleID: String) -> String {
        "\(bundleID) - \(menuTitle) - \(message)"
    }

    /// `suite` 是偏好域名（系统设置写在 pbs；单测传临时域）。整份偏好都读不到才算 `.unknown`：读得到但没有这一项，
    /// 就是系统默认的「没勾」。
    static func read(suite: String = preferenceDomain, bundleID: String) -> State {
        guard let defaults = UserDefaults(suiteName: suite),
              let domain = defaults.persistentDomain(forName: suite) else { return .unknown }
        // 「没有」= 系统默认没勾（.disabled）；「有但看不懂」= 不猜（.unknown）
        guard let rawStatus = domain[statusKey] else { return .disabled }
        guard let status = rawStatus as? [String: Any] else { return .unknown }
        guard let rawEntry = status[entryKey(bundleID: bundleID)] else { return .disabled }
        guard let entry = rawEntry as? [String: Any] else { return .unknown }
        guard let contextMenu = entry["enabled_context_menu"] as? Bool,
              let servicesMenu = entry["enabled_services_menu"] as? Bool else { return .unknown }
        if contextMenu && servicesMenu { return .enabled }
        if contextMenu || servicesMenu { return .partial }
        return .disabled
    }

    static func current(bundleID: String = Bundle.main.bundleIdentifier ?? "") -> State {
        read(bundleID: bundleID)
    }

    /// 入口清单里这一项旁边的小标签：勾上了是「可用」；没勾或只勾一处是「待勾选」；读不到偏好时按「可用」
    /// （不谎称用户没勾；卡片里本来就不显示读不到的状态）。
    enum Badge: Equatable {
        case available
        case needsSetup
    }

    static func badge(for state: State) -> Badge {
        switch state {
        case .enabled, .unknown: return .available
        case .disabled, .partial: return .needsSetup
        }
    }

    /// 打开系统设置的「键盘」面板。打不开（系统不认这个地址）就退到只把系统设置打开。
    @discardableResult
    static func openSettings() -> Bool {
        if NSWorkspace.shared.open(settingsPaneURL) {
            DiagnosticCenter.info("QuickEntry", "打开了系统设置的「键盘」面板（去勾服务菜单）")
            return true
        }
        let opened = NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
        DiagnosticCenter.info("QuickEntry", opened ? "打开了系统设置（去勾服务菜单）" : "系统设置没打开")
        return opened
    }
}
