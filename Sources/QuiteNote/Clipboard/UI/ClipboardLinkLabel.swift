import SwiftUI
import AppKit

/// 剪贴板详情里的来源链接：点一下用系统默认浏览器打开，面板收起（#252）。
///
/// 只有 http / https 地址才算「能打开」：别的 scheme（文件、自定义协议）不替用户交给系统。
/// 能打开时才有下划线、手型光标、右上箭头和点击动作
struct ClipboardLinkLabel: View {
    let urlText: String
    @State private var hovered = false

    static func openableURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    static func open(_ url: URL) {
        DiagnosticCenter.info("Clipboard", "打开来源链接：\(url.absoluteString)")
        NSWorkspace.shared.open(url)
        // 用户要去浏览器里看了：面板收起，键盘焦点归浏览器（便签外借的焦点不还）
        ClipboardHistoryPanelController.shared.hide(returningFocusToStickyNote: false)
    }

    private var url: URL? { Self.openableURL(from: urlText) }

    var body: some View {
        if let url {
            label
                .help("用系统默认浏览器打开")
                .accessibilityAddTraits(.isLink)
                .accessibilityAction(named: "打开链接") { Self.open(url) }
                .onTapGesture { Self.open(url) }
                .onHover { inside in
                    hovered = inside
                    if inside {
                        NSCursor.pointingHand.push()
                    } else {
                        NSCursor.pop()
                    }
                }
        } else {
            label
        }
    }

    private var label: some View {
        // 地址没有断行点，很长时会把自己的理想宽度撑满整行：箭头要抢在它前面拿到位置，
        // 剩下的宽度才轮到地址（中间省略）
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(urlText)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(ClipboardPalette.accent)
                .underline(hovered)
                .lineLimit(3)
                .truncationMode(.middle)
            if url != nil {
                LucideView(name: .arrowUpRight, size: 13, color: ClipboardPalette.accent)
                    .opacity(hovered ? 1 : 0.75)
                    .layoutPriority(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
