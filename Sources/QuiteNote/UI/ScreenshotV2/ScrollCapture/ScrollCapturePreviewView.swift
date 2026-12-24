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

    @State private var thumbnail: CGImage?
    @State private var timer: Timer?
    @State private var inFlight = false

    /// 缩略图的固定宽度
    private let width: CGFloat = 220
    private let maxHeight: CGFloat = 320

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
            .frame(width: width, height: previewHeight)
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

    private var previewHeight: CGFloat {
        guard let thumbnail, thumbnail.width > 0 else { return 140 }
        return min(maxHeight, width * CGFloat(thumbnail.height) / CGFloat(thumbnail.width))
    }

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
                // 按宽度等比缩，高度由图决定——写死高度会把越拼越长的图拉成固定形状
                .aspectRatio(contentMode: .fit)
                .frame(width: width)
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
