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

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            editionSection
            entriesSection
            examplesSection
            servicesRefreshSection
            writeToggleSection
        }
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

    private struct Entry: Identifiable {
        let id: String
        let icon: IconName
        let title: String
        let detail: String
        let available: Bool
    }

    private var entries: [Entry] {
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
                  detail: L("quickentry.entry.services.detail", fallback: "任何 App 里选中文字 → 右键 → 服务 → 存入 Quite Note。"),
                  available: true),
        ]
    }

    private var entriesSection: some View {
        SettingsSectionCard(title: L("quickentry.entries.title", fallback: "入口清单"), icon: .inbox) {
            let on = L("quickentry.entry.state.on", fallback: "可用")
            let soon = L("quickentry.entry.state.soon", fallback: "即将到来")
            VStack(alignment: .leading, spacing: 12) {
                ForEach(entries) { entry in
                    HStack(alignment: .top, spacing: 10) {
                        LucideView(name: entry.icon, size: 14,
                                   color: entry.available ? .themeBlue400 : .themeTextTertiary)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(entry.title)
                                    .font(.themeBody.weight(.medium))
                                    .foregroundColor(entry.available ? .themeTextPrimary : .themeTextSecondary)
                                Text(entry.available ? on : soon)
                                    .font(.themeCaptionSmall)
                                    .foregroundColor(entry.available ? .themeStatusSuccess : .themeTextTertiary)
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

    // MARK: - 服务菜单刷新说明

    private var servicesRefreshSection: some View {
        SettingsSectionCard(title: L("quickentry.services.refresh.title", fallback: "服务菜单没出现时"), icon: .refreshCw) {
            Text(String(
                format: L("quickentry.services.refresh.note", fallback: "新装 Quite Note 或服务改名后，系统的服务列表要刷新一次才会出现「存入 Quite Note」：在「终端」里执行 %@，或者注销后重新登录。之后在 任何 App → 服务菜单 → 服务设置… 里确认它已勾选。"),
                       "/System/Library/CoreServices/pbs -flush"))
                .font(.themeCaption)
                .foregroundColor(.themeTextTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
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
            L("quickentry.entry.shortcuts.title", fallback: "快捷指令") + " / "
                + L("quickentry.entry.services.title", fallback: "服务菜单") + "：" + on,
            (enabled
                ? L("quickentry.footer.write.on", fallback: "URL scheme 写入：已允许")
                : L("quickentry.footer.write.off", fallback: "URL scheme 写入：已禁止")),
        ]
    }
}
