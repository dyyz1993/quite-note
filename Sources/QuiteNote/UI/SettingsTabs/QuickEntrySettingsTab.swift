import SwiftUI
import AppKit

/// 设置 → 快捷入口（当前版本 + 入口清单 + 可复制的 URL 例子 + URL scheme 写入开关）
///
/// 本 Tab 的偏好即时写入，footer 不放保存按钮。卡片用共享的 `SettingsSectionCard`，
/// 文案一律 `L("quickentry.*", fallback:)` 并补两份 Localizable.strings。
/// 入口清单里三个入口都是实的：URL scheme、快捷指令动作（App Intents）、系统服务菜单。
struct QuickEntrySettingsTab: View {
    @ObservedObject private var prefs = PreferencesManager.shared
    /// 刚复制的那条例目（显示对勾，稍后复原）
    @State private var copiedKey: String?
    /// 服务菜单在系统设置里勾没勾（系统默认不勾）：回到本 App 时重新读
    @State private var servicesStatus: ServicesMenuStatus.State = .unknown

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            editionSection
            entriesSection
            examplesSection
            servicesSection
            writeToggleSection
        }
        .onAppear(perform: refreshServicesStatus)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshServicesStatus()
        }
    }

    private func refreshServicesStatus() {
        servicesStatus = ServicesMenuStatus.current()
    }

    // MARK: - 当前版本

    private var editionSection: some View {
        SettingsSectionCard(title: L("quickentry.edition.title", fallback: "当前版本"), icon: .box) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(AppEdition.capabilities.displayName)
                        .font(.themeBody.weight(.semibold))
                        .foregroundColor(.themeTextPrimary)
                    if isDevelopmentVariant {
                        Text(L("quickentry.edition.dev", fallback: "开发变体"))
                            .font(.themeCaptionSmall)
                            .foregroundColor(.themeYellow500)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.themeYellow500.opacity(0.12))
                            .cornerRadius(4)
                    }
                }
                Text(L("quickentry.edition.note", fallback: "App Store 版和官网版是同一个 App、同一个标识，不能同时安装；换版后数据不互通，请在「记录」里导出再导入。"))
                    .font(.themeCaption)
                    .foregroundColor(.themeTextTertiary)
            }
        }
    }

    private var isDevelopmentVariant: Bool {
        Bundle.main.bundleIdentifier == "com.quitenote.app.dev"
    }

    // MARK: - 入口清单

    /// `available` = 现在就能用；`needsSetup` = 入口是实的，但系统里还差用户一步（去系统设置勾一次）。
    /// 两个都不是 = 还没上线（「即将到来」）。
    private struct Entry: Identifiable {
        let id: String
        let icon: IconName
        let title: String
        let detail: String
        let available: Bool
        var needsSetup = false
    }

    private var entries: [Entry] {
        // 服务菜单跟着系统设置里的勾选状态走（和下面那张卡片同源），不写死「可用」
        let servicesBadge = ServicesMenuStatus.badge(for: servicesStatus)
        return [
            Entry(id: "url-scheme", icon: .link,
                  title: L("quickentry.entry.url.title", fallback: "URL scheme"),
                  detail: L("quickentry.entry.url.detail", fallback: "其它 App、脚本、快捷指令的「打开 URL」都能用 quitenote:// 把文字和链接存进来，也能触发截图、搜索、显示主面板。只能往里加，不能删除或导出。"),
                  available: true),
            Entry(id: "shortcuts", icon: .zap,
                  title: L("quickentry.entry.shortcuts.title", fallback: "快捷指令"),
                  detail: L("quickentry.entry.shortcuts.detail", fallback: "「快捷指令」App 里直接有「存入闪记」「搜索闪记」「开始截图」三个动作，拖进快捷指令就能用。"),
                  available: true),
            Entry(id: "services", icon: .textCursorInput,
                  title: L("quickentry.entry.services.title", fallback: "服务菜单"),
                  detail: L("quickentry.entry.services.detail", fallback: "任何 App 里选中文字 → 右键 → 服务 → 存入 Quite Note。第一次要先在系统设置里勾选一次，见下方。"),
                  available: servicesBadge == .available,
                  needsSetup: servicesBadge == .needsSetup),
        ]
    }

    private var entriesSection: some View {
        SettingsSectionCard(title: L("quickentry.entries.title", fallback: "入口清单"), icon: .inbox) {
            let on = L("quickentry.entry.state.on", fallback: "可用")
            let needsSetup = L("quickentry.entry.state.needsSetup", fallback: "待勾选")
            let soon = L("quickentry.entry.state.soon", fallback: "即将到来")
            VStack(alignment: .leading, spacing: 12) {
                ForEach(entries) { entry in
                    // 实拍（2026-12-06 xyz-mac）：没勾的时候这里写着绿色「可用」，下面卡片写着黄色「还没勾选」
                    let shipped = entry.available || entry.needsSetup
                    let badge = entry.available ? on : (entry.needsSetup ? needsSetup : soon)
                    let badgeColor = entry.available ? Color.themeStatusSuccess
                        : (entry.needsSetup ? Color.themeYellow500 : Color.themeTextTertiary)
                    HStack(alignment: .top, spacing: 10) {
                        LucideView(name: entry.icon, size: 14,
                                   color: shipped ? .themeBlue400 : .themeTextTertiary)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(entry.title)
                                    .font(.themeBody.weight(.medium))
                                    .foregroundColor(shipped ? .themeTextPrimary : .themeTextSecondary)
                                Text(badge)
                                    .font(.themeCaptionSmall)
                                    .foregroundColor(badgeColor)
                            }
                            Text(entry.detail)
                                .font(.themeCaption)
                                .foregroundColor(.themeTextTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    // MARK: - 服务菜单（系统默认不勾选，要用户勾一次）

    private var servicesSection: some View {
        SettingsSectionCard(title: L("quickentry.services.title", fallback: "服务菜单要勾选一次"), icon: .textCursorInput) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("quickentry.services.note", fallback: "系统默认不勾选新 App 提供的服务。勾一次以后，任何 App 里选中文字 → 右键 → 服务 → 存入 Quite Note 就能用了。"))
                    .font(.themeCaption)
                    .foregroundColor(.themeTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L("quickentry.services.steps", fallback: "系统设置 → 键盘 → 键盘快捷键… → 服务 → 文本 → 勾选「存入 Quite Note」"))
                    .font(.themeCaption)
                    .foregroundColor(.themeTextTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    servicesStatusLabel
                    Spacer(minLength: 0)
                    openSettingsButton
                }
                if servicesStatus == .disabled {
                    Text(L("quickentry.services.after", fallback: "勾完回到这里会自动重新检测。列表里找不到这一项时，在「终端」里执行 /System/Library/CoreServices/pbs -flush 后再看。"))
                        .font(.themeCaptionSmall)
                        .foregroundColor(.themeTextTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var servicesStatusLabel: some View {
        switch servicesStatus {
        case .enabled:
            statusTag(L("quickentry.services.state.enabled", fallback: "已启用"), color: .themeStatusSuccess)
        case .partial:
            statusTag(L("quickentry.services.state.partial", fallback: "只勾了一处，另一个菜单里看不到"), color: .themeYellow500)
        case .disabled:
            statusTag(L("quickentry.services.state.disabled", fallback: "还没勾选"), color: .themeYellow500)
        case .unknown:
            EmptyView()
        }
    }

    private func statusTag(_ text: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.themeCaptionSmall)
                .foregroundColor(color)
        }
    }

    private var openSettingsButton: some View {
        Button {
            ServicesMenuStatus.openSettings()
        } label: {
            HStack(spacing: 4) {
                LucideView(name: .arrowUpRight, size: 11, color: .themeBlue400)
                Text(L("quickentry.services.open", fallback: "打开系统设置"))
            }
            .font(.themeCaptionSmall)
            .foregroundColor(.themeBlue400)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.themeBlue500.opacity(0.1))
            .cornerRadius(6)
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }

    // MARK: - 可复制的 URL 例子

    private var examplesSection: some View {
        SettingsSectionCard(title: L("quickentry.examples.title", fallback: "可复制的地址"), icon: .copy) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(QuickEntryCommand.examples, id: \.label) { example in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L(example.label, fallback: example.url))
                                .font(.themeCaptionSmall)
                                .foregroundColor(.themeTextTertiary)
                            Text(example.url)
                                .font(.themeCaption.monospaced())
                                .foregroundColor(.themeTextSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        Spacer(minLength: 0)
                        copyButton(label: example.label, url: example.url)
                    }
                }
                Text(L("quickentry.examples.note", fallback: "地址里的文字要百分号转义；保存后可以用 x-success 参数指定回跳地址。"))
                    .font(.themeCaption)
                    .foregroundColor(.themeTextTertiary)
            }
        }
    }

    private func copyButton(label: String, url: String) -> some View {
        let copied = copiedKey == label
        return Button {
            copy(url, label: label)
        } label: {
            HStack(spacing: 4) {
                LucideView(name: copied ? .check : .copy, size: 11,
                           color: copied ? .themeStatusSuccess : .themeBlue400)
                Text(copied
                     ? L("quickentry.examples.copied", fallback: "已复制")
                     : L("quickentry.examples.copy", fallback: "复制"))
            }
            .font(.themeCaptionSmall)
            .foregroundColor(copied ? .themeStatusSuccess : .themeBlue400)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.themeBlue500.opacity(copied ? 0.04 : 0.1))
            .cornerRadius(6)
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }

    private func copy(_ url: String, label: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url, forType: .string)
        DiagnosticCenter.info("QuickEntry", "复制了 URL 例子（\(label)）")
        // 反馈直接画在按钮上（对勾 + 「已复制」），1.5 秒后复原
        copiedKey = label
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedKey == label { copiedKey = nil }
        }
    }

    // MARK: - 写入开关

    private var writeToggleSection: some View {
        SettingsSectionCard(title: L("quickentry.write.title", fallback: "写入权限"), icon: .shield) {
            VStack(alignment: .leading, spacing: 12) {
                ToggleRow(title: L("quickentry.write.toggle", fallback: "允许其它 App 通过 URL scheme 写入"),
                          subtitle: L("quickentry.write.toggle.detail", fallback: "关着时，外部发来的保存请求会被忽略，其余动作不受影响"),
                          isOn: Binding(get: { prefs.allowExternalURLEntry },
                                        set: { prefs.setAllowExternalURLEntry($0) }))
                Text(String(
                    format: L("quickentry.write.note", fallback: "任何 App 和网页都能触发这个地址（浏览器会先问要不要打开）。为防滥用：只能新增、不能删除或导出；单次最多 %ld 字符；相同内容自动去重。"),
                    QuickEntryCommand.maxTextLength))
                    .font(.themeCaption)
                    .foregroundColor(.themeTextTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// footer 左侧的状态摘要（SettingsOverlayView 调用）
    static func footerStatusLines() -> [String] {
        let enabled = PreferencesManager.shared.allowExternalURLEntry
        let on = L("quickentry.entry.state.on", fallback: "可用")
        return [
            // 实拍（2026-12-05 xyz-mac）：原先拼出来是「URL scheme: URL scheme」，标签后面跟的是自己的名字
            "URL scheme：" + on,
            // 服务菜单不在这里报状态：它随系统设置里的勾选变，footer 是渲染时的一行静态摘要，
            // 刷新不到就会和入口清单、卡片对不上（2026-12-06 实拍）。它的状态在那两处看。
            L("quickentry.entry.shortcuts.title", fallback: "快捷指令") + "：" + on,
            (enabled
                ? L("quickentry.footer.write.on", fallback: "URL scheme 写入：已允许")
                : L("quickentry.footer.write.off", fallback: "URL scheme 写入：已禁止")),
        ]
    }
}
