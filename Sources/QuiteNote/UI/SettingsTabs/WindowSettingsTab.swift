import SwiftUI

/// 窗口设置标签页视图
struct WindowSettingsTab: View {
    @State private var windowLock = false
    @State private var animationsEnabled = true
    @State private var rememberWindowPosition = true
    @State private var launchAtLogin = false
    @State private var loginItemNeedsApproval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ToggleRow(title: "开机自启动", subtitle: "登录 macOS 后自动在菜单栏启动；建议先将 App 放入「应用程序」等稳定位置", isOn: $launchAtLogin)
                .onAppear {
                    launchAtLogin = PreferencesManager.shared.launchAtLogin
                    loginItemNeedsApproval = PreferencesManager.shared.loginItemNeedsApproval
                }
                .onChange(of: launchAtLogin) { newValue in
                    // 设置失败时回读系统实际状态回退开关（也覆盖用户去系统设置手动改动的场景）
                    guard PreferencesManager.shared.setLaunchAtLogin(newValue) else {
                        launchAtLogin = PreferencesManager.shared.launchAtLogin
                        return
                    }
                    loginItemNeedsApproval = PreferencesManager.shared.loginItemNeedsApproval
                }

            if loginItemNeedsApproval {
                loginItemApprovalHint
            }

            ToggleRow(title: "位置锁定", subtitle: "开启后悬浮窗不可拖拽移动", isOn: $windowLock)
                .onAppear {
                    windowLock = PreferencesManager.shared.windowLock
                }
                .onChange(of: windowLock) { newValue in
                    PreferencesManager.shared.setWindowLock(newValue)
                    QuiteNoteNotification.post(.windowLockChanged, object: newValue)
                }

            ToggleRow(title: "动效开关", subtitle: "开启/关闭窗口淡入淡出动画", isOn: $animationsEnabled)
                .onAppear {
                    animationsEnabled = PreferencesManager.shared.animationsEnabled
                }
                .onChange(of: animationsEnabled) { newValue in
                    PreferencesManager.shared.setAnimationsEnabled(newValue)
                    QuiteNoteNotification.post(.animationsEnabledChanged, object: newValue)
                }

            // 音效与反馈（动效开关下面；全部即时写入，没有保存按钮）
            SoundFeedbackSection()

            ToggleRow(title: "记忆位置", subtitle: "开启后记住并恢复窗口上次的位置", isOn: $rememberWindowPosition)
                .onAppear {
                    rememberWindowPosition = PreferencesManager.shared.rememberWindowPosition
                }
                .onChange(of: rememberWindowPosition) { newValue in
                    PreferencesManager.shared.setRememberWindowPosition(newValue)
                }
        }
    }

    /// 注册被系统挂起（.requiresApproval）时的引导行：去登录项列表放行
    private var loginItemApprovalHint: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("待系统确认").font(.system(size: 14, weight: .medium)).foregroundColor(.themeTextPrimary)
                Text("需在「系统设置 → 通用 → 登录项」中允许 QuiteNote").font(.system(size: 10)).foregroundColor(.themeYellow500)
            }
            Spacer()
            Button(action: openLoginItemsSettings) {
                Text("打开设置")
                    .font(.themeCaption)
                    .fontWeight(.medium)
                    .foregroundColor(.themeBlue400)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.themeBlue500.opacity(0.15))
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
        }
        .padding(16)
        .background(Color.themeHoverLight)
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.themeBorderSubtle).allowsHitTesting(false))
    }

    private func openLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// 「音效与反馈」小节：启用开关 / 音量 / 「复制时响」开关 / 各效果试听，全部即时写入。
///
/// 音量滑杆和「试听」放在同一张卡片里——调完音量顺手点一下就能听到效果，不用来回找。
/// 关掉「启用音效」后音量和试听一并置灰；「复制」的试听还受「复制时响」控制（关着时本来就不播）。
private struct SoundFeedbackSection: View {
    @State private var enabled = true
    @State private var volume = PreferencesManager.defaultSoundVolume
    @State private var copyEnabled = true

    /// 试听项：图标 + 短名（顺序即显示顺序）
    private struct PreviewItem {
        let effect: SoundEffectManager.Effect
        let icon: IconName
        let label: String
    }

    private static let previewItems: [PreviewItem] = [
        PreviewItem(effect: .capture, icon: .copy, label: "复制"),
        PreviewItem(effect: .paste, icon: .clipboardPaste, label: "粘贴"),
        PreviewItem(effect: .save, icon: .save, label: "保存"),
        PreviewItem(effect: .shutter, icon: .camera, label: "快门"),
        PreviewItem(effect: .recordStart, icon: .circleDot, label: "开始录制"),
        PreviewItem(effect: .recordStop, icon: .circleStop, label: "停止录制"),
        PreviewItem(effect: .error, icon: .circleX, label: "错误"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle

            ToggleRow(title: "启用音效", subtitle: "复制、粘贴、保存、截图、录屏的开始与结束、出错时播放提示音；录屏期间自动静音", isOn: $enabled)
                .onChange(of: enabled) { newValue in
                    // onAppear 回填也会经过这里：值没变就不写、不落日志
                    guard newValue != PreferencesManager.shared.soundEnabled else { return }
                    PreferencesManager.shared.setSoundEnabled(newValue)
                }

            volumeAndPreviewCard

            // 总开关关着时「复制时响」没有意义：一并禁用压暗，开关状态原样保留
            ToggleRow(title: "复制时响", subtitle: "⌘C 复制的内容被记进剪贴板历史时响一声", isOn: $copyEnabled)
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)
                .onChange(of: copyEnabled) { newValue in
                    guard newValue != PreferencesManager.shared.soundCopyEnabled else { return }
                    PreferencesManager.shared.setSoundCopyEnabled(newValue)
                }
        }
        .onAppear {
            let prefs = PreferencesManager.shared
            enabled = prefs.soundEnabled
            volume = prefs.soundVolume
            copyEnabled = prefs.soundCopyEnabled
        }
    }

    private var sectionTitle: some View {
        Text("音效与反馈")
            .font(.themeCaptionSmall)
            .fontWeight(.bold)
            .foregroundColor(.themeTextSecondary)
            .tracking(1)
            .padding(.leading, 4)
    }

    /// 音量滑杆 + 试听。关闭音效时整体置灰禁用
    private var volumeAndPreviewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                LucideView(name: .volume2, size: 12, color: enabled ? .themeTextSecondary : .themeGray500)
                Text("音量")
                    .font(.themeCaption)
                    .foregroundColor(enabled ? .themeTextSecondary : .themeGray500)
                NativeSlider(value: $volume, range: 0...1) { PreferencesManager.shared.setSoundVolume($0) }
                    .frame(minWidth: 120, maxWidth: .infinity)
                    .frame(height: 16)
                    .disabled(!enabled)
                    // NSSlider 禁用后旋钮仍然偏亮，再压一层不透明度让禁用态一眼可辨
                    .opacity(enabled ? 1 : 0.5)
                Text("\(Int((volume * 100).rounded()))%")
                    .font(.themeMono)
                    .monospacedDigit()
                    .foregroundColor(enabled ? .themeBlue400 : .themeGray500)
                    .frame(width: 40, alignment: .trailing)
            }

            HStack(alignment: .top, spacing: 10) {
                // 标签对齐第一行试听按钮的中线（按钮高约 22pt）
                HStack(spacing: 6) {
                    LucideView(name: .play, size: 12, color: enabled ? .themeTextSecondary : .themeGray500)
                    Text("试听")
                        .font(.themeCaption)
                        .foregroundColor(enabled ? .themeTextSecondary : .themeGray500)
                }
                .padding(.top, 4)
                // 固定 4 个弹性列：7 个按钮稳定排成 4 + 3 两行并撑满卡片宽度。
                //（.adaptive 列在 HStack 里撑不开，离屏渲染实测只排出 2 列、右侧全空）
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4),
                    alignment: .leading,
                    spacing: 6
                ) {
                    ForEach(Self.previewItems, id: \.effect) { item in
                        previewChip(item)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .background(Color.themeHoverLight)
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.themeBorderSubtle).allowsHitTesting(false))
    }

    /// 单个效果的试听按钮：点一下播一下；不可用（音效关着 / 「复制时响」关着）时置灰禁用
    private func previewChip(_ item: PreviewItem) -> some View {
        let active = enabled && (item.effect != .capture || copyEnabled)
        return Button(action: {
            SoundEffectManager.shared.play(item.effect)
        }) {
            HStack(spacing: 4) {
                LucideView(name: item.icon, size: 12, color: active ? .themeTextSecondary : .themeGray500)
                Text(item.label).font(.themeCaption)
            }
            .foregroundColor(active ? .themeTextSecondary : .themeGray500)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity)
            .background(active ? Color.themeHoverMedium : Color.themeWhite5)
            .cornerRadius(6)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.themeBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .disabled(!active)
    }
}
