import AppKit
import SwiftUI
import Combine

/// 轻提示 HUD（#191）：lightHint 通道从第一次提交起就没有任何视图在读，18 处提示全是哑的。
/// 这里是全 App 唯一一块展示面：默认贴主屏底部居中；录制/截图会话期间由
/// `V2RecordingController.setAnchor` 挪到控制条正上方（提示贴着用户眼睛在的地方出）。
///
/// 纯展示件：不接鼠标、不抢焦点、显示节奏在 `LightHintDisplay`（可单测）。
/// 层级和截图遮罩同级——会话里的提示也靠它；所以截图开始前要先收（MainApp 的 onWillStartScreenshot）。
/// 面板常驻只 orderFront/orderOut，不做窗口逐帧动画（NSHostingView 崩溃红线）。
@MainActor
final class LightHintHUD {
    static let shared = LightHintHUD()

    private var panel: NSPanel?
    private var hosting: NSHostingView<LightHintPill>?
    private var display = LightHintDisplay()
    private var hideWorkItem: DispatchWorkItem?
    /// 控制条锚点（屏上有会话时非 nil）：提示贴在它的正上方
    private var anchor: CGRect?
    private var anchorScreen: NSScreen?
    /// 当前显示着的这条提示出现时用的锚点
    private var shownAnchor: CGRect?
    private var shownScreen: NSScreen?

    /// 文字接入点：MainApp 把 store.$lightHint 管到这里
    func show(_ rawText: String?) {
        let now = Date().timeIntervalSinceReferenceDate
        if let visible = display.apply(rawText, now: now) {
            present(visible)
            scheduleHide(for: now)
        } else {
            dismiss()
        }
    }

    /// 录制控制条把自己的 frame 交上来 → 提示贴条出；会话收尾传 nil 回到默认位。
    ///
    /// 已经显示着的那条不挪窝：收尾时的提示（已取消 / 太短）是在控制条还在的时候发的，紧接着控制条
    /// 收起、锚点清掉——那条提示留在原地讲完，下一条才回到屏幕底部。
    func setAnchor(_ barFrame: CGRect?, screen: NSScreen?) {
        anchor = barFrame
        anchorScreen = screen
    }

    // MARK: - 私有

    private func scheduleHide(for shownAt: TimeInterval) {
        hideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // notifier 自己 2 秒后也会推 nil；这里是最短展示保底，两个源头谁后到谁生效
            _ = self.display.apply(nil, now: Date().timeIntervalSinceReferenceDate)
            if self.display.visibleText() == nil {
                self.dismiss()
            }
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(
            deadline: .now() + display.minDisplay + 0.05,
            execute: item)
    }

    private func present(_ text: String) {
        let panel = ensurePanel()
        let pill = LightHintPill(text: text)
        let hosting = self.hosting ?? NSHostingView(rootView: pill)
        self.hosting = hosting
        hosting.rootView = pill
        panel.contentView = hosting
        if !panel.isVisible {
            // 这条提示出现时锚点在哪就在哪；之后锚点变了（收尾清掉）也不挪
            shownAnchor = anchor
            shownScreen = anchorScreen
        }
        position(panel, anchor: shownAnchor, screen: shownScreen)
        panel.orderFrontRegardless()
    }

    /// 立刻收掉当前这条（截图开始前调，免得被截进画面）
    func dismiss() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        panel?.orderOut(nil)
        shownAnchor = nil
        shownScreen = nil
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.appearance = NSAppearance(named: .darkAqua)
        // 和截图遮罩、录制控制条同级：截图会话进行中发的提示（文字工具的「已复制」等）也要看得见，
        // 比遮罩低一层就等于没有。截图开始前 MainApp 会先把它收掉，免得被截进画面
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        // 后台常驻进程里建的面板：不关掉「失活就隐藏」根本不上屏（2026-12-10 探针实测）
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        self.panel = panel
        return panel
    }

    private func position(_ panel: NSPanel, anchor: CGRect?, screen: NSScreen?) {
        guard let hosting else { return }
        let size = hosting.fittingSize
        let target = CGSize(width: max(120, ceil(size.width) + 4), height: max(32, ceil(size.height) + 2))

        let screen = screen ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let spacing: CGFloat = 8
        var x: CGFloat
        var y: CGFloat
        if let anchor {
            x = anchor.midX - target.width / 2
            y = anchor.maxY + spacing
        } else {
            x = visible.midX - target.width / 2
            y = visible.minY + 20
        }
        x = max(visible.minX + 8, min(x, visible.maxX - target.width - 8))
        y = max(visible.minY + 8, min(y, visible.maxY - target.height - 8))
        panel.setFrame(NSRect(origin: CGPoint(x: x, y: y), size: target), display: true)
    }
}

/// 提示胶囊：跟主面板 ToastView 同一套视觉语言（深灰玻璃 + 圆角 + Lucide 图标）
struct LightHintPill: View {
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            LucideView(name: .info, size: 14, color: .themeTextPrimary)
            Text(text)
                .font(.themeBody)
                .foregroundColor(.themeTextPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.themeGray800.opacity(0.85))
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .shadow(color: Color.themeShadowMedium, radius: 8, x: 0, y: 4)
    }
}
