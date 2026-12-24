import SwiftUI
import AppKit

/// 选区边框：滚动态用蓝色（录屏是红色），提醒用户「这块区域正在被拼」
@available(macOS 14.0, *)
struct ScrollCaptureBorderView: View {
    var body: some View {
        Rectangle()
            .stroke(Color.themeBlue600, lineWidth: 2)
            .shadow(color: Color.themeBlue600.opacity(0.4), radius: 4)
    }
}

/// 实时预览：已拼好的长图缩略图 + 绿框标当前画面在长图里的位置。
///
/// 绿框是 PixPin 的设计（调研里口碑最好的一个）：跟丢了绿框消失，往回滚到绿框重现就能接着拼。
/// 缩略图按固定节奏（约 6 次/秒）向处理器要，不跟帧率走——每帧都重画整张缩略图太贵
@available(macOS 14.0, *)
struct ScrollCapturePreviewView: View {
    @ObservedObject var controller: ScrollCaptureController
    /// 选区的高宽比，绿框在缩略图里的高度按它算
    let aspect: CGFloat
    /// 预览图最多多高：面板要放到选区上 / 下、地方不够时会比 320 矮（见控制器的 previewLayout）
    var maxHeight: CGFloat = 320

    @State private var thumbnail: CGImage?
    @State private var timer: Timer?
    @State private var inFlight = false

    /// 预览图最宽 220；最高见 maxHeight
    private let maxWidth: CGFloat = 220

    var body: some View {
        VStack(spacing: 10) {
            Text(statusLine)
                .font(.themeCaption)
                .foregroundColor(controller.isLost ? .themeStatusError : .themeTextSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)

            ZStack(alignment: .top) {
                thumbnailView
                if let fraction = controller.cursorFraction, !controller.isLost {
                    CursorBox(fraction: fraction, boxHeight: boxHeight, travel: travel)
                }
            }
            .frame(width: previewSize.width, height: previewSize.height)
            .background(Color.themePanel)
            .cornerRadius(ThemeRadius.md.rawValue)
            .overlay(RoundedRectangle(cornerRadius: ThemeRadius.md.rawValue).stroke(Color.themeBorderSubtle))

            HStack(spacing: 14) {
                ActionButton(title: "完成", hint: "Esc", prominent: true, icon: .check) {
                    controller.finish()
                }
                ActionButton(title: "取消", hint: nil, prominent: false, icon: .x) {
                    controller.cancel()
                }
            }
        }
        .padding(14)
        .background(Color.themePanel)
        .onAppear { startRefreshing() }
        .onDisappear { stopRefreshing() }
    }

    // MARK: - 派生

    /// 预览图的显示尺寸：**等比缩放**。高度到上限后不再长，宽度随内容变窄——
    /// 用户 2026-12-24：「内容越长，而设定的高度是一样的，那么宽度缩得越小就可以了，而不是去压缩」。
    /// 以前是把只抽行不缩列的缩略图塞进固定 220 宽的框，越拼越扁
    private var previewSize: CGSize {
        guard let thumbnail, thumbnail.width > 0, controller.stitchedHeight > 0 else {
            return CGSize(width: maxWidth, height: 140)
        }
        return Self.fittedSize(longWidth: CGFloat(thumbnail.width), longHeight: CGFloat(controller.stitchedHeight),
                               maxWidth: maxWidth, maxHeight: maxHeight)
    }

    /// 长图等比缩进 `maxWidth × maxHeight` 的框：两个方向同一个比例。长图还矮的时候受宽度限制，
    /// 超过一定长度后高度到顶、宽度随内容变窄。纯函数，单测覆盖
    nonisolated static func fittedSize(longWidth: CGFloat, longHeight: CGFloat, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        guard longWidth > 0, longHeight > 0 else { return CGSize(width: maxWidth, height: 140) }
        let scale = min(maxWidth / longWidth, maxHeight / longHeight)
        return CGSize(width: max(2, longWidth * scale), height: max(2, longHeight * scale))
    }

    private var previewHeight: CGFloat { previewSize.height }

    /// 绿框的高度：选区占长图的比例换算到预览上
    /// 缩略图只抽行、不缩列（Stitcher.makePreview），所以缩略图的宽 == 长图的像素宽，
    /// 选区的像素高 = aspect × 缩略图宽。之前写成 aspect × 预览宽（220），
    /// 在 2 倍像素的图上绿框只有应有的一半高
    private var boxHeight: CGFloat {
        guard controller.stitchedHeight > 0, let thumbnail else { return previewHeight }
        let selectionPixels = aspect * CGFloat(thumbnail.width)
        return max(8, previewHeight * selectionPixels / CGFloat(controller.stitchedHeight))
    }

    private var travel: CGFloat { max(0, previewHeight - boxHeight) }

    private var statusLine: String {
        if controller.isLost {
            return "跟丢了：往回滚一点，绿框回来就能接着拼"
        }
        if controller.stitchedHeight == 0 {
            return "滚动页面开始拼接…"
        }
        return "已拼 \(controller.stitchedHeight) px · Esc 完成"
    }

    @ViewBuilder
    private var thumbnailView: some View {
        if let thumbnail {
            Image(decorative: thumbnail, scale: 1)
                .resizable()
                .interpolation(.medium)
                // 画进等比缩放后的框里：缩略图高度是抽行来的，宽度由这里缩——两个方向同一个比例
                .frame(width: previewSize.width, height: previewSize.height)
                .clipped()
        } else {
            RoundedRectangle(cornerRadius: ThemeRadius.sm.rawValue)
                .fill(Color.themeInput)
                .frame(height: 140)
                .overlay(
                    Text("等待第一帧…")
                        .font(.themeCaption)
                        .foregroundColor(.themeTextTertiary)
                )
        }
    }

    // MARK: - 缩略图刷新

    private func startRefreshing() {
        stopRefreshing()
        let t = Timer(timeInterval: 1.0 / 6.0, repeats: true) { _ in
            Task { @MainActor in
                guard controller.isRunning, !inFlight else { return }
                inFlight = true
                controller.requestPreview(maxHeight: Int(maxHeight)) { image in
                    Task { @MainActor in
                        inFlight = false
                        if let image { thumbnail = image }
                    }
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopRefreshing() {
        timer?.invalidate()
        timer = nil
    }
}

/// 绿框：当前这一帧在长图里覆盖的范围
private struct CursorBox: View {
    let fraction: CGFloat
    let boxHeight: CGFloat
    let travel: CGFloat

    var body: some View {
        Rectangle()
            .stroke(Color.themeStatusSuccess, lineWidth: 1.5)
            .background(Color.themeStatusSuccess.opacity(0.08))
            .frame(height: boxHeight)
            .offset(y: travel * fraction)
            .animation(.easeOut(duration: 0.12), value: fraction)
    }
}

private struct ActionButton: View {
    let title: String
    let hint: String?
    let prominent: Bool
    var icon: IconName = .check
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                LucideView(name: icon, size: 12, color: prominent ? .white : .themeTextSecondary)
                Text(title)
                if let hint {
                    Text(hint)
                        .font(.themeCaption)
                        .foregroundColor(prominent ? .white.opacity(0.7) : .themeTextTertiary)
                }
            }
            .font(.themeBody)
            .foregroundColor(prominent ? .white : .themeTextSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(prominent ? Color.themeBlue600 : Color.themeInput)
            .cornerRadius(ThemeRadius.md.rawValue)
        }
        .buttonStyle(.plain)
    }
}
