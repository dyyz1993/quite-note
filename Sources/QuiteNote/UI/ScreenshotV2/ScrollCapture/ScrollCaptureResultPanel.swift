import SwiftUI
import AppKit

/// 滚动截图的结果窗口：左边长图预览（可滚动），底部操作栏。
///
/// 照 OCR 结果面板（V2OCRResultPanelController）的模式：独立窗口、Esc 关、跟截图会话所在屏。
/// 第一版只给「保存到闪记 / 复制 / 关闭」——标注编辑器目前和截图会话绑死，
/// 「拿着一张现成的图进标注」得新做一个入口，留到后续
@available(macOS 14.0, *)
@MainActor
final class ScrollCaptureResultPanelController {
    static let shared = ScrollCaptureResultPanelController()
    private var panel: ScrollCaptureResultPanel?

    private init() {}

    func show(image: NSImage, on screen: NSScreen? = nil) {
        if panel == nil {
            let p = ScrollCaptureResultPanel(
                contentRect: NSRect(x: 0, y: 0, width: 560, height: 600),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered, defer: false)
            p.title = "滚动截图"
            p.level = .floating
            p.isFloatingPanel = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.appearance = NSAppearance(named: .darkAqua)
            p.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0)
            p.titlebarAppearsTransparent = true
            panel = p
        }
        let view = ScrollCaptureResultView(image: image) { [weak self] in
            self?.close()
        }
        panel?.contentView = NSHostingView(rootView: view)
        // 视图是值类型，直接捕获（它只抱着一 NSImage 和两个 Bool，很轻）
        panel?.copyAction = { view.copyImage() }
        panel?.saveAction = { view.saveImage() }
        if let panel {
            if let frame = screen?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2,
                                             y: frame.midY - panel.frame.height / 2))
            } else {
                panel.center()
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
        DiagnosticCenter.info("ScrollCapture", "结果窗口已打开")
    }

    func close() {
        panel?.orderOut(nil)
    }
}

/// Esc 直接关、⌘S 保存到闪记、⌘C 复制。后两个动作由当前展示的视图注册（视图才知道图）
@available(macOS 14.0, *)
private final class ScrollCaptureResultPanel: NSPanel {
    var saveAction: (() -> Void)?
    var copyAction: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        ScrollCaptureResultPanelController.shared.close()
    }
    override func keyDown(with event: NSEvent) {
        let isCommand = event.modifierFlags.contains(.command)
        if isCommand, event.keyCode == 1 {           // ⌘S
            saveAction?()
            return
        }
        if isCommand, event.keyCode == 8 {           // ⌘C
            copyAction?()
            return
        }
        super.keyDown(with: event)
    }
}

@available(macOS 14.0, *)
private struct ScrollCaptureResultView: View {
    let image: NSImage
    let onClose: () -> Void
    @State private var saved = false
    @State private var copied = false

    func copyImage() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        copied = true
    }

    func saveImage() {
        guard !saved else { return }
        ScreenshotService.shared.saveScreenshotWithFile(image: image)
        saved = true
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView([.vertical]) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(16)
            }
            .background(Color.themePanel)

            HStack(spacing: 12) {
                Text("\(Int(image.size.width)) × \(Int(image.size.height)) px")
                    .font(.themeCaption)
                    .foregroundColor(.themeTextTertiary)
                Spacer()
                ResultButton(title: copied ? "已复制" : "复制", icon: .copy, prominent: copied, handler: copyImage)
                ResultButton(title: saved ? "已保存" : "保存到闪记 ⌘S", icon: .save, prominent: saved, handler: saveImage)
                ResultButton(title: "关闭", icon: .x, prominent: false, handler: onClose)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color.themeCard)
        }
    }
}

@available(macOS 14.0, *)
private struct ResultButton: View {
    let title: String
    let icon: IconName
    let prominent: Bool
    let handler: () -> Void

    var body: some View {
        Button(role: nil, action: handler) {
            HStack(spacing: 5) {
                LucideView(name: icon, size: 12, color: prominent ? .themeStatusSuccess : .themeTextSecondary)
                Text(title)
            }
            .font(.themeBody)
            .foregroundColor(prominent ? .themeStatusSuccess : .themeTextSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.themeInput)
            .cornerRadius(ThemeRadius.md.rawValue)
        }
        .buttonStyle(.plain)
    }
}
