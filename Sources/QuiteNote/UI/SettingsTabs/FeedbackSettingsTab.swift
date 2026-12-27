import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// ⌘V 归属通知：KeyboardShortcutManager 在反馈表单可见且焦点不在文本框时发出，
/// 表单收到后把剪贴板图片加为附件（绕开主菜单 keyEquivalent 吞键问题）
extension Notification.Name {
    static let feedbackPasteShortcut = Notification.Name("qn.feedbackPasteShortcut")
}

/// 设置 → 反馈：类型 + 描述 + 截图附件（⌘V / 拖拽）+ 联系方式。
/// 主操作「发送反馈」在 footer（SettingsOverlayView footerView），不在内容区；
/// 断网降级邮件按钮在失败提示块内。
struct FeedbackSettingsTab: View {
    @ObservedObject var model: FeedbackFormModel
    @State private var dropTargeted = false

    /// 反馈表单是否可见（供 KeyboardShortcutManager 判断 ⌘V 归属：
    /// 可见时放行给表单粘贴截图附件，不再触发"全局粘贴"收走剪贴板）
    static var isFeedbackFormVisible = false

    private let env = FeedbackEnvironment.collect()

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            contentSection
            attachmentSection
            envSection
            resultSection
        }
        .onAppear { FeedbackSettingsTab.isFeedbackFormVisible = true }
        .onDisappear { FeedbackSettingsTab.isFeedbackFormVisible = false }
        .onReceive(NotificationCenter.default.publisher(for: .feedbackPasteShortcut)) { _ in
            model.pasteFromClipboard()
        }
        .onDrop(of: [UTType.image], isTargeted: $dropTargeted) { providers in
            handleDrop(providers)
        }
    }

    // MARK: - 反馈内容

    private var contentSection: some View {
        SettingsSectionCard(title: "反馈内容", icon: .bug) {
            VStack(alignment: .leading, spacing: 12) {
                FeedbackKindPicker(selection: $model.kind)
                FeedbackTextEditor(
                    text: $model.text,
                    placeholder: "遇到了什么问题？或有什么想法？（⌘V 可粘贴截图）",
                    minHeight: 96
                )

                HStack {
                    Text("提交后开发者会立即收到推送通知")
                        .font(.themeCaption)
                        .foregroundColor(.themeTextTertiary)
                    Spacer()
                    Text("\(model.text.count)/\(FeedbackService.maxTextLength)")
                        .font(.themeCaption)
                        .foregroundColor(.themeTextTertiary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("联系方式（选填）")
                        .font(.themeCaption)
                        .foregroundColor(.themeTextSecondary)
                    FeedbackContactField(contact: $model.contact, placeholder: "邮箱 / 微信号，便于我们回复你")
                }
            }
        }
    }

    // MARK: - 截图附件

    private var attachmentSection: some View {
        SettingsSectionCard(title: "截图附件（可选）", icon: .camera) {
            VStack(alignment: .leading, spacing: 10) {
                if model.attachments.isEmpty {
                    HStack(spacing: 12) {
                        LucideView(name: .camera, size: 20, color: dropTargeted ? .themeBlue400 : .themeTextTertiary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("把截图拖到这里，或直接 ⌘V 粘贴")
                                .font(.themeBody)
                                .foregroundColor(.themeTextSecondary)
                            Text("最多 \(FeedbackService.maxAttachments) 张，单张 ≤ 5MB；含敏感信息请先打码再添加")
                                .font(.themeCaption)
                                .foregroundColor(.themeTextTertiary)
                        }
                        Spacer()
                        Button("⌘V 粘贴截图") { model.pasteFromClipboard() }
                            .buttonStyle(.bordered)
                    }
                    .padding(16)
                    .background(dropTargeted ? Color.themeBlue600.opacity(0.12) : Color.themeInput)
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(
                                dropTargeted ? Color.themeBlue500 : Color.themeBorder,
                                style: StrokeStyle(lineWidth: 1, dash: [5, 3])
                            )
                    )
                } else {
                    ForEach(model.attachments) { att in
                        HStack(spacing: 10) {
                            if let preview = att.preview {
                                Image(nsImage: preview)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 56, height: 38)
                                    .cornerRadius(6)
                                    .clipped()
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(att.name)
                                    .font(.themeCaption)
                                    .foregroundColor(.themeTextPrimary)
                                    .lineLimit(1)
                                Text(att.sizeDescription)
                                    .font(.themeCaption)
                                    .foregroundColor(.themeTextTertiary)
                            }
                            Spacer()
                            FeedbackRemoveAttachmentButton {
                                model.attachments.removeAll { $0.id == att.id }
                            }
                        }
                        .padding(8)
                        .background(Color.themeInput)
                        .cornerRadius(8)
                    }
                    if model.attachments.count < FeedbackService.maxAttachments {
                        Button {
                            model.pasteFromClipboard()
                        } label: {
                            Label("继续添加（⌘V）", systemImage: "plus")
                                .font(.themeCaption)
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if let notice = model.attachmentNotice {
                    Text(notice)
                        .font(.themeCaption)
                        .foregroundColor(.themeYellow400)
                }
            }
        }
    }

    // MARK: - 自动附带

    private var envSection: some View {
        SettingsSectionCard(title: "自动附带", icon: .cpu) {
            VStack(alignment: .leading, spacing: 8) {
                envRow("App 版本", "\(env.appVersion) · \(env.channelLabel)")
                envRow("系统", env.osVersion)
                envRow("语言", env.locale)
                ToggleRow(
                    title: "附带运行日志",
                    subtitle: "仅打点统计（功能节点/截图尺寸/文本长度/哈希），不含任何消息与剪贴板内容",
                    isOn: $model.includeDiagnostics
                )
                Text("仅用于排查问题，不含任何剪贴板与记录内容")
                    .font(.themeCaption)
                    .foregroundColor(.themeTextTertiary)
            }
        }
    }

    private func envRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.themeCaption)
                .foregroundColor(.themeTextSecondary)
            Spacer()
            Text(value)
                .font(.themeCaption)
                .foregroundColor(.themeTextPrimary)
        }
    }

    // MARK: - 提交结果（主按钮在 footer；失败时这里给重试/邮件降级）

    @ViewBuilder
    private var resultSection: some View {
        if let successID = model.successID {
            FeedbackSuccessBanner(id: successID, padding: 12)
        }

        if let failureMessage = model.failureMessage {
            VStack(alignment: .leading, spacing: 10) {
                Text("⚠️ \(failureMessage)")
                    .font(.themeCaption)
                    .foregroundColor(.themeRed300)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("重试") { model.sendFeedback(entry: "prefs") }
                        .buttonStyle(.bordered)
                    Button("改用邮件发送") { model.openMailFallback() }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(12)
            .background(Color.themeRed600.opacity(0.12))
            .cornerRadius(8)
        }
    }

    // MARK: - 拖拽

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data else { return }
                DispatchQueue.main.async {
                    let isJPEG = data.starts(with: [0xFF, 0xD8, 0xFF])
                    let ext = isJPEG ? "jpg" : "png"
                    guard let image = NSImage(data: data),
                          let att = FeedbackFormModel.makeAttachment(from: image, name: "拖入图片_\(FeedbackFormModel.timestamp()).\(ext)") else { return }
                    self.model.addAttachment(att)
                }
            }
            accepted = true
        }
        return accepted
    }
}
