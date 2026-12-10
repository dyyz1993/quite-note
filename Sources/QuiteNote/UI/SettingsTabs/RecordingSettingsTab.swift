import SwiftUI

/// 录屏设置标签页：两路音频独立开关（与截图工具栏 ⏺ 旁的 ▾ 快选共用同一存储）
struct RecordingSettingsTab: View {
    @ObservedObject private var prefs = PreferencesManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            audioSection
        }
    }

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("音频", icon: .video)

            settingRow(
                title: "录制系统声音",
                subtitle: "电脑播放的声音（音乐、会议对方声音），免驱动内录，推荐开启",
                isOn: Binding(
                    get: { prefs.recordingSystemAudio },
                    set: { prefs.setRecordingSystemAudio($0) }))

            settingRow(
                title: "录制麦克风",
                subtitle: "录自己的解说（口播）。首次开启需要麦克风权限；会拾到扬声器声音，口播建议只开这一路",
                isOn: Binding(
                    get: { prefs.recordingMicrophone },
                    set: { prefs.setRecordingMicrophone($0) }))

            // 鼠标模式（与工具栏 ▾ 弹层共用存储）
            HStack(alignment: .top, spacing: ThemeSpacing.px3.rawValue) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("鼠标呈现")
                        .font(.themeBody)
                        .foregroundColor(.themeTextPrimary)
                    Text("录教程建议隐藏或点击高亮（高亮需 macOS 15+，旧系统自动回退保留）")
                        .font(.themeCaption)
                        .foregroundColor(.themeTextTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Picker("", selection: Binding(
                    get: { V2RecordingCursorMode(rawValue: prefs.recordingCursorMode) ?? .keep },
                    set: { prefs.setRecordingCursorMode($0) })) {
                    ForEach(V2RecordingCursorMode.allCases, id: \.self) { mode in
                        Text(mode.localizedName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 170)
                .controlSize(.small)
            }
            .padding(.vertical, ThemeSpacing.px1.rawValue + 2)

            HStack(alignment: .top, spacing: ThemeSpacing.px3.rawValue) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("开始倒计时")
                        .font(.themeBody)
                        .foregroundColor(.themeTextPrimary)
                    Text("给自己一点准备时间；倒计时期间不会录入画面")
                        .font(.themeCaption)
                        .foregroundColor(.themeTextTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Picker("", selection: Binding(
                    get: { prefs.recordingCountdownSeconds },
                    set: { prefs.setRecordingCountdownSeconds($0) })) {
                    Text("关闭").tag(0)
                    Text("3 秒").tag(3)
                    Text("5 秒").tag(5)
                }
                .pickerStyle(.menu)
                .controlSize(.small)
            }
            .padding(.vertical, ThemeSpacing.px1.rawValue + 2)

            sectionHeader("GIF", icon: .image)

            HStack(alignment: .top, spacing: ThemeSpacing.px3.rawValue) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("GIF 帧率 / 宽度")
                        .font(.themeBody)
                        .foregroundColor(.themeTextPrimary)
                    Text("录完在结果条上点「GIF」就按这组档位转，转好自动进剪贴板。超过 60 秒的录屏不转，先在快剪里剪短")
                        .font(.themeCaption)
                        .foregroundColor(.themeTextTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Picker("", selection: Binding(
                    get: { prefs.recordingGIFFrameRate },
                    set: { prefs.setRecordingGIFFrameRate($0) })) {
                    ForEach(V2GIFExporter.frameRates, id: \.self) { rate in
                        Text("\(Int(rate)) 帧").tag(rate)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 120)
                .controlSize(.small)
                Picker("", selection: Binding(
                    get: { prefs.recordingGIFMaxWidth },
                    set: { prefs.setRecordingGIFMaxWidth($0) })) {
                    ForEach(V2GIFExporter.maxWidths, id: \.self) { width in
                        Text("\(width)px").tag(width)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                .controlSize(.small)
            }
            .padding(.vertical, ThemeSpacing.px1.rawValue + 2)

            settingRow(
                title: "录完直接打开快剪",
                subtitle: "默认录完只在原位出一条结果条（视频已进剪贴板，不抢前台），要剪再点「快剪」；打开后一停就弹出快剪窗口",
                isOn: Binding(
                    get: { prefs.recordingOpenEditorAfterStop },
                    set: { prefs.setRecordingOpenEditorAfterStop($0) }))

            hintCard("两个开关独立组合：口播=只开麦克风 · 会议解说=都开 · 操作演示=只开系统声 · 都关=无声录制。截图工具栏 ⏺ 旁的 ▾ 可在每次录制前临时切换（会被记住）；录制中也能在控制条上随时开关，关着的那段是静音、成片不缺帧。")

            hintCard("GIF 发聊天框 / 文档插图最常用，但体积大：15 帧、640px 时一段 10 秒的录屏大约 1 MB；嫌大就降到 10 帧 / 480px。转出来超过 20 MB 会自动降一档重转。")

            hintCard("录制中的热键（也写在控制条的按钮上）：⌥⌘. 停止 · ⌥⌘, 暂停 / 继续 · ⌥⌘⌫ 连按两次取消。只在录制进行中生效。控制条挡住要演示的画面时，拖左边的抓手挪开（位置会记住；连按两下抓手回到自动位置）。")
        }
        .padding(ThemeSpacing.px4.rawValue)
        .background(Color.themeCard)
        .cornerRadius(ThemeRadius.lg.rawValue)
    }

    private func sectionHeader(_ title: String, icon: IconName) -> some View {
        HStack(spacing: ThemeSpacing.px2.rawValue) {
            LucideView(name: icon, size: 16, color: .themeBlue500)
            Text(title)
                .font(.themeH2)
                .foregroundColor(.themeTextPrimary)
        }
    }

    private func settingRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: ThemeSpacing.px3.rawValue) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.themeBody)
                    .foregroundColor(.themeTextPrimary)
                Text(subtitle)
                    .font(.themeCaption)
                    .foregroundColor(.themeTextTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
        }
        .padding(.vertical, ThemeSpacing.px1.rawValue + 2)
    }

    private func hintCard(_ text: String) -> some View {
        Text(text)
            .font(.themeCaption)
            .foregroundColor(.themeTextTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(ThemeSpacing.px3.rawValue)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ThemeRadius.md.rawValue)
                    .fill(Color.themeBlue500.opacity(0.08))
            )
    }
}
