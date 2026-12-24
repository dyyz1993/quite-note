import SwiftUI

/// 工具栏按钮 hover tooltip：常驻悬浮在按钮正上方（鼠标移开才消失，不自动关闭）。
/// tooltip 作为按钮自身 overlay 渲染（top 对齐 + 上移），天然跟随按钮位置，无需坐标换算；
/// allowsHitTesting(false) 保证 tooltip 不拦截鼠标（否则会遮挡按钮导致 hover 丢失、闪烁）。
private struct ToolbarHoverTooltip: ViewModifier {
    let text: String
    @Binding var tooltipText: String
    @Binding var showTooltip: Bool

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if showTooltip && tooltipText == text {
                    Text(text)
                        .font(.system(size: 11))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.themeBlack50)
                        .foregroundColor(.white)
                        .cornerRadius(4)
                        .fixedSize()
                        .offset(y: -24)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .onHover { hovering in
                if hovering {
                    tooltipText = text
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showTooltip = true
                    }
                } else {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showTooltip = false
                    }
                }
            }
    }
}

private enum RecordingAudioPreset: CaseIterable, Identifiable {
    case demo, voiceover, meeting, silent

    var id: Self { self }
    var title: String {
        switch self {
        case .demo: return "操作演示"
        case .voiceover: return "口播教程"
        case .meeting: return "会议解说"
        case .silent: return "静音录屏"
        }
    }
    var icon: String {
        switch self {
        case .demo: return "speaker.wave.2.fill"
        case .voiceover: return "mic.fill"
        case .meeting: return "person.2.fill"
        case .silent: return "speaker.slash.fill"
        }
    }
    var systemAudio: Bool { self == .demo || self == .meeting }
    var microphone: Bool { self == .voiceover || self == .meeting }
}

/// V2 标注工具栏 - 完整的 11 种标注工具（精致的浮动子工具栏设计）
struct V2AnnotationToolbar: View {
    @ObservedObject var stateManager: V2PrimaryScreenStateManager

    /// 父层（V2FloatingToolbar）算好的展开层 offset（本视图 ZStack 局部坐标）。
    /// 展开动作闭包里同步上报规格、父层算好回传，同一渲染事务更新，无中间帧。
    struct ExpansionPlacements {
        let subToolbar: CGSize?
        let audioPicker: CGSize?
    }

    var expansionPlacements: ExpansionPlacements
    /// 展开状态变化时向父层上报展开层规格（尺寸/锚点/挂载位），父层据此做 union clamp
    var onExpansionChange: (ScreenshotToolbarLayout.Specs) -> Void

    private let colors: [Color] = [.red, .yellow, .green, .blue, .white, .black]
    @State private var expandedGroup: AnnotationToolGroup? = nil
    /// 录制音频快选弹层（▾）：两路独立开关，写入 PreferencesManager 与设置页共用
    @State private var showAudioPicker = false
    /// 音频弹层实测尺寸（探针回填；宽固定 240，高度用于贴底翻转判断，实测前用保守估算）
    @State private var audioPickerSize: CGSize? = nil
    @State private var audioSystem = PreferencesManager.shared.recordingSystemAudio
    @State private var audioMicrophone = PreferencesManager.shared.recordingMicrophone
    @State private var cursorMode: V2RecordingCursorMode =
        V2RecordingCursorMode(rawValue: PreferencesManager.shared.recordingCursorMode) ?? .keep
    // P2.1: 自定义 tooltip 状态（tooltip 由每个按钮的 overlay 自渲染）
    @State private var tooltipText: String = ""
    @State private var showTooltip: Bool = false

    var body: some View {
        ZStack(alignment: .top) {
            // 1. 子工具栏（水平中心锚定被点击的一级工具组按钮，悬浮主栏上方；边界冲突由父层布局最小让位）
            if let group = expandedGroup,
               let tools = getSubTools(for: group), tools.count > 1,
               let offset = expansionPlacements.subToolbar {
                subToolbar(for: tools)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .offset(offset)
                    .onHover { hovering in
                        stateManager.isMouseOverUI = hovering
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            // 2. 主工具栏
            mainToolbarContent

            // 3. 音频快选弹层（右对齐主栏、悬浮下方；贴底放不下时由父层布局翻转到主栏上方）
            if showAudioPicker, let offset = expansionPlacements.audioPicker {
                audioPickerPopover
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { audioPickerSizeUpdated(geo.size) }
                                .onChange(of: geo.size) { audioPickerSizeUpdated($0) }
                        }
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .offset(offset)
                    .onHover { hovering in
                        stateManager.isMouseOverUI = hovering
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: expandedGroup)
        // 不设 maxWidth：内容理想宽 >上限时 frame 会按上限报告布局尺寸（fixedSize 只影响
        // 渲染不改变 frame 报告值），GeometryReader 就会量到被钳的假宽度，主栏 clamp 随之
        // 失真、右尾按钮实际溢出屏幕（2026-10-21 xyz-mac 实锤：size+color 组合 ~750pt）。
        // 主栏宽度交给内容自适应，出界保护由 V2FloatingToolbar 的纯函数 clamp 负责。
        .onAppear { syncExpansionSpecs() }
    }

    private var mainToolbarContent: some View {
        HStack(spacing: 12) {
            toolSelectionGroup
            
            if stateManager.selectedTool.supportsColor {
                colorSelectionGroup
            }
            
            if stateManager.selectedTool.supportsSize {
                sizeSelectionGroup
            }
            
            // ✨ 新增：放大镜倍率调节
            if stateManager.selectedTool == .magnifier || (stateManager.selectedTool == .cursor && isSelectedElementMagnifier) {
                magnifierScaleGroup
            }
            
            Divider().frame(height: 24).background(Color.themeOverlayDivider)
            actionButtonsGroup
            Divider().frame(width: 1, height: 24).background(Color.themeOverlayDivider)

            // OCR 文字识别按钮：对选区最终图跑本地 Vision 识别
            Button(action: {
                NotificationCenter.default.post(name: NSNotification.Name("OCRScreenshot"), object: nil)
            }) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(
                            colors: [Color.indigo.opacity(0.8), Color.indigo],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        .frame(width: 34, height: 34)

                    Image(systemName: "doc.text.viewfinder")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                }
            }
            .buttonStyle(.plain)
            .modifier(ToolbarHoverTooltip(text: "文字识别 (⌘O)", tooltipText: $tooltipText, showTooltip: $showTooltip))

            // P3.3: 保存按钮 (Command+S) - 使用 SF Symbols
            Button(action: {
                NotificationCenter.default.post(name: NSNotification.Name("SaveScreenshot"), object: nil)
            }) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(
                            colors: [Color.themeOverlaySelected, Color.blue],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        .frame(width: 34, height: 34)

                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                }
            }
            .buttonStyle(.plain)
            .modifier(ToolbarHoverTooltip(text: "保存文件并复制路径 (⌘S)", tooltipText: $tooltipText, showTooltip: $showTooltip))

            // P3.3: 复制按钮 (Command+C) - 使用 SF Symbols
            Button(action: {
                NotificationCenter.default.post(name: NSNotification.Name("CopyScreenshot"), object: nil)
            }) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(
                            colors: [Color.green.opacity(0.8), Color.green],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        .frame(width: 34, height: 34)

                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                }
            }
            .buttonStyle(.plain)
            .modifier(ToolbarHoverTooltip(text: "复制到剪贴板 (⌘C)", tooltipText: $tooltipText, showTooltip: $showTooltip))

            // 区域录屏按钮：退出截图会话，对当前选区开始实时录制 (Command+R)
            Button(action: {
                NotificationCenter.default.post(name: NSNotification.Name("RecordScreenshot"), object: nil)
            }) {
                ZStack {
                    Circle()
                        .fill(Color.themeWhite30)
                        .frame(width: 34, height: 34)

                    Circle()
                        .fill(Color.themeRed500)
                        .frame(width: 14, height: 14)
                }
            }
            .buttonStyle(.plain)
            .modifier(ToolbarHoverTooltip(text: "录制视频 (⌘R)", tooltipText: $tooltipText, showTooltip: $showTooltip))

            // 滚动截图按钮：退出截图会话，对当前选区开始拼接滚动内容（#258）。
            // 只在 macOS 14+ 显示——采集用的 ScreenCaptureKit 接口是 14 起才有的
            if #available(macOS 14.0, *) {
                Button(action: {
                    NotificationCenter.default.post(name: NSNotification.Name("ScrollCaptureScreenshot"), object: nil)
                }) {
                    ZStack {
                        Circle()
                            .fill(Color.themeWhite30)
                            .frame(width: 34, height: 34)
                        LucideView(name: .scroll, size: 15, color: .themeBlue600)
                    }
                }
                .buttonStyle(.plain)
                .modifier(ToolbarHoverTooltip(text: "滚动截图 (⌘L)", tooltipText: $tooltipText, showTooltip: $showTooltip))
            }

            // 音频快选 ▾：选择本次录制的音频来源（两路独立开关，与设置页共用存储）
            Button(action: {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showAudioPicker.toggle()
                }
                syncExpansionSpecs()
            }) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(audioSystem || audioMicrophone ? .themeStatusSuccess : .white.opacity(0.55))
                    .frame(width: 16, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(ToolbarHoverTooltip(text: "录制音频：\(audioDescription)", tooltipText: $tooltipText, showTooltip: $showTooltip))

            // 用户反馈入口（刻意低调：小号半透明图标收在工具栏末尾，不与主操作抢占视觉——产品决策见 AGENTS.md）
            Button(action: {
                NotificationCenter.default.post(name: NSNotification.Name("FeedbackScreenshot"), object: nil)
            }) {
                Image(systemName: "ladybug.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.4))
                    .frame(width: 22, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(ToolbarHoverTooltip(text: "反馈问题（自动附带当前截图）", tooltipText: $tooltipText, showTooltip: $showTooltip))
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.themeOverlayGlassOuter)
        )
    }

    private var sizeSelectionGroup: some View {
        Group {
            Divider().frame(height: 24).background(Color.themeBorderSubtle)
            V2SizeDragControl(stateManager: stateManager)
        }
    }

    private var magnifierScaleGroup: some View {
        Group {
            Divider().frame(height: 24).background(Color.themeBorderSubtle)
            V2MagnifierScaleControl(stateManager: stateManager)
        }
    }

    private var isSelectedElementMagnifier: Bool {
        if let id = stateManager.selectedElementId,
           let element = stateManager.elements.first(where: { $0.id == id }) {
            return element.tool == .magnifier
        }
        return false
    }

    private var toolSelectionGroup: some View {
        HStack(spacing: 4) {
            ForEach(AnnotationToolGroup.allCases, id: \.self) { group in
                groupButton(group)
            }
        }
        .padding(4)
        .background(Color.themeOverlayGlassInner)
        .cornerRadius(8)
    }

    private var colorSelectionGroup: some View {
        Group {
            Divider().frame(height: 24).background(Color.themeOverlayDivider)

            HStack(spacing: 6) {
                ForEach(colors, id: \.self) { color in
                    colorButton(color)
                }
            }
            .padding(6)
            .background(Color.themeOverlayGlassInner)
            .cornerRadius(8)
        }
    }

    private func colorButton(_ color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: 18, height: 18)
            .overlay(
                Circle()
                    .stroke(Color.white, lineWidth: stateManager.selectedColor == color ? 2 : 0)
            )
            .onTapGesture {
                stateManager.selectedColor = color
            }
    }

    private var actionButtonsGroup: some View {
        HStack(spacing: 8) {
            actionButton(icon: .rotateCcw, action: { stateManager.undoLastElement() }, tooltip: "撤销")
            // 走 deleteSelectedElement 而不是直接改数组：删的正好是编辑中的文字时，
            // Esc 热键（6001）要跟着卸，否则之后的 Esc 全被它截走、退不出截图
            actionButton(icon: .trash2, action: { stateManager.deleteSelectedElement() }, tooltip: "删除选中")
            actionButton(icon: .trash, action: { stateManager.clearElements() }, tooltip: "清空全部")
        }
    }

    /// 子工具栏（视觉与主栏工具组一致：半透明黑底 + 选中蓝底 + 未选中透明）
    private func subToolbar(for tools: [AnnotationTool]) -> some View {
        HStack(spacing: 4) {
            ForEach(tools, id: \.self) { tool in
                Button(action: {
                    stateManager.updateTool(tool)
                    AnnotationSettings.shared.setLastTool(tool)

                    // ✨ 选择标注工具时自动进入编辑模式
                    if tool != .cursor {
                        stateManager.setEditing(true)
                    }

                    expandedGroup = nil // 选中后关闭
                    syncExpansionSpecs()
                }) {
                    Group {
                        if tool == .dashedLine {
                            AnyView(dashedLineGlyph(size: 16, color: stateManager.selectedTool == tool ? .white : Color.themeOverlayIconMuted))
                        } else {
                            AnyView(LucideView(
                                name: IconName(rawValue: tool.rawValue) ?? .penTool,
                                size: 16,
                                color: stateManager.selectedTool == tool ? .white : Color.themeOverlayIconMuted
                            ))
                        }
                    }
                    .frame(width: 30, height: 30)
                    .background(stateManager.selectedTool == tool ? Color.themeOverlaySelected : Color.clear)
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.themeOverlayGlassInner)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.themeOverlayGlassOuter)
                )
        )
    }

    private func getSubTools(for group: AnnotationToolGroup) -> [AnnotationTool]? {
        let tools = AnnotationTool.allCases.filter { $0.group == group }
        return tools.count > 1 ? tools : nil
    }

    // MARK: - 展开层规格上报（在展开状态变更的同一动作闭包内调用，不经 onChange/PreferenceKey 探测布局）

    private func syncExpansionSpecs() {
        var sub: ScreenshotToolbarLayout.Expansion?
        if let group = expandedGroup, let tools = getSubTools(for: group), tools.count > 1 {
            let index = AnnotationToolGroup.allCases.firstIndex(of: group) ?? 0
            sub = ScreenshotToolbarLayout.Expansion(
                size: ScreenshotToolbarLayout.subToolbarSize(toolCount: tools.count),
                anchor: .buttonCenter(xInMain: ScreenshotToolbarLayout.primaryButtonCenterX(groupIndex: index)),
                attachY: ScreenshotToolbarLayout.FixedGeometry.subToolbarAttachY
            )
        }

        var audio: ScreenshotToolbarLayout.Expansion?
        if showAudioPicker {
            audio = ScreenshotToolbarLayout.Expansion(
                size: audioPickerSize ?? CGSize(width: 240, height: 320), // 实测前的保守估算
                anchor: .mainTrailing,
                attachY: ScreenshotToolbarLayout.FixedGeometry.audioPickerAttachY
            )
        }

        onExpansionChange(ScreenshotToolbarLayout.Specs(subToolbar: sub, audioPicker: audio))
    }

    /// 弹层尺寸探针回填：尺寸与位置无关（宽固定 240），收敛后不再触发；
    /// 实测高度修正首开时的保守估算，避免贴底翻转判断失真
    private func audioPickerSizeUpdated(_ size: CGSize) {
        guard size != audioPickerSize else { return }
        audioPickerSize = size
        if showAudioPicker { syncExpansionSpecs() }
    }

    /// 虚线工具的自绘示意小图：Lucide 无贴切的虚线图标，slash 会被误读为笔画工具。
    /// contentShape(Rectangle()) 必须有：纯 stroke 的 Path 不构成点击区域，
    /// 没有它整个按钮只有 2pt 细线可点、其余穿透（2026-10-22 E2E 实锤）。
    private func dashedLineGlyph(size: CGFloat, color: Color) -> some View {
        Path { p in
            p.move(to: CGPoint(x: 3, y: size / 2))
            p.addLine(to: CGPoint(x: size - 3, y: size / 2))
        }
        .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4.5, 3.5]))
        .foregroundColor(color)
        .frame(width: size, height: size)
        .contentShape(Rectangle())
    }

    /// 工具组按钮
    @ViewBuilder
    private func groupButton(_ group: AnnotationToolGroup) -> some View {
        let tools = AnnotationTool.allCases.filter { $0.group == group }
        let isSelected = stateManager.selectedTool.group == group
        let lastTool = AnnotationSettings.shared.getLastTool(for: group)

        Button(action: {
            stateManager.updateTool(lastTool)
            AnnotationSettings.shared.setLastTool(lastTool)

            // ✨ 选择标注工具时自动进入编辑模式
            if lastTool != .cursor {
                stateManager.setEditing(true)
            }

            if tools.count > 1 {
                if isSelected && expandedGroup == group {
                    expandedGroup = nil
                } else {
                    expandedGroup = group
                }
            } else {
                expandedGroup = nil
            }
            syncExpansionSpecs()
        }) {
            Group {
                let shown = isSelected ? stateManager.selectedTool : lastTool
                if shown == .dashedLine {
                    AnyView(dashedLineGlyph(size: 18, color: isSelected ? .white : .white.opacity(0.5)))
                } else {
                    AnyView(LucideView(
                        name: IconName(rawValue: shown.rawValue) ?? .penTool,
                        size: 18,
                        color: isSelected ? .white : .white.opacity(0.5)
                    ))
                }
            }
            .frame(width: 34, height: 34)
            .background(isSelected ? Color.themeOverlaySelected : Color.clear)
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
    }

    /// P2.1: 操作按钮 - 常驻 tooltip 悬浮在按钮正上方
    private func actionButton(icon: IconName, action: @escaping () -> Void, tooltip: String, primary: Bool = false) -> some View {
        Button(action: action) {
            LucideView(name: icon, size: 18, color: .white)
                .frame(width: 34, height: 34)
                .background(primary ? Color.themeOverlaySelected : Color.clear)
                .cornerRadius(8)
        }
        .buttonStyle(.plain)
        .modifier(ToolbarHoverTooltip(text: tooltip, tooltipText: $tooltipText, showTooltip: $showTooltip))
    }

    // MARK: - 录制音频快选

    private var audioDescription: String {
        switch (audioSystem, audioMicrophone) {
        case (true, true): return "系统声 + 麦克风"
        case (true, false): return "仅系统声"
        case (false, true): return "仅麦克风（口播）"
        case (false, false): return "无声"
        }
    }

    /// ▾ 弹层：录制前配置（音频两开关 + 鼠标模式）；写入偏好即长期记忆
    private var audioPickerPopover: some View {
        VStack(alignment: .leading, spacing: ThemeSpacing.px1.rawValue + 2) {
            Text("本次录制配置（会被记住）")
                .font(.themeCaption)
                .foregroundColor(.themeTextTertiary)

            Text("快速预设")
                .font(.themeCaptionSmall)
                .foregroundColor(.themeTextTertiary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(RecordingAudioPreset.allCases) { preset in
                    presetButton(preset)
                }
            }

            audioToggleRow(isOn: $audioSystem,
                           icon: "speaker.wave.2.fill",
                           title: "系统声音",
                           subtitle: "电脑播放的")

            audioToggleRow(isOn: $audioMicrophone,
                           icon: "mic.fill",
                           title: "麦克风",
                           subtitle: "口播解说")

            Divider().frame(height: 1).background(Color.themeBorderSubtle)

            // 鼠标模式：保留 / 隐藏 / 点击高亮（高亮 macOS 15+）
            HStack(spacing: ThemeSpacing.px2.rawValue) {
                Text("鼠标")
                    .font(.themeBody)
                    .foregroundColor(.themeTextPrimary)
                Spacer()
                Picker("", selection: Binding(
                    get: { cursorMode },
                    set: { newValue in
                        cursorMode = newValue
                        PreferencesManager.shared.setRecordingCursorMode(newValue)
                    })) {
                    ForEach(V2RecordingCursorMode.allCases, id: \.self) { mode in
                        Text(mode.localizedName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
            }
            .padding(.vertical, ThemeSpacing.px1.rawValue)

            HStack(spacing: ThemeSpacing.px2.rawValue) {
                Text("倒计时")
                    .font(.themeBody)
                    .foregroundColor(.themeTextPrimary)
                Spacer()
                Picker("", selection: Binding(
                    get: { PreferencesManager.shared.recordingCountdownSeconds },
                    set: { PreferencesManager.shared.setRecordingCountdownSeconds($0) })) {
                    Text("关闭").tag(0)
                    Text("3 秒").tag(3)
                    Text("5 秒").tag(5)
                }
                .pickerStyle(.menu)
                .controlSize(.small)
            }

            Text("口播=只勾麦克风 · 会议=都勾 · 演示=只勾系统声")
                .font(.themeCaptionSmall)
                .foregroundColor(.themeTextTertiary)
        }
        .padding(ThemeSpacing.px3.rawValue)
        .frame(width: 240, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: ThemeRadius.lg.rawValue)
                .fill(Color.themeGray900.opacity(0.97))
                .overlay(
                    RoundedRectangle(cornerRadius: ThemeRadius.lg.rawValue)
                        .stroke(Color.themeBorderSubtle, lineWidth: 1)
                )
        )
        .onDisappear {
            // 弹层收起时把选择持久化（与设置页同一个存储）
            PreferencesManager.shared.setRecordingSystemAudio(audioSystem)
            PreferencesManager.shared.setRecordingMicrophone(audioMicrophone)
        }
    }

    private func presetButton(_ preset: RecordingAudioPreset) -> some View {
        let selected = audioSystem == preset.systemAudio && audioMicrophone == preset.microphone
        return Button(action: {
            audioSystem = preset.systemAudio
            audioMicrophone = preset.microphone
            PreferencesManager.shared.setRecordingSystemAudio(audioSystem)
            PreferencesManager.shared.setRecordingMicrophone(audioMicrophone)
        }) {
            HStack(spacing: 5) {
                Image(systemName: preset.icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(preset.title)
                    .font(.themeCaptionSmall)
                    .lineLimit(1)
            }
            .foregroundColor(selected ? .white : .themeTextSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: ThemeRadius.sm.rawValue)
                    .fill(selected ? Color.themeOverlaySelected : Color.themeGray700)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ThemeRadius.sm.rawValue)
                    .stroke(selected ? Color.themeBlue400 : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help(preset.title)
    }

    private func audioToggleRow(isOn: Binding<Bool>, icon: String, title: String, subtitle: String) -> some View {
        Button(action: {
            isOn.wrappedValue.toggle()
            PreferencesManager.shared.setRecordingSystemAudio(audioSystem)
            PreferencesManager.shared.setRecordingMicrophone(audioMicrophone)
        }) {
            HStack(spacing: ThemeSpacing.px2.rawValue + 2) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundColor(isOn.wrappedValue ? .themeStatusSuccess : .themeTextTertiary)
                    .frame(width: 16)
                Text(title)
                    .font(.themeBody)
                    .foregroundColor(.themeTextPrimary)
                Text(subtitle)
                    .font(.themeCaption)
                    .foregroundColor(.themeTextTertiary)
                Spacer()
                // 自绘勾选框（与主题一致的极简样式）
                ZStack {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(isOn.wrappedValue ? Color.themeStatusSuccess : Color.themeBorderSubtle, lineWidth: 1.5)
                        .frame(width: 16, height: 16)
                    if isOn.wrappedValue {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.themeStatusSuccess)
                    }
                }
            }
            .padding(.vertical, ThemeSpacing.px1.rawValue)
            .padding(.horizontal, ThemeSpacing.px1.rawValue + 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
