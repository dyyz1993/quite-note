import AppKit
import Combine
import Foundation

/// 设置和截图窗口各自持有一份表单状态，共用附件处理和提交流程。
final class FeedbackFormModel: ObservableObject {
    @Published var kind: FeedbackKind = .bug
    @Published var text = ""
    @Published var contact = ""
    @Published var attachments: [FeedbackAttachment] = []
    @Published var sending = false
    @Published var successID: Int?
    @Published var failureMessage: String?
    @Published var attachmentNotice: String?
    /// 是否附带运行诊断日志（打点统计，与用户资料无关）；勾选状态持久化
    @Published var includeDiagnostics: Bool {
        didSet { UserDefaults.standard.set(includeDiagnostics, forKey: "feedbackIncludeDiagnostics") }
    }

    init() {
        self.includeDiagnostics = UserDefaults.standard.object(forKey: "feedbackIncludeDiagnostics") as? Bool ?? true
    }

    var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// footer 主按钮可用条件：有正文且不在发送中（截图附件可选）
    var canSubmit: Bool {
        !trimmedText.isEmpty && !sending
    }

    func sendFeedback(entry: String) {
        let currentText = trimmedText
        guard !currentText.isEmpty, !sending else { return }
        sending = true
        successID = nil
        failureMessage = nil
        let currentKind = kind
        let currentContact = contact
        let currentAttachments = attachments
        let currentLogs = includeDiagnostics ? DiagnosticCenter.shared.recentLogs() : ""

        Task { @MainActor in
            do {
                let id = try await FeedbackService.shared.submit(
                    kind: currentKind,
                    text: currentText,
                    contact: currentContact,
                    attachments: currentAttachments,
                    entry: entry,
                    logs: currentLogs
                )
                DiagnosticCenter.info("Feedback", "反馈 #\(id) 已提交（\(currentKind.rawValue)，附件 \(currentAttachments.count) 张，来源 \(entry)\(currentLogs.isEmpty ? "" : "，含日志 \(currentLogs.utf8.count)B）")")
                successID = id
                text = ""
                contact = ""
                attachments = []
            } catch {
                let message = (error as? FeedbackError)?.message ?? "网络不可用或服务异常，请稍后重试"
                DiagnosticCenter.error("Feedback", "提交失败：\(message)")
                failureMessage = message
            }
            sending = false
        }
    }

    func openMailFallback() {
        let url = FeedbackService.mailtoURL(kind: kind, text: trimmedText, contact: contact)
        NSWorkspace.shared.open(url)
        DiagnosticCenter.info("Feedback", "已降级为邮件发送")
    }

    // MARK: 附件操作

    /// 把图片编码为附件（PNG 优先；超 5MB 降级 JPEG，仍超限则等比缩到 2200px 再编 JPEG）。
    /// 截图反馈的整屏 Retina 截图可能超限，粘贴的普通截图走 PNG 直通。
    static func makeAttachment(from image: NSImage, name: String) -> FeedbackAttachment? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        var data = rep.representation(using: .png, properties: [:])
        var mime = "image/png"
        if data == nil || data!.count > FeedbackService.maxAttachmentBytes {
            data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
            mime = "image/jpeg"
        }
        if let d = data, d.count > FeedbackService.maxAttachmentBytes {
            let maxSide: CGFloat = 2200
            let scale = min(1, maxSide / max(image.size.width, image.size.height, 1))
            let newSize = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            let scaled = NSImage(size: newSize)
            scaled.lockFocus()
            image.draw(in: NSRect(origin: .zero, size: newSize))
            scaled.unlockFocus()
            if let t2 = scaled.tiffRepresentation, let r2 = NSBitmapImageRep(data: t2),
               let j2 = r2.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) {
                data = j2
                mime = "image/jpeg"
            }
        }
        guard let finalData = data, finalData.count <= FeedbackService.maxAttachmentBytes else { return nil }
        return FeedbackAttachment(name: name, mime: mime, data: finalData, preview: image)
    }

    static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }

    func pasteFromClipboard() {
        DiagnosticCenter.info("Feedback", "粘贴截图触发（当前附件 \(attachments.count) 张，剪贴板类型 \(NSPasteboard.general.types?.map(\.rawValue) ?? [])）")
        guard attachments.count < FeedbackService.maxAttachments else {
            DiagnosticCenter.warning("Feedback", "粘贴被拦：附件已达上限")
            showNotice("最多 \(FeedbackService.maxAttachments) 张附件")
            return
        }
        guard let image = NSImage(pasteboard: .general) else {
            DiagnosticCenter.warning("Feedback", "粘贴被拦：NSImage(pasteboard:) 返回 nil")
            showNotice("剪贴板里没有图片（先复制一张截图再粘贴）")
            return
        }
        guard let attachment = Self.makeAttachment(from: image, name: "截图_\(Self.timestamp()).png") else {
            DiagnosticCenter.warning("Feedback", "粘贴被拦：图片编码失败或压缩后仍超过 5MB（image size \(image.size)）")
            showNotice("图片编码失败或超过 5MB")
            return
        }
        DiagnosticCenter.info("Feedback", "剪贴板图片读取成功 \(attachment.data.count) bytes，正在添加附件")
        addAttachment(attachment)
    }

    /// 直接添加已编码的附件（去重 + 限量拦截），自动附带/粘贴共用
    func addAttachment(_ attachment: FeedbackAttachment) {
        guard attachments.count < FeedbackService.maxAttachments else {
            DiagnosticCenter.warning("Feedback", "附件添加被拦：已达上限")
            showNotice("最多 \(FeedbackService.maxAttachments) 张附件")
            return
        }
        guard !attachments.contains(where: { $0.data == attachment.data }) else {
            DiagnosticCenter.warning("Feedback", "附件添加被拦：重复图片")
            showNotice("这张截图已经添加过了")
            return
        }
        attachments.append(attachment)
        DiagnosticCenter.info("Feedback", "附件已添加：\(attachment.name)（\(attachment.data.count) bytes），当前 \(attachments.count) 张")
    }

    private func showNotice(_ message: String) {
        attachmentNotice = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.attachmentNotice == message { self?.attachmentNotice = nil }
        }
    }
}
