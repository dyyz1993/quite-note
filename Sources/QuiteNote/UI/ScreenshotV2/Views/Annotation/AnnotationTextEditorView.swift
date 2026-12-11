import AppKit
import SwiftUI

/// 编辑器的首次聚焦（issue #236）：把编辑框设成它所在窗口的第一响应者，插入点放到末尾。
/// 不在窗口里 / 窗口不肯 = 不成，返回 false，留给下一个时机
enum AnnotationTextFirstFocus {
    @MainActor
    @discardableResult
    static func focus(_ view: NSTextView, in window: NSWindow?) -> Bool {
        guard let window, window.makeFirstResponder(view) else { return false }
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        return true
    }
}

/// 文字标注编辑器 - 真 NSTextView（TextKit 1）
///
/// 为什么不用 SwiftUI TextField + Text 重画：旧实现是「透明 TextField 接键盘 + Text 展示 + 估算假光标」，
/// 中文输入时光标停在文字中间、输入法组词不可见、超出选区右缘的字被裁掉。
/// 现在直接让 NSTextView 负责：真光标、真选区高亮、组词可见、自动折行。
/// 选 TextKit 1（`usingTextLayoutManager: false`）是为了和 AnnotationTextLayout 的 NSLayoutManager
/// 是同一代排版引擎——同样的字体 / 段落 / 容器宽度下换行位置逐字形一致，提交后的成品和编辑时所见一致。
///
/// 草稿只活在文本视图里：输入过程中不向 stateManager.elements 写 text（@Published 会让整棵
/// V2ScreenshotView 每个键重算），只在落稿（onFinish）时一次性写回。
struct AnnotationTextEditorView: NSViewRepresentable {
    /// 初始文字（重新编辑已有文字时带入）
    let initialText: String
    let fontSize: CGFloat
    let color: Color
    /// 折行宽度（不含内边距）
    let containerWidth: CGFloat
    /// 正在编辑的元素 id（容器用 .id(elementID) 保证同一元素不被重建）
    let elementID: UUID
    /// 含内边距的框尺寸；文本 / 字号变化后由编辑器回写，容器用它定 frame
    @Binding var boxSize: CGSize
    @ObservedObject var stateManager: V2PrimaryScreenStateManager
    /// 落稿：容器拿到后调 stateManager.commitTextEditing
    let onFinish: (_ text: String, _ contentSize: CGSize) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// 构造配置好的文本视图。独立成静态工厂供 makeNSView 与单测共用
    /// （所见即所得的回归钉子：编辑器和 AnnotationTextLayout 的排版必须逐字形相等）
    static func makeTextView(initialText: String, fontSize: CGFloat, color: Color,
                             containerWidth: CGFloat) -> AnnotationTextView {
        let attrs = AnnotationTextLayout.attributes(fontSize: fontSize, color: color)
        let nsColor = attrs[.foregroundColor] as? NSColor ?? .textColor

        let view = AnnotationTextView(usingTextLayoutManager: false) // TextKit 1，理由见类注释
        view.isRichText = false
        view.importsGraphics = false
        view.drawsBackground = false
        view.backgroundColor = .clear
        view.allowsUndo = true                       // ⌘Z / ⌘⇧Z 归文本框自己的撤销栈
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false         // 宽度固定 = 折行宽度，不跟着内容横长
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.lineFragmentPadding = 0  // 与 AnnotationTextLayout 一致：文字贴容器左缘
        view.textContainerInset = NSSize(width: AnnotationTextLayout.horizontalPadding,
                                         height: AnnotationTextLayout.verticalPadding)
        view.textContainer?.size = NSSize(width: max(1, containerWidth), height: AnnotationTextLayout.containerHeightLimit)
        // 显式给 min/max：竖直可伸缩的 NSTextView 在内部尺寸计算（sizeToFit 等）时才按预期长高
        view.minSize = NSSize(width: max(1, containerWidth) + 2 * AnnotationTextLayout.horizontalPadding, height: 0)
        view.maxSize = NSSize(width: max(1, containerWidth) + 2 * AnnotationTextLayout.horizontalPadding,
                              height: AnnotationTextLayout.containerHeightLimit)

        if !initialText.isEmpty {
            view.textStorage?.setAttributedString(NSAttributedString(string: initialText, attributes: attrs))
        }
        view.typingAttributes = attrs
        view.font = AnnotationTextLayout.font(size: fontSize)
        view.textColor = nsColor
        view.insertionPointColor = nsColor   // 光标颜色 = 文字颜色
        // 选中态：系统强调色半透明底；不设 .foregroundColor，选中时字色不变。
        // （macOS 26 SDK 起 selectedTextBackgroundColor / selectedTextColor 已移除，统一走 selectedTextAttributes）
        view.selectedTextAttributes = [.backgroundColor: NSColor.controlAccentColor.withAlphaComponent(0.45)]
        // 关掉所有自动替换与检查：标注文字要原样落稿，一个字符都不能被"纠正"
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false

        view.textFontSize = fontSize
        view.resize()
        // 编辑框的虚线描边画在自己的子视图上（盖在字上面、不拦点击）。不套 SwiftUI 的 .overlay：
        // 标注层外面有 clipShape，SwiftUI 的 overlay 在这种平台视图上不显示——2026-12-09 测试机取证帧里
        // 框附近一个描边像素都没有，空框就只剩一根光标，看不出"这里是编辑框"
        let frame = AnnotationEditingFrameView(frame: view.bounds)
        frame.autoresizingMask = [.width, .height]
        view.addSubview(frame)
        return view
    }

    func makeNSView(context: Context) -> AnnotationTextView {
        let view = Self.makeTextView(initialText: initialText, fontSize: fontSize, color: color,
                                     containerWidth: containerWidth)
        let coordinator = context.coordinator
        coordinator.textView = view
        view.delegate = coordinator
        // 回调经 Coordinator 走：struct 的 onFinish 会在 updateNSView 时刷新，闭包始终拿到最新值
        view.onFinish = { [weak coordinator] text, contentSize in
            guard let coordinator else { return }
            coordinator.parent.onFinish(text, contentSize)
        }
        view.onSizeChange = { [weak coordinator] size in
            guard let coordinator else { return }
            if coordinator.parent.boxSize != size {
                coordinator.parent.boxSize = size
            }
        }
        // 组词开始 / 结束 → 重新同步 Esc 热键（组词期间把 Esc 让给输入法）
        view.onCompositionChanged = { [weak stateManager] _ in
            stateManager?.textCompositionChanged()
        }
        // 同步注册：Esc 组词态判定与落稿入口都从 stateManager 拿（Esc 可能不经过本视图——
        // Carbon 热键 / local monitor / 面板 cancelOperation 三条路都汇聚在状态机）
        stateManager.registerTextEditor(view, finish: { [weak coordinator] in
            guard let coordinator else { return }
            coordinator.finish()
        })

        // 光标放到末尾（重新编辑已有文字时从尾部继续打是最常见动作）。首次聚焦见 attachFirstFocus
        Self.attachFirstFocus(view, coordinator: coordinator)
        return view
    }

    /// 首次聚焦（issue #236：编辑框在、却打不进字）。独立成静态入口，makeNSView 和单测共用。
    /// 两个时机：下一个消息循环（多数时候那时视图已经在窗口里）+ 视图被放进窗口的那一刻。
    /// 后者是必须的：那一下可能赶在进窗口之前，而编辑框建好之后不一定再有视图刷新——
    /// 以前兜底只在 updateNSView 里，测试机上实测过 14 秒都不聚焦（直接打字打不进去）
    static func attachFirstFocus(_ view: AnnotationTextView, coordinator: Coordinator) {
        view.onMovedToWindow = { [weak view, weak coordinator] in
            Self.focusOnNextLoop(view, coordinator)
        }
        Self.focusOnNextLoop(view, coordinator)
    }

    /// 下一个消息循环聚焦一次（多数时候那时视图已经在窗口里）。成了就不再抢
    private static func focusOnNextLoop(_ view: AnnotationTextView?, _ coordinator: Coordinator?) {
        DispatchQueue.main.async { [weak view, weak coordinator] in
            guard let view, let coordinator, !coordinator.hasFocusedOnce else { return }
            coordinator.hasFocusedOnce = AnnotationTextFirstFocus.focus(view, in: view.window)
        }
    }

    func updateNSView(_ view: AnnotationTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        // 字号 / 颜色从工具栏改时：对全文重新套排版属性（保留选区），草稿文本不动。
        // 不在这里把外部文本写回文本视图——草稿以文本视图为准
        if coordinator.appliedFontSize != fontSize || coordinator.appliedColor != color {
            let attrs = AnnotationTextLayout.attributes(fontSize: fontSize, color: color)
            let nsColor = attrs[.foregroundColor] as? NSColor ?? .textColor
            if let storage = view.textStorage {
                let selection = view.selectedRange()
                let range = NSRange(location: 0, length: storage.length)
                storage.beginEditing()
                storage.setAttributes(attrs, range: range)
                storage.endEditing()
                view.setSelectedRange(selection)
            }
            view.typingAttributes = attrs
            view.font = AnnotationTextLayout.font(size: fontSize)
            view.textColor = nsColor
            view.insertionPointColor = nsColor
            view.textFontSize = fontSize
            coordinator.appliedFontSize = fontSize
            coordinator.appliedColor = color
            view.resize()
        }

        // 容器回写的框尺寸同步到自身 frame（只在不一样时改，避免回环）
        if view.frame.size != boxSize {
            view.frame.size = boxSize
        }

        // 聚焦补偿：makeNSView 时的 async 可能赶在视图进窗口之前而落空。
        // 只补这一次，聚焦成功后不再抢；组词中 / 按着鼠标时不抢（用户在做别的事）
        if !coordinator.hasFocusedOnce,
           view.window != nil,
           view.window?.firstResponder !== view,
           !view.hasMarkedText(),
           NSEvent.pressedMouseButtons == 0 {
            DispatchQueue.main.async {
                if let window = view.window, window.makeFirstResponder(view) {
                    coordinator.hasFocusedOnce = true
                    view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
                }
            }
        }
    }

    static func dismantleNSView(_ view: AnnotationTextView, coordinator: Coordinator) {
        coordinator.parent.stateManager.unregisterTextEditor(view)
        // 清回调，避免 dismantle 之后闭包再被触发 / 持有视图
        view.onFinish = nil
        view.onSizeChange = nil
        view.onCompositionChanged = nil
        view.onMovedToWindow = nil
        view.delegate = nil
        coordinator.textView = nil
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AnnotationTextEditorView
        weak var textView: AnnotationTextView?
        /// 已应用过的字号 / 颜色（updateNSView 增量判断用）
        var appliedFontSize: CGFloat = 0
        var appliedColor: Color? = nil
        /// 首次聚焦是否已完成（补焦只做一次，之后 updateNSView 不再抢焦点）
        var hasFocusedOnce = false

        init(_ parent: AnnotationTextEditorView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            // 草稿只活在文本视图里：这里只重量尺寸（先改自身 frame 再通知 SwiftUI，
            // 新行才不会闪一帧被裁），不写任何 @Published
            textView?.resize()
        }

        /// 结束编辑并落稿（回车 / Esc / 空框删除的共同出口）
        func finish() {
            textView?.finishEditing()
        }

        // MARK: 键位分层（编辑文字时）

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                // ⇧回车 / ⌥回车 / ⌘回车 = 换行（放行给文本视图）；裸回车 = 结束编辑并保留文字
                let flags = NSEvent.modifierFlags
                if flags.contains(.shift) || flags.contains(.option) || flags.contains(.command) {
                    return false
                }
                finish()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                // 组词态转发的 Esc：输入法取消组词时有的会顺手往响应链上冒一个 cancelOperation
                // （系统拼音就这样，2026-12-09 实测）——这一下只是取消组词，吞掉，不结束编辑。
                // 其余情况 Esc 落到这里（没被 Carbon 热键 / monitor 拦在前面）= 结束编辑
                if let view = textView as? AnnotationTextView, view.isForwardingEscape {
                    return true
                }
                finish()
                return true
            case #selector(NSResponder.insertTab(_:)),
                 #selector(NSResponder.insertBacktab(_:)),
                 #selector(NSResponder.insertContainerBreak(_:)):
                // 吞掉：别让焦点跑出文本框
                return true
            case #selector(NSResponder.deleteBackward(_:)):
                // 空框里按删除 = 关掉它（和"点外面落稿空白即删"同一语义）
                if let view = textView as? AnnotationTextView, view.string.isEmpty {
                    view.finishEditing()
                    return true
                }
                return false
            default:
                return false
            }
        }
    }
}

// MARK: - 文本视图子类

/// 标注编辑器的 NSTextView 子类：承载编辑回调与「Esc 转发给输入法」的组词态处理
final class AnnotationTextView: NSTextView {
    /// 落稿回调（文本, 内容尺寸）。由 NSViewRepresentable 装配
    var onFinish: ((_ text: String, _ contentSize: CGSize) -> Void)?
    /// 尺寸变化回调（含内边距的框尺寸）。先改自身 frame 再通知，SwiftUI 侧 frame 不会闪一帧
    var onSizeChange: ((CGSize) -> Void)?
    /// 当前字号（resize 按它量行高；工具栏改字号时由 updateNSView 更新）
    var textFontSize: CGFloat = 20

    /// Esc 正在转发给输入法（此间冒到 responder 的 cancelOperation 只吞掉，见 Coordinator 的 doCommandBy）
    private(set) var isForwardingEscape = false

    /// 进窗口时要做的事（首次聚焦的兜底，见 AnnotationTextEditorView.attachFirstFocus）
    var onMovedToWindow: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMovedToWindow?()
    }

    /// 内容尺寸（不含内边距）：落稿时随文本一起交给容器写回模型
    var contentSizeValue: CGSize {
        guard let layoutManager = layoutManager, let container = textContainer else { return .zero }
        layoutManager.ensureLayout(for: container)
        return layoutManager.usedRect(for: container).size
    }

    /// 重量尺寸：框 = AnnotationTextLayout.boxSize（与成品渲染同一份排版）。
    /// 先改自身 frame 再通知 SwiftUI，新行才不会闪一帧被裁
    func resize() {
        guard let container = textContainer else { return }
        let newSize = AnnotationTextLayout.boxSize(text: string, fontSize: textFontSize,
                                                   containerWidth: container.size.width)
        if frame.size != newSize {
            frame.size = newSize
            needsDisplay = true
        }
        onSizeChange?(newSize)
    }

    /// 结束编辑并落稿（回车 / Esc / 空框删除的共同出口）
    func finishEditing() {
        onFinish?(string, contentSizeValue)
    }

    /// 组词状态变化（进入 / 退出组词）的回调，参数 = 现在是否在组词。
    /// 编辑期间 Esc 挂着 Carbon 热键，而热键会在系统层把按键吃掉、输入法收不到——
    /// 所以组词期间要临时摘掉热键，把 Esc 让给输入法（见 V2PrimaryScreenStateManager.syncTextEditingHotkey）
    var onCompositionChanged: ((Bool) -> Void)?

    private func notifyCompositionChanged() {
        onCompositionChanged?(hasMarkedText())
    }

    /// 每次文本变化后重量：直接挂在 didChangeText 上，不依赖委托回调（键盘输入、粘贴、输入法上屏都走这里）
    override func didChangeText() {
        super.didChangeText()
        resize()
        notifyCompositionChanged()
    }

    /// 输入法组词（setMarkedText / unmarkText）不走 didChangeText；
    /// 框要跟着组词里的拼音一起长，不然拼音被框裁掉看不见
    /// （2026-12-09 测试机实测：组词态编辑框宽度停在空框的 16pt）。
    /// 别去重写 insertText 来做这件事：NSTextView 同时实现了 NSTextInput 和 NSTextInputClient 的同名方法，super 调用有歧义
    override func setMarkedText(_ string: Any?, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        resize()
        notifyCompositionChanged()
    }

    override func unmarkText() {
        super.unmarkText()
        resize()
        notifyCompositionChanged()
    }

    /// 把 Esc 原样交给输入法处理（组词态专用，Carbon 热键那条路才会走到这里）。
    /// **这一下永远只是"取消组词"，不结束编辑**：组词中途按 Esc 的人是要重来这几个字，
    /// 不是要关掉文字框。输入法若没处理，组词内容原样留着，用户可以继续打或点外面
    func forwardEscapeToInputContext() {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53) else { return }
        isForwardingEscape = true
        defer { isForwardingEscape = false }
        _ = inputContext?.handleEvent(event)
    }
}

// MARK: - 编辑框描边

/// 编辑框的虚线描边：`AnnotationTextView` 的子视图，只描边不填充（字的样子和提交后完全一致），
/// 不参与点击命中（点在框里照常落到文字上）
final class AnnotationEditingFrameView: NSView {
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: AnnotationTextLayout.cornerRadius,
                                yRadius: AnnotationTextLayout.cornerRadius)
        path.lineWidth = 1
        path.setLineDash([4, 3], count: 2, phase: 0)
        NSColor(Color.themeOverlaySelected).setStroke()
        path.stroke()
    }
}

// MARK: - 编辑框容器

/// 文字编辑框的 SwiftUI 容器：定位（origin）、折行宽度、框尺寸都由它持有，
/// 长高后把框往选区里让（保证正在打的那一行始终看得见）
struct AnnotationTextEditorContainer: View {
    @ObservedObject var stateManager: V2PrimaryScreenStateManager
    let element: DrawingElement
    let selection: CGRect

    @State private var origin: CGPoint
    @State private var containerWidth: CGFloat
    @State private var boxSize: CGSize

    init(stateManager: V2PrimaryScreenStateManager, element: DrawingElement, selection: CGRect) {
        self.stateManager = stateManager
        self.element = element
        self.selection = selection

        let start = element.points.first ?? .zero
        // 折行宽度：有排版快照直接用；没有（旧路径建出来的元素）按落点重新算
        let width = element.textLayout?.containerWidth
            ?? AnnotationTextLayout.placement(at: start, in: selection, fontSize: element.fontSize).containerWidth
        _origin = State(initialValue: start)
        _containerWidth = State(initialValue: width)
        _boxSize = State(initialValue: AnnotationTextLayout.boxSize(for: element))
    }

    var body: some View {
        AnnotationTextEditorView(
            initialText: element.text,
            fontSize: element.fontSize,
            color: element.color,
            containerWidth: containerWidth,
            elementID: element.id,
            boxSize: $boxSize,
            stateManager: stateManager,
            onFinish: { text, contentSize in
                stateManager.commitTextEditing(
                    id: element.id,
                    text: text,
                    layout: AnnotationTextLayoutInfo(containerWidth: containerWidth, contentSize: contentSize),
                    origin: origin)
            }
        )
        .frame(width: boxSize.width, height: boxSize.height)
        // 编辑框的虚线描边由文本视图自己的子视图画（见 makeTextView），这里不再套 .overlay
        .offset(x: origin.x, y: origin.y)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: boxSize) { newSize in
            // 长高后底部超出选区下缘（留 6pt）：整体上移（上缘不越过选区上缘），
            // 保证正在打的那一行始终在选区里看得见
            if origin.y + newSize.height > selection.maxY - AnnotationTextLayout.verticalPadding {
                origin.y = max(selection.minY,
                               selection.maxY - AnnotationTextLayout.verticalPadding - newSize.height)
            }
        }
        // 同一条文字编辑期间不因外部状态变化被重建（NSViewRepresentable 重建会丢草稿与焦点）
        .id(element.id)
    }
}
