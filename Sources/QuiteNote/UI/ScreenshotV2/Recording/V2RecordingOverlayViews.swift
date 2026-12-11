import SwiftUI
import AppKit

/// 录制前准备提示：只显示在选区中心，不会进入实际录制内容
struct V2RecordingCountdownView: View {
    @ObservedObject var controller: V2RecordingController

    var body: some View {
        VStack(spacing: 4) {
            Text("准备录制")
                .font(.themeCaption)
                .foregroundColor(.themeTextSecondary)
            Text("\(controller.countdownRemaining ?? 0)")
                .font(.themeH1.monospacedDigit())
                .foregroundColor(.themeTextPrimary)
            Text("切换到需要演示的画面")
                .font(.themeCaptionSmall)
                .foregroundColor(.themeTextTertiary)
            // 倒计时期间 Esc 是全局热键：取消这次开录、回截图流程重新框选（#200）
            Text("按 Esc 取消")
                .font(.themeCaptionSmall)
                .foregroundColor(.themeTextTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: ThemeRadius.lg.rawValue)
                .fill(Color.themeGray900.opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: ThemeRadius.lg.rawValue)
                        .stroke(Color.themeBlue500.opacity(0.7), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.3), radius: 18)
    }
}

/// 录制中选区红框：红色虚线 + REC 呼吸角标；暂停时变黄色虚线 + 「已暂停」角标
/// 面板已被控制器摆在选区外侧 2pt，且内容过滤排除本应用窗口——不会入画
struct V2RecordingBorderView: View {
    /// 观察 controller 以响应暂停态切换
    @ObservedObject var controller: V2RecordingController
    @State private var pulsing = false

    private var paused: Bool { controller.isPaused }

    var body: some View {
        ZStack(alignment: .topLeading) {
            let dash: [CGFloat] = paused ? [6, 4] : [8, 5]
            RoundedRectangle(cornerRadius: ThemeRadius.sm.rawValue)
                .stroke(paused ? Color.themeYellow500 : Color.themeRed500,
                        style: StrokeStyle(lineWidth: 2, dash: dash, dashPhase: pulsing ? 0 : 3))

            HStack(spacing: ThemeSpacing.px2.rawValue) {
                if paused {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.white)
                    Text("已暂停")
                        .font(.themeCaption)
                        .foregroundColor(.white)
                } else if controller.isStarting {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                    Text("准备中")
                        .font(.themeCaption)
                        .foregroundColor(.white)
                } else {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 7, height: 7)
                        .opacity(pulsing ? 0.25 : 1.0)
                    Text("REC")
                        .font(.themeCaption)
                        .foregroundColor(.white)
                }
            }
            .padding(.horizontal, ThemeSpacing.px3.rawValue)
            .padding(.vertical, ThemeSpacing.px1.rawValue + 2)
            .background(
                Capsule().fill((paused ? Color.themeYellow500 : Color.themeRed500).opacity(0.92))
            )
            .offset(y: -26)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: ThemeDuration._500.rawValue).repeatForever()) {
                pulsing = true
            }
        }
    }
}

/// 录制控制条：抓手 + 计时 + 两路音源（开 = 亮 + 实时电平，录制中随时可切）+ 暂停/停止/取消；收尾时整条切换为「正在保存…」
///
/// 面板尺寸由控制器在起录时量一次、之后不变（见 V2RecordingController.showOverlay），所以这里的内容在各状态间等宽：
/// 「准备录制…」给计时文字占位、电平柱关着也留着位置——起流、切换音源时整条都不跳。
struct V2RecordingControlBarView: View {
    @ObservedObject var controller: V2RecordingController

    var body: some View {
        Group {
            if controller.isFinalizing {
                HStack(spacing: ThemeSpacing.px2.rawValue) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在保存…")
                        .font(.themeBody)
                        .foregroundColor(.themeTextSecondary)
                }
            } else {
                HStack(spacing: ThemeSpacing.px2.rawValue) {
                    grip
                    statusView
                    audioButton(system: true)
                    audioButton(system: false)

                    Divider()
                        .frame(height: 18)

                    let idle = controller.isStarting
                    controlButton(label: controller.isPaused ? "继续" : "暂停",
                                  icon: controller.isPaused ? .play : .pause,
                                  isPrimary: false,
                                  keyCap: V2RecordingHotkeys.Key.pause.keyCap,
                                  help: controller.isPaused ? "继续录制（⌥⌘,）" : "暂停（⌥⌘,，成片无暂停痕迹）") {
                        controller.togglePause()
                    }
                    .disabled(idle)
                    .opacity(idle ? 0.45 : 1)
                    controlButton(label: "停止",
                                  icon: .circleStop,
                                  isPrimary: true,
                                  keyCap: V2RecordingHotkeys.Key.stop.keyCap,
                                  help: "停止并保存（⌥⌘.）") {
                        controller.stop()
                    }
                    .disabled(idle)
                    .opacity(idle ? 0.45 : 1)
                    controlButton(label: "取消",
                                  icon: .x,
                                  isPrimary: false,
                                  keyCap: V2RecordingHotkeys.Key.cancel.keyCap,
                                  help: "取消（⌥⌘⌫ 连按两次，丢弃本次录制）") {
                        controller.cancel()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, ThemeSpacing.px3.rawValue)
        .padding(.vertical, ThemeSpacing.px2.rawValue + 2)
        .background(
            RoundedRectangle(cornerRadius: ThemeRadius.lg.rawValue)
                .fill(Color.themeGray900.opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: ThemeRadius.lg.rawValue)
                        .stroke(Color.themeBorderSubtle, lineWidth: 1)
                )
        )
    }

    /// 抓手：图标画在上面，鼠标事件由底下的 AppKit 视图收
    private var grip: some View {
        ZStack {
            ControlBarGrip(
                onDragBegan: { controller.controlBarDragBegan() },
                onDrag: { controller.controlBarDragged(by: $0) },
                onDragEnded: { controller.controlBarDragEnded() },
                onReset: { controller.controlBarPositionReset() })
            LucideView(name: .gripVertical, size: 14, color: .themeTextTertiary)
                .allowsHitTesting(false)
        }
        .frame(width: 16, height: 24)
        .help("拖动挪动控制条（位置会按屏记住）；连按两下回到自动位置")
    }

    private var statusView: some View {
        HStack(spacing: ThemeSpacing.px2.rawValue) {
            Circle()
                .fill(controller.isStarting ? Color.themeRed500 :
                        (controller.isPaused ? Color.themeYellow500 : Color.themeRed500))
                .frame(width: 8, height: 8)
                .opacity(controller.isStarting || controller.isPaused ? 1.0 :
                            (controller.elapsed.truncatingRemainder(dividingBy: 1.0) < 0.6 ? 1.0 : 0.3))
            // 「准备录制…」只用来占位（它比任何时长的计时都宽），实际显示的是下面那行
            ZStack(alignment: .leading) {
                Text("准备录制…")
                    .font(.themeBody.weight(.semibold))
                    .hidden()
                Text(controller.isStarting ? "准备录制…" : Self.timeString(controller.elapsed))
                    .font(.themeBody.weight(.semibold))
                    .monospacedDigit()
                    .fixedSize()
                    .lineLimit(1)
                    .foregroundColor(controller.isPaused ? .themeYellow500 : .themeTextPrimary)
            }
        }
    }

    /// 一路音源一个按钮：开 = 蓝底白字 + 电平柱随声音起伏，关 = 灰的、柱子趴着（#201）。
    /// 以前电平和开关是两个控件，而且起流后开关就变灰——想中途开麦只能停了重录
    private func audioButton(system: Bool) -> some View {
        let on = system ? controller.systemAudioOn : controller.microphoneOn
        let name = system ? "电脑声" : "麦克风"
        return Button {
            if system {
                controller.setSystemAudio(!on)
            } else {
                controller.setMicrophone(!on)
            }
        } label: {
            HStack(spacing: 5) {
                LucideView(name: system ? .volume2 : .mic, size: 13, color: on ? .white : .themeTextTertiary)
                Text(name)
                    .font(.themeCaptionSmall)
                    .foregroundColor(on ? .white : .themeTextTertiary)
                    .fixedSize()
                RecordingLevelBars(level: on ? (system ? controller.systemAudioLevel : controller.micLevel) : 0,
                                   color: on ? (system ? .themeBlue300 : .themePurple300) : .themeGray500)
            }
            .padding(.horizontal, ThemeSpacing.px2.rawValue)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: ThemeRadius.md.rawValue)
                    .fill(on ? Color.themeBlue600.opacity(0.9) : Color.themeGray700)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ThemeRadius.md.rawValue)
                    .stroke(on ? Color.themeBlue400 : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help(on ? "\(name)：录着（点一下关掉，后面的时段是静音）" : "\(name)：没录（点一下打开，录到一半也能开）")
    }

    /// 录制中的键位直接写在按钮上（#199）：以前只藏在悬停提示里，全局的 ⌥⌘. 更是界面上哪儿都看不到
    private func controlButton(label: String, icon: IconName, isPrimary: Bool, keyCap: String? = nil,
                               help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: ThemeSpacing.px1.rawValue + 2) {
                LucideView(name: icon, size: 12, color: isPrimary ? .white : .themeTextSecondary)
                Text(label)
                    .font(.themeCaption)
                    .foregroundColor(isPrimary ? .white : .themeTextSecondary)
                    .fixedSize()
                    .lineLimit(1)
                if let keyCap {
                    // 键帽要一眼读得出：字号和按钮文字一样大、用主文字色、底下垫一块更深的底。
                    // 字体用普通系统字体，**不能用等宽**：SF Mono 里没有 ⌥⌘⌫，macOS 13 的 SwiftUI 在按钮里
                    // 干脆一个符号都不画，键帽成了空白的小块（前两版在测试机上都是这样，把帧放大到 1:1 才看出来，
                    // 从缩小的拼图上看像是「有字但很淡」——2026-12-10）。系统字体自带这三个符号
                    Text(keyCap)
                        .font(.themeCaption)
                        .foregroundColor(.themeTextPrimary)
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: ThemeRadius.sm.rawValue)
                                .fill(Color.themeGray900)
                        )
                }
            }
            .padding(.horizontal, ThemeSpacing.px2.rawValue + 2)
            .padding(.vertical, ThemeSpacing.px1.rawValue + 2)
            .background(
                RoundedRectangle(cornerRadius: ThemeRadius.md.rawValue)
                    .fill(isPrimary ? Color.themeRed500 : Color.themeGray700)
            )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private static func timeString(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// 控制条的拖动抓手（#201）：鼠标事件自己收——非激活的面板里，AppKit 的 mouseDragged 比 SwiftUI 的拖动手势可靠。
/// 位置由控制器记（按屏），这里只报「开始拖 / 位移 / 拖完 / 连按两下」
struct ControlBarGrip: NSViewRepresentable {
    var onDragBegan: () -> Void
    var onDrag: (CGPoint) -> Void
    var onDragEnded: () -> Void
    var onReset: () -> Void

    func makeNSView(context: Context) -> GripView {
        GripView()
    }

    func updateNSView(_ view: GripView, context: Context) {
        view.onDragBegan = onDragBegan
        view.onDrag = onDrag
        view.onDragEnded = onDragEnded
        view.onReset = onReset
    }

    final class GripView: NSView {
        var onDragBegan: (() -> Void)?
        var onDrag: ((CGPoint) -> Void)?
        var onDragEnded: (() -> Void)?
        var onReset: (() -> Void)?
        private var pressLocation: CGPoint?

        /// 面板不激活也要能直接拖（和这一条上的按钮一样，点第一下就生效）
        override func acceptsFirstMouse(for sender: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount >= 2 {
                onReset?()
                return
            }
            pressLocation = NSEvent.mouseLocation
            onDragBegan?()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let pressLocation else { return }
            let now = NSEvent.mouseLocation
            onDrag?(CGPoint(x: now.x - pressLocation.x, y: now.y - pressLocation.y))
        }

        override func mouseUp(with event: NSEvent) {
            guard pressLocation != nil else { return }
            pressLocation = nil
            onDragEnded?()
        }
    }
}

/// 电平柱：三根灵敏度递增（说话 / 放音乐时实时起伏）
struct RecordingLevelBars: View {
    let level: Float
    let color: Color

    var body: some View {
        HStack(spacing: 1.5) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(color)
                    .frame(width: 2.5, height: barHeight(index))
            }
        }
        .frame(height: 14, alignment: .bottom)
        .animation(.linear(duration: 0.08), value: level)
    }

    /// 三根柱子不同阈值 / 跨度：第一根很轻就动，第三根要很响才满
    private func barHeight(_ index: Int) -> CGFloat {
        let thresholds: [Float] = [0.04, 0.22, 0.5]
        let spans: [Float] = [0.28, 0.4, 0.5]
        let value = max(0, min(1, (level - thresholds[index]) / spans[index]))
        return 3 + CGFloat(value) * 11
    }
}
