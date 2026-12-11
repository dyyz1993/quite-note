import SwiftUI

/// 主屏幕状态管理器 - 用于动态通知所有视图当前哪个是主屏幕
@MainActor
class V2PrimaryScreenStateManager: ObservableObject {
    static let shared = V2PrimaryScreenStateManager()

    @Published var primaryScreen: NSScreen?

    /// 当前选中的区域（全局共享）
    @Published var selectedArea: CGRect?
    /// 选区所在的屏幕（全局共享）
    @Published var selectionScreen: NSScreen?

    /// 是否处于编辑模式 (由 elements 或 selectedTool 决定)
    var isEditing: Bool {
        !elements.isEmpty || selectedTool != .cursor
    }

    // MARK: - 完整标注系统状态

    /// 标注元素列表
    @Published var elements: [DrawingElement] = []
    /// 当前正在绘制的元素
    @Published var currentElement: DrawingElement?
    /// 当前选中的工具
    @Published var selectedTool: AnnotationTool = .cursor
    /// 当前选中的颜色
    @Published var selectedColor: Color = .red {
        didSet {
            // ✨ 核心需求：如果当前有选中的元素，同步更新其颜色
            if let id = selectedElementId,
               let index = elements.firstIndex(where: { $0.id == id }) {
                elements[index].color = selectedColor
                objectWillChange.send()
            }
        }
    }
    /// 线条宽度
    @Published var lineWidth: CGFloat = 4.0
    /// 字体大小
    @Published var fontSize: CGFloat = 20.0
    /// 放大镜倍率 (1.0 - 5.0)
    @Published var magnifierScale: CGFloat = 2.0 {
        didSet {
            // ✨ 核心需求：如果当前选中了放大镜，同步更新其倍率
            if let id = selectedElementId,
               let index = elements.firstIndex(where: { $0.id == id }),
               elements[index].tool == .magnifier {
                elements[index].magnifierScale = magnifierScale
                objectWillChange.send()
            }
        }
    }
    
    /// 更新当前工具
    func updateTool(_ tool: AnnotationTool) {
        // 编辑中从工具栏切工具 = 先把正在编辑的文字落稿。必须发生在下面改 selectedElementId
        // 之前——updateTool(.cursor) 会把选中设成最后一个元素，落稿目标会先被冲掉
        finishTextEditing()

        selectedTool = tool

        // 如果切换到选择工具，默认选中最后一个元素
        if tool == .cursor {
            selectedElementId = elements.last?.id
        } else {
            // 切换到其他工具时，清除选中状态
            selectedElementId = nil
        }
    }

    // MARK: - 文字编辑状态机

    /// 正在编辑文字：文字工具 + 选中的是文字元素。编辑器靠它显隐
    var editingTextElement: DrawingElement? {
        guard selectedTool == .text, let id = selectedElementId else { return nil }
        return elements.first { $0.id == id && $0.tool == .text }
    }
    var isEditingText: Bool { editingTextElement != nil }

    /// 编辑器注册进来：文本视图（判断组词态 / 转交 Esc）+ 落稿入口
    private(set) weak var activeTextEditor: AnnotationTextView?
    /// 编辑器的落稿入口（非 Sendable 闭包，主线程同步调用）
    private(set) var finishTextEditingHandler: (() -> Void)?
    /// Esc 热键是否处于已装状态（避免重复装卸）
    private var isTextEscapeHotkeyInstalled = false

    /// Esc 热键 id（6001 是新号段：1001 / 2001–2007 / 3001–3002 / 4001 / 5001–5004 /
    /// 5110–5128 / 9000–9014 已被占用，登记前 grep 过）
    static let textEscapeHotkeyID: UInt32 = 6001

    /// Esc 热键装卸的注入点：单测不能真注册 Carbon 热键（全系统独占，会撞正在运行的正式版），
    /// 测试里替换成假实现；默认实现走 GlobalHotkeyManager。
    /// 搜狗在「文本框聚焦 + 中文模式」下会在 app 之前吞掉裸 Esc（启动器面板 id 5003 同款问题，
    /// 见 AppLauncherPanelController），所以编辑期间把 Esc 挂成 Carbon 热键
    static var textEscapeHotkey: (install: () -> Bool, remove: () -> Void) = (
        install: {
            GlobalHotkeyManager.shared.register(key: "esc", modifiers: [], id: V2PrimaryScreenStateManager.textEscapeHotkeyID) {
                V2PrimaryScreenStateManager.shared.handleTextEditingEscape()
            }
        },
        remove: {
            GlobalHotkeyManager.shared.unregister(id: V2PrimaryScreenStateManager.textEscapeHotkeyID)
        }
    )

    /// 编辑态 ↔ Esc 热键同步：编辑中装、结束编辑卸。
    /// **组词期间不装**：组词时按 Esc 是要取消这几个字，得让真正的按键事件先到输入法。
    /// Carbon 热键会在系统层把按键吃掉、输入法收不到；转交一个合成事件，系统拼音和微信输入法
    /// 实测都不认（2026-12-09 测试机）。组词结束（上屏 / 取消）文本视图回调 textCompositionChanged，再装回去。
    /// 注册失败（返回 false）不致命——local monitor（keyAction）那条路仍然兜底
    private func syncTextEditingHotkey() {
        let shouldInstall = isEditingText && activeTextEditor?.hasMarkedText() != true
        if shouldInstall {
            if !isTextEscapeHotkeyInstalled {
                isTextEscapeHotkeyInstalled = Self.textEscapeHotkey.install()
            }
        } else if isTextEscapeHotkeyInstalled {
            Self.textEscapeHotkey.remove()
            isTextEscapeHotkeyInstalled = false
        }
    }

    /// 文本视图进入 / 退出组词后调用：重新同步 Esc 热键
    func textCompositionChanged() {
        syncTextEditingHotkey()
    }

    /// 注册编辑中的文本视图与落稿入口（编辑器创建时调用，可替换旧注册）
    func registerTextEditor(_ textView: AnnotationTextView, finish: @escaping () -> Void) {
        activeTextEditor = textView
        finishTextEditingHandler = finish
    }

    /// 注销编辑器（编辑器 dismantle 时调用；只在注册的还是自己时清）
    func unregisterTextEditor(_ textView: AnnotationTextView) {
        guard activeTextEditor === textView else { return }
        activeTextEditor = nil
        finishTextEditingHandler = nil
    }

    /// 结束编辑（点外面 / Esc / 切工具 / 导出前）。可重复调用：
    /// 有编辑器 → 走它的落稿入口；没有（编辑器已被撤销 / 删掉，或刚建框还没来得及注册）→ 只收尾：
    /// 清编辑态，删掉还没打过字的空框，并保证 Esc 热键不再挂着
    func finishTextEditing() {
        if let handler = finishTextEditingHandler {
            handler()
            syncTextEditingHotkey()
            return
        }
        // 编辑器不在了却还处于编辑态：空框不该留在成品里（落稿入口本来会删它，这里补上同一条规则）
        let wasEditing = isEditingText
        if wasEditing,
           let editing = editingTextElement,
           editing.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            elements.removeAll { $0.id == editing.id }
        }
        if wasEditing {
            selectedElementId = nil
        }
        // 不在编辑态也同步一次：选中态被别处直接清掉时，热键要跟着卸
        syncTextEditingHotkey()
    }

    /// Carbon 热键拿到 Esc（事件不会再进应用）：结束编辑并保留文字。
    /// 组词期间热键是摘掉的（见 syncTextEditingHotkey），走到这里时基本不在组词；
    /// 真撞上组词态（输入法回调有延迟）就转交给输入法，只取消组词、不结束编辑
    func handleTextEditingEscape() {
        if activeTextEditor?.hasMarkedText() == true {
            activeTextEditor?.forwardEscapeToInputContext()
            return
        }
        finishTextEditing()
    }

    /// local monitor 拿到 Esc（事件还会继续走输入法和响应链）：组词态原样放行、交给输入法；
    /// 否则结束编辑。返回 true = 已经处理、事件吃掉；false = 把事件放回去
    @discardableResult
    func handleTextEditingEscapeFromKeyMonitor() -> Bool {
        guard activeTextEditor?.hasMarkedText() != true else { return false }
        finishTextEditing()
        return true
    }

    /// 开始编辑一条文字：先结束正在编辑的那条（没有就什么都不做）→ 元素还不在列表里就加进去（新建的空框）
    /// → 切到文字工具、选中它 → 挂 Esc 热键。
    /// ⚠️ 顺序不能反：finishTextEditing 的收尾会删掉"还没打过字的空框"，所以必须在新框被选中之前调；
    /// 也不能先 addElement 再进来——addElement 会选中它，收尾就把它当空框删了
    /// （2026-12-09 测试机实测：那样点一下根本建不出文字框，而单测当时没覆盖到）
    func beginTextEditing(_ element: DrawingElement) {
        finishTextEditing()
        if !elements.contains(where: { $0.id == element.id }) {
            elements.append(element)
        }
        selectedTool = .text
        selectedElementId = element.id
        syncTextEditingHotkey()
    }

    /// 落稿：写回文字 / 排版 / 位置；全是空白 → 删元素；清选中、卸 Esc 热键
    func commitTextEditing(id: UUID, text: String, layout: AnnotationTextLayoutInfo, origin: CGPoint) {
        let isBlank = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isBlank {
            // 落稿时文字全是空白：空框不该留在成品里，删掉该元素
            elements.removeAll { $0.id == id }
            DiagnosticCenter.info("Screenshot", "文字落稿：空白框已删除")
        } else if let index = elements.firstIndex(where: { $0.id == id }) {
            elements[index].text = text
            elements[index].textLayout = layout
            elements[index].points = [origin]
            DiagnosticCenter.info("Screenshot", "文字落稿：\(text.count) 字，内容 \(Int(layout.contentSize.width))x\(Int(layout.contentSize.height))")
        }
        selectedElementId = nil
        syncTextEditingHotkey()
    }
    
    /// 获取下一个可用的序号（自动补齐空缺）
    func getNextStepNumber() -> Int {
        let existingNumbers = Set(elements.filter { $0.tool == .steps }.map { $0.stepNumber })
        if existingNumbers.isEmpty { return 1 }
        
        // 查找最小的空缺
        var next = 1
        while existingNumbers.contains(next) {
            next += 1
        }
        return next
    }

    /// 选中的元素 ID
    @Published var selectedElementId: UUID? = nil {
        didSet {
            // ✨ 核心需求：选中元素时，同步更新工具栏状态
            if let id = selectedElementId,
               let element = elements.first(where: { $0.id == id }) {
                self.selectedColor = element.color
                self.lineWidth = element.lineWidth
                self.fontSize = element.fontSize
                self.magnifierScale = element.magnifierScale
            }
        }
    }

    /// 放大镜预览状态（鼠标跟随模式）
    @Published var magnifierPreviewPosition: CGPoint? = nil
    /// 放大镜模式：true=跟随鼠标，false=右上角固定
    @Published var magnifierFollowMouse: Bool = true
    
    /// ✨ 新增：鼠标是否悬停在 UI（工具栏等）上
    @Published var isMouseOverUI: Bool = false

    /// ✨ 新增：ESC 键上次按下的时间
    @Published var lastEscKeyPressTime: Date? = nil

    /// ✨ 新增：Toast 消息
    @Published var toastMessage: String? = nil
    @Published var toastType: String = "info"
    
    /// 当前全局悬停的矩形（用于跨屏幕显示唯一黄色线框）
    @Published var globalHoveredRect: CGRect?
    /// 当前全局悬停的窗口标签
    @Published var globalHoveredLabel: String?
    /// 悬停所在的屏幕
    @Published var hoverScreen: NSScreen?

    private init() {}

    /// 发送 Toast 消息
    /// - Parameter duration: 停多久（默认 3 秒）。带进会话的那条停 6 秒：它是这一整个会话的来由，
    ///   而且遮罩要等截屏完成才画得出内容，3 秒里有一小半是在等
    func postToast(_ message: String, type: String = "info", duration: TimeInterval = 3) {
        self.toastMessage = message
        self.toastType = type
        
        // duration 秒后自动清除
        Task {
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }

    /// 重置所有状态
    /// ✨ 修复：确保所有状态都被彻底重置，避免残留状态导致bug
    func reset() {
        // 文字编辑态先清：编辑器引用与落稿入口不能指向已结束会话的视图
        activeTextEditor = nil
        finishTextEditingHandler = nil

        primaryScreen = nil
        selectedArea = nil
        selectionScreen = nil
        globalHoveredRect = nil
        globalHoveredLabel = nil
        hoverScreen = nil

        // ✨ 新增：重置这些状态，避免残留
        magnifierPreviewPosition = nil
        magnifierFollowMouse = true
        isMouseOverUI = false

        // 重置标注系统状态
        elements = []
        currentElement = nil
        selectedTool = .cursor
        selectedColor = .red
        lineWidth = 4.0
        fontSize = 20.0
        magnifierScale = 2.0  // ✅ 新增：重置倍率
        selectedElementId = nil
        lastEscKeyPressTime = nil

        // ✅ 修复（TDD 验证）：Toast 也要重置，否则上一次会话的提示
        // （如"再按一次退出"）会残留到下一次截图界面
        toastMessage = nil
        toastType = "info"

        // Esc 热键跟随编辑态卸载（cleanup 里 reset 必走到，热键一定被卸）
        syncTextEditingHotkey()
    }

    /// 更新主屏幕
    func updatePrimaryScreen(_ screen: NSScreen) {
        primaryScreen = screen
    }
    
    /// 更新全局选区
    func updateSelection(_ rect: CGRect?, on screen: NSScreen?) {
        selectedArea = rect
        selectionScreen = screen
    }
    
    /// 切换编辑模式
    func setEditing(_ editing: Bool) {
        if editing {
            // 如果当前是光标，切换到画笔
            if selectedTool == .cursor {
                updateTool(.pen)
            }
        } else {
            // 退出编辑模式：清空元素并切回光标
            elements = []
            updateTool(.cursor)
        }
    }

    /// 更新全局悬停状态
    func updateHover(_ rect: CGRect?, label: String?, on screen: NSScreen?) {
        globalHoveredRect = rect
        globalHoveredLabel = label
        hoverScreen = screen
    }

    /// 检查指定屏幕是否是主屏幕
    func isPrimary(_ screen: NSScreen) -> Bool {
        return screen == primaryScreen
    }

    // MARK: - 标注系统辅助方法

    /// 添加标注元素
    func addElement(_ element: DrawingElement) {
        guard element.tool != .cursor, !element.points.isEmpty else { return }
        elements.append(element)
        selectedElementId = element.id
    }

    /// 更新元素的粗细/大小 (连续值调节)
    func updateElementSizeContinuous(_ id: UUID, value: CGFloat) {
        guard let index = elements.firstIndex(where: { $0.id == id }) else { return }
        let tool = elements[index].tool

        if tool == .text || tool == .mosaic || tool == .magnifier {
            elements[index].fontSize = value
        } else {
            elements[index].lineWidth = value
        }
        if tool == .text {
            // 字号变了要重新排版并写回快照，命中框 / 提交后的成品尺寸才不会停留在旧字号
            AnnotationTextLayout.measure(element: &elements[index])
        }
        objectWillChange.send()
    }

    /// 更新元素的粗细/大小 (离散档位调节)
    func updateElementSize(_ id: UUID, level: CGFloat) {
        guard let index = elements.firstIndex(where: { $0.id == id }) else { return }
        let tool = elements[index].tool

        // ✅ 修复（TDD 验证）：档位收敛到 1...3，旧实现越界（如 level 0/4）
        // 会直接数组下标越界，导致进程崩溃/挂死
        let clampedLevel = min(3, max(1, Int(level.rounded())))

        if tool == .text || tool == .mosaic || tool == .magnifier {
            let sizes: [CGFloat] = [16, 24, 36]
            elements[index].fontSize = sizes[clampedLevel - 1]
        } else {
            let widths: [CGFloat] = [2, 5, 10]
            elements[index].lineWidth = widths[clampedLevel - 1]
        }
        if tool == .text {
            // 字号变了要重新排版并写回快照（折行宽度沿用原值，只重量内容尺寸）
            AnnotationTextLayout.measure(element: &elements[index])
        }
        objectWillChange.send()
    }

    /// 清除所有标注元素
    func clearElements() {
        elements = []
        currentElement = nil
        selectedElementId = nil
        syncTextEditingHotkey()
    }

    /// 撤销最后一个元素
    func undoLastElement() {
        guard !elements.isEmpty else { return }
        let removed = elements.removeLast()
        // ✅ 修复（TDD 验证）：如果被撤销的元素正处于选中态，必须同步清空，
        // 否则 selectedElementId 悬空指向已删除元素，颜色/尺寸同步会静默失效
        if selectedElementId == removed.id {
            selectedElementId = nil
        }
        // 被撤销的正好是编辑中的元素时，编辑器会随之消失，Esc 热键也要卸
        syncTextEditingHotkey()
    }

    /// 删除选中的元素
    func deleteSelectedElement() {
        if let id = selectedElementId {
            elements.removeAll { $0.id == id }
            selectedElementId = nil
            syncTextEditingHotkey()
        }
    }
}
