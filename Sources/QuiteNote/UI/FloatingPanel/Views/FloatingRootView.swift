import SwiftUI
import AppKit
import Cocoa
import UniformTypeIdentifiers
import Combine

// MARK: - Keyboard Intercept View

/// 键盘事件拦截视图（AppKit 包装）
struct KeyboardInterceptViewRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = KeyboardInterceptView()
        view.autoresizingMask = [.width, .height]
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// 自定义 NSView 用于拦截键盘事件（特别是 ESC 键）
class KeyboardInterceptView: NSView {
    private var localMonitor: Any?

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()

        if window != nil {
            // 监听本地键盘事件（不要求成为第一响应者）
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if event.keyCode == 53 { // ESC key code
                    // ⭐ 关键修复：检查符号联想面板是否正在显示
                    // 如果符号面板可见，不拦截 ESC，让符号面板处理
                    if SymbolSuggestionPanelBridge.isPanelVisible {
                        print("[DEBUG AppKit] SymbolSuggestionPanel is visible, not intercepting ESC")
                        return event
                    }

                    // ⭐ 检查符号浏览器面板是否正在显示
                    if SymbolBrowserPanelManager.isPanelVisible {
                        print("[DEBUG AppKit] SymbolBrowserPanel is visible, not intercepting ESC")
                        return event
                    }

                    // 如果截图界面正在显示，不要拦截 ESC，让截图控制器处理
                    if !V2ScreenshotController.debugPanels.isEmpty {
                        return event
                    }

                    print("[DEBUG AppKit] ESC key detected via local monitor")
                    NotificationCenter.default.post(name: .escKeyPressed, object: nil)
                    return nil // 消费事件，不让其他控件处理
                }
                return event
            }
        } else {
            localMonitor = nil
        }
    }

    deinit {
        localMonitor = nil
    }
}

extension Notification.Name {
    static let escKeyPressed = Notification.Name("escKeyPressed")
}

/// 悬浮窗根视图
struct FloatingRootView: View {
    @ObservedObject var store: RecordStore
    @ObservedObject var heatmapVM: HeatmapViewModel
    @ObservedObject var bluetooth: BluetoothManager
    @ObservedObject var focus: WindowFocusProvider
    var onHoverChanged: ((Bool) -> Void)? = nil
    var onInteractionChanged: ((Bool) -> Void)? = nil
    var onClose: (() -> Void)? = nil
    var onMinimize: (() -> Void)? = nil
    @State private var showSettings = false
    @State private var settingsTab: String = "history"
    @ObservedObject private var updateVM = UpdateManager.shared
    /// 顶栏更新按钮的悬停卡（新版本 + 变更说明）
    @State private var updateHover = false
    @State private var updateHoverHideTask: DispatchWorkItem?
    @State private var expandedId: UUID? = nil
    @State private var searchTerm: String = ""
    @State private var searchResults: [Record] = [] // 缓存搜索结果
    @State private var isLoadingMore: Bool = false // 是否正在加载更多（发起侧防重入；"还有没有更多"的真值在 store.canLoadMoreRecords）
    @State private var isDroppingFiles: Bool = false // 是否正在拖入文件
    @State private var originalContentExpandedIds: Set<UUID> = [] // 跟踪展开原文的卡片 ID

    var body: some View {
        ZStack(alignment: .center) {
            // 键盘拦截层（最底层，不阻挡点击事件）
            KeyboardInterceptViewRepresentable()
                .allowsHitTesting(false)

            if focus.mode == .floatingBall {
                FloatingBallView(store: store, focus: focus)
                    .transition(.opacity) // 简化转换，移除复杂的 scale 转换以提升性能
                    .zIndex(1)
            } else {
                baseContentView
                    .background(Color.themeBackground.opacity(0.9))
                    .cornerRadius(16)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.themeBorder, lineWidth: 1).allowsHitTesting(false))
                    .shadow(color: Color.themeShadowHeavy, radius: 20, x: 0, y: 10)
                    // 注意：不加 scale/位移类过渡——过渡动画会让 NSHostingView 在
                    // macOS 26 上回写窗口尺寸引发约束循环闪退，形变期间内容切换保持瞬时
                    .transition(.opacity)
                    .zIndex(0)
            }
            
            // 统一确认对话框
            if let config = store.confirmConfig {
                UnifiedConfirmView(config: config) {
                    store.dismissConfirm()
                }
                .zIndex(100) // 确保在最顶层
            }

            // 全局图片预览层
            if let previewRecord = store.previewRecord {
                RecordThumbnailView(record: previewRecord, size: 200)
                    .background(Color.white)
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.themeBorder, lineWidth: 1)
                    )
                    .shadow(color: Color.themeShadowHeavy, radius: 10, x: 0, y: 4)
                    .position(x: store.previewLocation.x + store.previewOffset.width,
                              y: store.previewLocation.y + store.previewOffset.height)
                    .zIndex(2000) // 绝对最高层级
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    .allowsHitTesting(false) // 预览图不响应交互
            }
        }
        // 形变动效：scale/opacity 纯渲染 transform（安全——不触发布局重排，
        // 不触发 NSHostingView 尺寸回写）；换内容的瞬间仍在内容不可见时完成
        .scaleEffect(focus.morph.scale, anchor: focus.morph.anchor)
        .opacity(focus.morph.opacity)
        // 强制深色 scheme：本应用为固定深色主题，但卡片里的日期/来源应用/输入文字等
        // 依赖系统默认色的文本，在系统浅色外观下会解析成黑色（panel.appearance 会被
        // NSHostingView 覆盖，SwiftUI 层的 preferredColorScheme 才能可靠生效）
        .preferredColorScheme(.dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onHover { hovering in onHoverChanged?(hovering) }
        .simultaneousGesture(
            DragGesture(minimumDistance: 10, coordinateSpace: .local)
                .onChanged { _ in onInteractionChanged?(true) }
                .onEnded { _ in onInteractionChanged?(false) }
        )
        .allowsHitTesting(true)
        .onReceive(NotificationCenter.default.publisher(for: QuiteNoteNotification.showSettings.name)) { notification in
            // 响应显示设置界面的通知（可携带 userInfo["tab"] 直达指定标签页）
            showSettings = true
            settingsTab = (notification.userInfo?["tab"] as? String) ?? "history"
        }
        .onReceive(NotificationCenter.default.publisher(for: QuiteNoteNotification.expandRecord.name)) { notification in
            // 响应展开特定记录的通知
            if let recordId = notification.object as? UUID {
                expandedId = recordId
                showSettings = false // 确保不在设置界面
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: QuiteNoteNotification.quickEntrySearch.name)) { notification in
            // 外部入口（quitenote://search?q=…）要的搜索词：写进搜索框，下面的 onChange 会走防抖搜索
            if let query = notification.userInfo?["query"] as? String, !query.isEmpty {
                searchTerm = query
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .escKeyPressed)) { _ in
            print("[DEBUG] ESC notification received")
            // ESC键缩小到浮球或取消展开
            if expandedId != nil {
                expandedId = nil
            } else if showSettings {
                showSettings = false
            } else {
                print("[DEBUG] ESC calling onMinimize via notification")
                onMinimize?()
            }
        }
    }

    // MARK: - 子视图组件

    /// 基础内容视图，包含主要的布局结构
    /// 悬停卡的显隐调度：离开按钮后延迟一小段再隐藏，指针移进卡片会续住
    private func scheduleUpdateHover(_ hovering: Bool) {
        updateHoverHideTask?.cancel()
        guard hovering else {
            let task = DispatchWorkItem { [weak self] in self?.updateHover = false }
            updateHoverHideTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: task)
            return
        }
        updateHoverHideTask?.cancel()
        updateHover = true
    }

    private var baseContentView: some View {
        ZStack(alignment: .topTrailing) {
            HStack(spacing: 0) {
                // Left Sidebar (Activity)
                sidebarView

                // Right Main Content
                mainContentView
            }

            // Toast Overlay (Elevated to top level)
            toastOverlayView
        }
    }

    /// Toast 覆盖层视图
    @ViewBuilder
    private var toastOverlayView: some View {
        if let toast = store.toast {
            ToastView(message: toast)
                .padding(.top, 32)
                .padding(.trailing, 32)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(100)
        }
    }

    /// 左侧边栏视图
    private var sidebarView: some View {
        ZStack(alignment: .top) {
            Color.themePanel // 使用主题文件中的面板颜色
            // 移除了 WindowDragHandler() - 侧边栏不再支持窗口拖拽

            VStack(spacing: 4) {
                Spacer().frame(height: 52) // 顶部留空

                // 类型筛选按钮组
                SidebarFilterButton(type: .text, isSelected: store.filterType == .text) {
                    store.toggleFilterType(.text)
                }
                SidebarFilterButton(type: .url, isSelected: store.filterType == .url) {
                    store.toggleFilterType(.url)
                }
                SidebarFilterButton(type: .image, isSelected: store.filterType == .image) {
                    store.toggleFilterType(.image)
                }
                SidebarFilterButton(type: .screenshot, isSelected: store.filterType == .screenshot) {
                    store.toggleFilterType(.screenshot)
                }
                SidebarFilterButton(type: .file, isSelected: store.filterType == .file) {
                    store.toggleFilterType(.file)
                }
                SidebarFilterButton(type: .folder, isSelected: store.filterType == .folder) {
                    store.toggleFilterType(.folder)
                }
                SidebarFilterButton(type: .note, isSelected: store.filterType == .note) {
                    store.toggleFilterType(.note)
                }

                Spacer()

                // 热力图移至侧边栏底部
                HeatmapView(vm: heatmapVM)
                    .padding(.bottom, 20)
            }
        }
        .frame(width: 64) // 调整为固定 64px
        .zIndex(10)
        .overlay(Rectangle().frame(width: ThemeSpacing.border1, height: nil, alignment: .trailing).foregroundColor(Color.themeBorder).allowsHitTesting(false), alignment: .trailing)
    }

    /// 右侧主内容视图
    private var mainContentView: some View {
        ZStack {
            Color.themeBackground.opacity(0.9) // bg-gray-900/90

            VStack(spacing: 0) {
                headerView
                contentView
            }
        }
    }
    
    /// 头部视图
    private var headerView: some View {
        ZStack(alignment: .top) {
            // 原有内容
            HStack {
                // Window Controls (Custom Red Dot)
                HStack(spacing: ThemeSpacing.px2.rawValue) {
                    // Close (Red)
                    CloseButton(onClose: onClose)

                    // Minimize (Yellow)
                    ShrinkButton(onMinimize: onMinimize)
                }
                .padding(.leading, ThemeSpacing.px4.rawValue)

                Spacer()

                Text(showSettings ? "偏好设置" : L("panel.title", fallback: "Notes"))
                    .font(.themeH2) // 使用主题文件中的字体定义
                    .foregroundColor(.themeTextPrimary) // 使用主题文件中的文本颜色

                Spacer()

                // 有新版本时显示更新按钮（点击触发 Sparkle 更新流程）；
                // 下载 / 安装进行中变成圆环进度 + 百分比，不再响应点击
                if updateVM.updateAvailable {
                    Button(action: { UpdateManager.shared.checkForUpdates() }) {
                        UpdateProgressBadge(phase: updateVM.downloadPhase)
                    }
                    .buttonStyle(.plain)
                    .disabled(updateVM.downloadPhase.isActive)
                    .onHover { hovering in
                        scheduleUpdateHover(hovering)
                    }
                    .transition(.scale.combined(with: .opacity))
                }

                HoverButton(icon: .settings, size: 16, isActive: showSettings) {
                    settingsTab = "history"
                    withAnimation(.easeInOut(duration: ThemeDuration._300.rawValue)) { showSettings.toggle() }
                }
                .padding(.trailing, ThemeSpacing.px4.rawValue)
            }
            .frame(height: ThemeSpacing.h12.rawValue) // 使用主题文件中的高度定义
            .background(Color.themeBackground.opacity(0.5)) // bg-gray-900/50
            .overlay(Rectangle().frame(width: nil, height: ThemeSpacing.border1, alignment: .bottom).foregroundColor(Color.themeBorder).allowsHitTesting(false), alignment: .bottom)

            .overlay(alignment: .topTrailing) {
                if updateHover && updateVM.updateAvailable && updateVM.downloadPhase == .idle {
                    UpdateHoverCard(
                        currentVersion: updateVM.currentVersion,
                        availableVersion: updateVM.availableVersion ?? "",
                        notes: updateVM.availableReleaseNotes
                    )
                    .padding(.trailing, 12)
                    .offset(y: 44)
                    .transition(.opacity)
                    .onHover { hovering in
                        scheduleUpdateHover(hovering)
                    }
                }
            }

            // 拖拽手柄 - 只在顶部 24px 区域有效
            Color.clear
                .frame(height: 24)
                .contentShape(Rectangle())
                .background(WindowDragHandler())
                .allowsHitTesting(true)
        }
    }

    /// 内容视图
    @ViewBuilder
    private var contentView: some View {
        if showSettings {
            SettingsOverlayView(store: store, bluetooth: bluetooth, showSettings: $showSettings, initialTab: settingsTab)
                .transition(.slideRight) // 使用主题文件中的过渡动画
        } else {
            mainListView
        }
    }

    /// 主列表视图
    private var mainListView: some View {
        VStack(spacing: 0) {
            // Search Bar
            searchBarView

            // List Content
            listContentView

            // Bottom Status Bar
            statusBarView
        }
    }

    /// 搜索栏视图
    private var searchBarView: some View {
        EnhancedSearchBar(store: store, searchTerm: $searchTerm)
            .disabled(!focus.isKeyWindow)
    }

    /// 列表内容视图
    private var listContentView: some View {
        ZStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) { // spacing 设为 0，通过 padding 控制间距
                    if searchTerm.isEmpty {
                        if store.records.isEmpty {
                            emptyStateView
                        } else {
                            let filtered = store.filteredRecords()
                            let starred = filtered.filter { $0.starred }
                            let others = filtered.filter { !$0.starred }

                            // 收藏部分
                            if !starred.isEmpty {
                                Section(header: starredSectionHeader(count: starred.count)) {
                                    // 使用动画包裹收藏列表内容，根据收藏数量调整动画时间
                                    animatedStarredListView(starred: starred)
                                        .padding(.top, 4) // 增加与 Header 的间距
                                }
                            }

                            // 其他记录部分
                            if !others.isEmpty {
                                Section(header: !starred.isEmpty ? otherSectionHeader : nil) {
                                    listViewContent(items: others)
                                }
                            }
                            
                            if filtered.isEmpty {
                                emptyStateView
                            }

                            // 加载更多指示器（真值在 store：首屏/翻页落地后由 RecordStore 更新）
                            if store.canLoadMoreRecords {
                                loadMoreIndicatorView
                                    .onAppear {
                                        loadMoreRecords()
                                    }
                            }
                        }
                    } else {
                        let items = Array(searchResults.prefix(50))
                        if items.isEmpty {
                            emptyStateView
                        } else {
                            listViewContent(items: items)
                        }
                    }
                }
                .padding(16) // p-4
            }
            // 监听原文框布局完成，然后精确滚动
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("OriginalContentLayoutComplete"))) { notification in
                if let userInfo = notification.object as? [String: Any],
                   let recordIdString = userInfo["recordId"] as? String,
                   let recordId = UUID(uuidString: recordIdString),
                   let record = store.records.first(where: { $0.id == recordId }) {
                    // P1.2: 只对非图片类型执行滚动
                    if record.type != .screenshot && record.type != .image {
                        let originalContentId = "original-content-\(recordIdString)"
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo(originalContentId, anchor: .bottom)
                        }
                    }
                }
            }
            // 监听原文展开状态变化，更新间距
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("OriginalContentToggled"))) { notification in
                if let userInfo = notification.object as? [String: Any],
                   let recordId = userInfo["recordId"] as? UUID,
                   let isExpanded = userInfo["isExpanded"] as? Bool {
                    if isExpanded {
                        originalContentExpandedIds.insert(recordId)
                    } else {
                        originalContentExpandedIds.remove(recordId)
                    }
                }
            }
            // 监听折叠原文后的滚动请求
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ScrollToCard"))) { notification in
                if let userInfo = notification.object as? [String: Any],
                   let recordIdString = userInfo["recordId"] as? String {
                    // 滚动到该卡片
                    // UnitPoint y=0.4 会让卡片定位在容器中上部位置
                    // 这样卡片顶部会离容器顶部有足够距离，不会被搜索栏遮挡
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy.scrollTo(recordIdString, anchor: UnitPoint(x: 0.5, y: 0.4))
                    }
                }
            }
        }
            .onDrop(of: [.item, .fileURL, .text, .url], isTargeted: $isDroppingFiles) { providers in
                // 展开模式特有：拦截内部拖拽（防止拖拽记录卡片时触发导入蒙层）
                if store.isInternalDragging {
                    store.isInternalDragging = false
                    isDroppingFiles = false
                    return false
                }

                print("[DEBUG FloatingRootView] onDrop 被调用，providers 数量: \(providers.count)")

                // 使用统一的拖拽解析器
                DragDropParser.parse(providers: providers) { [weak store] result in
                    guard let store = store else { return }

                    if !result.isEmpty {
                        print("[DEBUG FloatingRootView] 接收到有效内容 - URLs: \(result.urls.count), Images: \(result.images.count)")

                        // 调用统一的处理方法（支持 URL 和图片）
                        store.handleDroppedContent(urls: result.urls, images: result.images)

                        // 展开模式特有的 UI 反馈
                        HapticFeedbackManager.shared.mediumImpact()
                        store.postToast("已导入 \(result.totalCount) 个内容", type: "success")
                    } else {
                        print("[DEBUG FloatingRootView] 未能解析到任何有效内容")
                        store.postToast("未能解析文件", type: "error")
                    }
                }
                return true
            }

            // 拖入视觉反馈动画
            if isDroppingFiles && !store.isInternalDragging {
                dropFeedbackOverlay
                    .allowsHitTesting(false)  // 让事件穿透到下层的 onDrop
            }
        }
        .onChange(of: isDroppingFiles) { dropping in
            // 如果拖拽结束（不管是成功还是离开），重置内部拖拽标记
            if !dropping {
                store.isInternalDragging = false
            }
        }
        .onChange(of: searchTerm) { newValue in
            // 使用防抖搜索，避免频繁搜索
            store.debouncedSearch(newValue) { results in
                searchResults = results
            }
        }
        .onAppear {
            // 首屏记录由 RecordStore.init 的 loadInitialRecords 异步加载，这里不再抢跑
            //（以前这里 records 为空就自己 loadFromStore(50)，会在首屏 100 条落地前把它覆盖成 50 条）。
            // 非空搜索词（面板重开）仍要刷新一次结果
            if !searchTerm.isEmpty {
                // 使用防抖搜索，避免频繁搜索
                store.debouncedSearch(searchTerm) { results in
                    searchResults = results
                }
            }
        }
    }

    /// 拖入文件的视觉反馈覆盖层
    private var dropFeedbackOverlay: some View {
        ZStack {
            // 半透明蒙层
            Color.themeBlue500.opacity(0.15)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                // 上传图标（带脉冲动画）
                ZStack {
                    Circle()
                        .fill(Color.themeBlue500.opacity(0.2))
                        .frame(width: 80, height: 80)
                        .scaleEffect(isDroppingFiles ? 1.2 : 1.0)
                        .opacity(isDroppingFiles ? 0.5 : 0.0)

                    Circle()
                        .fill(Color.themeBlue500.opacity(0.3))
                        .frame(width: 60, height: 60)

                    LucideView(name: .upload, size: 32, color: .themeBlue400)
                }

                Text("松开即可导入文件")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.themeBlue400)

                Text("支持单个文件或整个文件夹")
                    .font(.system(size: 12))
                    .foregroundColor(.themeTextSecondary)
            }
            .padding(24)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.themeBackground)
                    .shadow(color: Color.themeShadowBlue, radius: 20, x: 0, y: 4)
            )
        }
        .transition(.opacity.combined(with: .scale(scale: 0.95)))
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isDroppingFiles)
    }

    /// 收藏部分 Header
    private func starredSectionHeader(count: Int) -> some View {
        Button(action: {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                store.isStarredCollapsed.toggle()
            }
        }) {
            HStack(spacing: 8) {
                LucideView(name: .star, size: 14, color: .themeYellow500)
                Text("已收藏 (\(count))")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.themeTextPrimary)

                Spacer()

                LucideView(name: .chevronRight, size: 12, color: .themeGray400)
                    .rotationEffect(.degrees(store.isStarredCollapsed ? 0 : 90))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background(Color.themeBackground) // 使用背景色，让它看起来像个真正的 Section Header
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .padding(.bottom, 4)
    }

    /// 其他部分 Header
    private var otherSectionHeader: some View {
        HStack {
            Text(store.filterType == nil
                ? L("panel.allRecords", fallback: "All Records")
                : String(format: L("panel.allRecordsOfType", fallback: "All %@"), store.filterType!.localizedName))
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(.themeGray400)
            Spacer()
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
        .background(Color.themeBackground)
    }

    /// 空状态视图
    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 48))
                .opacity(0.2)
            Text(L("panel.empty", fallback: "No matching records found."))
                .font(.system(size: 14)) // text-sm
                .foregroundColor(.themeTextSecondary)
        }
        .frame(height: 300)
    }

    /// 列表内容视图
    @ViewBuilder
    private func listViewContent(items: [Record]) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, record in
            RecordCardView(
                record: record,
                expandedId: $expandedId,
                searchTerm: $searchTerm,
                store: store
            )
            .id(record.id.uuidString) // 使用 String 类型的 ID 以支持 ScrollViewReader 滚动（与通知中的 recordIdString 匹配）
            .padding(.top, 12) // 统一使用 12px 间距
            .padding(.bottom, isOriginalContentExpanded(for: record) ? 130 : 0) // 展开原文时增加底部间距
            .transition(.asymmetric(
                insertion: .opacity.combined(with: .move(edge: .top)),
                removal: .opacity.combined(with: .scale(scale: 0.95))
            ))
        }
    }

    // 辅助函数：判断某个卡片是否展开了原文
    // ⭐ 关键修复：不仅要检查原文是否展开，还要检查卡片本身是否展开
    // 这样可以避免卡片折叠时底部 padding 残留
    private func isOriginalContentExpanded(for record: Record) -> Bool {
        guard record.type != .note else { return false }
        return expandedId == record.id && originalContentExpandedIds.contains(record.id)
    }

    /// 为收藏列表提供动画效果的视图
    /// - Parameter starred: 收藏的记录数组
    /// - Returns: 带动画效果的收藏列表视图
    @ViewBuilder
    private func animatedStarredListView(starred: [Record]) -> some View {
        // 根据收藏数量动态调整动画时间
        let animationDuration = calculateAnimationDuration(for: starred.count)

        // 如果收藏数量很多（比如超过50条），只显示前50条，并提供"查看更多"的提示
        let displayCount = min(starred.count, 50)
        let displayRecords = Array(starred.prefix(displayCount))

        VStack(spacing: 0) {
            // 显示前50条记录
            ForEach(displayRecords) { record in
                RecordCardView(
                    record: record,
                    expandedId: $expandedId,
                    searchTerm: $searchTerm,
                    store: store
                )
                .id(record.id.uuidString) // 使用 String 类型的 ID 以支持 ScrollViewReader 滚动（与通知中的 recordIdString 匹配）
                .padding(.top, 12) // 统一使用 12px 间距
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .scale(scale: 0.8, anchor: .top)),
                    removal: .opacity.combined(with: .scale(scale: 0.8, anchor: .top))
                ))
            }

            // 如果还有更多记录，显示"查看更多"提示
            if starred.count > 50 {
                HStack {
                    Spacer()
                    Text("还有 \(starred.count - 50) 条收藏记录...")
                        .font(.system(size: 12))
                        .foregroundColor(.themeTextTertiary)
                    Spacer()
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
                .onTapGesture {
                    // 可以在这里实现展开全部的逻辑，暂时先不做
                }
            }
        }
        .opacity(store.isStarredCollapsed ? 0 : 1)
        .scaleEffect(y: store.isStarredCollapsed ? 0.1 : 1.0, anchor: .top)
        .frame(height: store.isStarredCollapsed ? 0 : nil)
        .clipped()
        .animation(.easeInOut(duration: animationDuration), value: store.isStarredCollapsed)
    }

    /// 根据列表大小计算动画持续时间
    /// - Parameter count: 列表项数量
    /// - Returns: 动画持续时间（秒）
    private func calculateAnimationDuration(for count: Int) -> Double {
        if count <= 10 {
            return 0.15
        } else if count <= 20 {
            return 0.2
        } else if count <= 50 {
            return 0.25
        } else {
            return 0.3
        }
    }

    /// 加载更多记录的方法。取页是异步的，是否还有更多由 store 落地后自行更新
    /// （以前在这里同步比较 records.count，永远判定"没有更多"，翻页走一步就断）
    private func loadMoreRecords() {
        guard !isLoadingMore && store.canLoadMoreRecords else { return }

        isLoadingMore = true
        store.loadMoreRecords { _ in
            isLoadingMore = false
        }
    }

    /// 加载更多指示器视图
    private var loadMoreIndicatorView: some View {
        HStack {
            Spacer()
            if isLoadingMore {
                ProgressView()
                    .scaleEffect(0.8)
                Text("加载更多...")
                    .font(.system(size: 14))
                    .foregroundColor(.themeTextSecondary)
            } else {
                Text("向上滑动加载更多")
                    .font(.system(size: 14))
                    .foregroundColor(.themeTextSecondary)
            }
            Spacer()
        }
        .padding(.vertical, 8)
    }

    /// 状态栏视图
    private var statusBarView: some View {
        let base = heatmapVM.filteredRecords()
        // 使用缓存的搜索结果，避免重复搜索
        let items = searchTerm.isEmpty ? base : searchResults

        return HStack {
            Text(String(
                format: L("panel.recordCount", fallback: "Records: %ld (%ld filtered)"),
                locale: Locale.current,
                store.records.count,
                store.records.count - items.count
            ))
            Spacer()
            Text(store.enableAI
                ? String(
                    format: L("panel.aiOn", fallback: "AI: ON (threshold > %ld characters)"),
                    locale: Locale.current,
                    store.summaryTrigger
                )
                : L("panel.aiOff", fallback: "AI: OFF"))
        }
        .font(.system(size: 10))
        .foregroundColor(.themeTextSecondary)
        .padding(.horizontal, 16)
        .frame(height: 32)
        .background(Color.themePanel)
        .overlay(Rectangle().frame(height: 1).foregroundColor(Color.themeBorder).allowsHitTesting(false), alignment: .top)
    }
}

// MARK: - Sidebar Components

/// 侧边栏筛选按钮组件，包含悬停动效；鼠标停在按钮上时，右侧浮出说明标签
struct SidebarFilterButton: View {
    let type: RecordType
    let isSelected: Bool
    let action: () -> Void
    
    @State private var isHovered = false
    
    var body: some View {
        Button(action: {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                action()
            }
        }) {
            ZStack {
                // 背景高亮
                RoundedRectangle(cornerRadius: 12)
                    .fill(isSelected ? type.themeColor.opacity(0.15) : (isHovered ? Color.themeHoverLight : Color.clear))
                    .frame(width: 44, height: 44)
                    .scaleEffect(isSelected ? 1.0 : (isHovered ? 0.95 : 0.9))
                
                // 图标
                LucideView(
                    name: type.icon,
                    size: 20,
                    color: isSelected ? type.themeColor : (isHovered ? .themeTextPrimary : .themeGray400)
                )
                .offset(y: isHovered && !isSelected ? -2 : 0) // 悬停且未选中时向上移动
                .scaleEffect(isHovered ? 1.1 : 1.0) // 悬停时轻微放大
            }
        }
        .buttonStyle(.plain)
        // 说明由下面的自绘标签承担，不再挂系统 tooltip：实测要停一秒上下才冒出来，又只有 57×18pt、
        // 贴在光标下面（xyz-mac，2026-12-05），用户一直没注意到它，而且出现后会压在自绘标签上。
        // 读屏软件照旧读得到「筛选 X / 取消筛选 X」（macOS 的 SwiftUI 没有 accessibilityHelp，可点效果已经在名字里）。
        // 必须先定标签再挂 background：顺序反了，右侧的说明卡（哪怕没显示）会被并进这颗按钮的无障碍范围
        .accessibilityLabel(Self.accessibilityTitle(typeName: type.localizedName, isSelected: isSelected))
        // 说明标签画在按钮右侧（44 宽按钮 + 16），溢出到右边内容区之上——侧边栏的 zIndex 高于内容区。
        // 标签不拦截鼠标，悬停区域仍然只有这颗按钮
        .background(alignment: .leading) {
            SidebarHoverLabel(type: type, isSelected: isSelected, isShown: isHovered)
                .offset(x: 60)
        }
        .onHover { inside in
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                isHovered = inside
            }
        }
        .pointingHandCursor()
    }

    /// 读屏软件读的按钮名：和原 tooltip 文案一致（筛选 X / 取消筛选）
    static func accessibilityTitle(typeName: String, isSelected: Bool) -> String {
        isSelected ? "取消筛选\(typeName)" : "筛选\(typeName)"
    }
}

/// 左侧类型图标的悬停说明：名称 + 这类记录从哪来 + 点击效果。
/// 悬停期间常驻；标签一直留在视图树里，只靠 opacity / scaleEffect 进出——
/// 主面板是重内容的 NSHostingView，条件插入 + transition 会触发约束循环闪退
struct SidebarHoverLabel: View {
    let type: RecordType
    let isSelected: Bool
    let isShown: Bool

    private let cornerRadius: CGFloat = ThemeRadius.lg.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(type.localizedName)
                    .font(.themeBody.weight(.semibold))
                    .foregroundColor(.themeTextPrimary)
                Text(Self.stateHint(isSelected: isSelected))
                    .font(.themeCaption)
                    .foregroundColor(isSelected ? type.themeColor : .themeTextTertiary)
            }
            Text(type.localizedHoverDescription)
                .font(.themeCaption)
                .foregroundColor(.themeTextTertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            Color.themeGray800,
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.themeWhite30, lineWidth: 1)
        )
        .shadow(color: Color.themeShadowHeavy, radius: 8, y: 4)
        .fixedSize()
        .scaleEffect(isShown ? 1 : 0.92, anchor: .leading)
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(false)
        // 冒烟按三段文字的 AX 节点断言「看得见」：显式做成容器，别被并进按钮那一个节点里；
        // 不显示时整个藏起来，不在 AX 树里占位
        .accessibilityElement(children: .contain)
        .accessibilityHidden(!isShown)
    }

    /// 名称右边的小字：没筛选时说点击会怎样，筛选中时说再点会取消
    static func stateHint(isSelected: Bool) -> String {
        isSelected
            ? L("sidebar.hover.filtered", fallback: "Filtered · click again to clear")
            : L("sidebar.hover.filter", fallback: "Click to show only this type")
    }
}

// MARK: - View Extensions

extension View {
    func pointingHandCursor() -> some View {
        self.onHover { inside in
            if inside {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
    }
}
