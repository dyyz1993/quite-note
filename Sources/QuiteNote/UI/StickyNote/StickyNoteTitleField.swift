import SwiftUI

/// 便签标题栏（issue #246）：正文上方一行，聚焦时点进去改，回车 / Esc 回到正文。
///
/// 用 NSTextField 而不是 SwiftUI TextField：键盘焦点要能和正文编辑器之间确定性地来回交接
/// （NSHostingView 里 SwiftUI 的 @FocusState 不可靠，见 AGENTS.md）。视图树里它常驻，
/// 失焦时只是不响应（蒙层盖在上面）
struct StickyNoteTitleField: NSViewRepresentable {
    @Binding var title: String?
    /// 开始 / 结束编辑标题（键盘焦点进了标题栏、或离开了它）
    var onEditingChange: (Bool) -> Void
    /// 回车 / Esc：键盘焦点交回正文
    var onReturnToBody: () -> Void

    static let height: CGFloat = 24

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> StickyNoteTitleTextField {
        let field = StickyNoteTitleTextField()
        field.isBordered = false
        // 不要系统的蓝色聚焦环：正文编辑器没有，标题栏和它保持一致（有光标、文字变亮就够）
        field.focusRingType = .none
        field.isBezeled = false
        field.drawsBackground = false
        // 一直可点：失焦的便签上直接点标题也能进去改（蒙层不拦点击，第一下就落到这里）
        field.isEnabled = true
        field.isEditable = true
        field.isSelectable = true
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.font = Self.font
        field.textColor = NSColor.themeTextSecondary
        let placeholder = L("sticky.title.placeholder", fallback: "标题")
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: Self.font,
            .foregroundColor: NSColor.themeGray400,
        ])
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: StickyNoteTitleTextField, context: Context) {
        context.coordinator.parent = self
        // 正在输入时不回写（会打断输入法组词、把光标甩到末尾）
        if field.currentEditor() == nil, field.stringValue != (title ?? "") {
            field.stringValue = title ?? ""
        }
    }

    static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: StickyNoteTitleField
        /// 便签窗口失去 key 时结束改标题（窗口 resign 不一定触发控件的 endEditing，
        /// 不主动收尾的话「正在改标题」的状态会一直挂着）
        private var resignObserver: NSObjectProtocol?

        init(_ parent: StickyNoteTitleField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField, let window = field.window else { return }
            if resignObserver == nil {
                resignObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification, object: window, queue: .main
                ) { [weak self, weak field] _ in
                    guard let field, field.currentEditor() != nil else { return }
                    // 走正常的收尾：controlTextDidEndEditing
                    window.makeFirstResponder(nil)
                    self?.parent.onEditingChange(false)
                }
            }
            // 输入期间用正文色；占位以外的文字在标题栏里要读得清
            (notification.object as? NSTextField)?.textColor = .themeTextPrimary
            if let editor = (notification.object as? NSTextField)?.currentEditor() {
                editor.font = StickyNoteTitleField.font
                editor.textColor = .themeTextPrimary
            }
            parent.onEditingChange(true)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let text = StickyNoteCaption.singleLine(field.stringValue)
            if text != parent.title {
                parent.title = text
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let text = StickyNoteCaption.singleLine(field.stringValue)
            // 没填时把输入框里的空白也清掉，占位「标题」才会露出来
            if text == nil, !field.stringValue.isEmpty {
                field.stringValue = ""
            }
            if text != parent.title {
                parent.title = text
            }
            field.textColor = .themeTextSecondary
            if let resignObserver {
                NotificationCenter.default.removeObserver(resignObserver)
                self.resignObserver = nil
            }
            parent.onEditingChange(false)
        }

        /// 回车 / Esc = 结束改标题，键盘焦点交回正文；输入法组词中的回车是确认候选，不放行
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText(),
                  commandSelector == #selector(NSResponder.insertNewline(_:)) || commandSelector == #selector(NSResponder.cancelOperation(_:)) else {
                return false
            }
            parent.onReturnToBody()
            return true
        }
    }
}

/// 标题输入框：不接受拖放（拖一段文字进来会替换整个标题），其余同 NSTextField
final class StickyNoteTitleTextField: NSTextField {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
}
