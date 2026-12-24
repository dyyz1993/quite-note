import XCTest
import AppKit
import SwiftUI
@testable import QuiteNote

/// 文字编辑状态机 + 键位路由（keyAction 纯函数）测试
/// Esc 热键在 setUp 里换成假实现：真注册是全系统独占的 Carbon 热键，会撞正在运行的正式版
@MainActor
final class ScreenshotTextEditingTests: XCTestCase {

    private var manager: V2PrimaryScreenStateManager {
        V2PrimaryScreenStateManager.shared
    }

    override func setUp() {
        super.setUp()
        manager.reset()
        V2PrimaryScreenStateManager.textEscapeHotkey = ({ true }, {})
    }

    override func tearDown() {
        manager.reset()
        super.tearDown()
    }

    /// 已量好排版的文字元素
    private func makeTextElement(text: String) -> DrawingElement {
        var element = DrawingElement(tool: .text, points: [CGPoint(x: 10, y: 10)], color: .red,
                                     lineWidth: 4, text: text, fontSize: 20)
        AnnotationTextLayout.measure(element: &element)
        return element
    }

    /// 无窗的假编辑器（NSTextView 可无窗创建）：只借它占住注册位，不产生真实键盘输入
    @discardableResult
    private func registerFakeEditor(initialText: String = "草稿") -> AnnotationTextView {
        let editor = AnnotationTextEditorView.makeTextView(initialText: initialText, fontSize: 20,
                                                           color: .red, containerWidth: 200)
        manager.registerTextEditor(editor, finish: {})
        return editor
    }

    // MARK: - 编辑态

    func testBeginTextEditingEntersEditingState() {
        let element = makeTextElement(text: "你好")
        manager.elements = [element]

        manager.beginTextEditing(element)

        XCTAssertEqual(manager.selectedTool, .text)
        XCTAssertTrue(manager.isEditingText)
        XCTAssertEqual(manager.selectedElementId, element.id)
    }

    /// 新建的空框：进编辑之前它还不在列表里（视图不再先 addElement——那会让收尾把它当空框删掉）。
    /// 2026-12-09 测试机实测的回归：点一下建不出文字框，当时没有任何单测覆盖"新框"
    func testBeginTextEditingOnNewBlankBoxKeepsIt() {
        var installed = false
        V2PrimaryScreenStateManager.textEscapeHotkey = ({ installed = true; return true }, { installed = false })
        let newBox = DrawingElement(tool: .text, points: [CGPoint(x: 10, y: 10)], color: .red,
                                    lineWidth: 4, text: "", fontSize: 20)

        manager.beginTextEditing(newBox)

        XCTAssertTrue(manager.elements.contains { $0.id == newBox.id }, "新建的空框必须留在列表里")
        XCTAssertTrue(manager.isEditingText)
        XCTAssertEqual(manager.selectedTool, .text)
        XCTAssertTrue(installed, "进入编辑要挂 Esc 热键")
    }

    /// 正在编辑一条没打过字的空框时开始编辑另一条：前一条按空框删掉，后一条进入编辑
    func testSwitchingFromBlankBoxToAnotherTextRemovesTheBlankOne() {
        let first = DrawingElement(tool: .text, points: [CGPoint(x: 10, y: 10)], color: .red,
                                   lineWidth: 4, text: "", fontSize: 20)
        let second = makeTextElement(text: "已有文字")
        manager.elements = [second]
        manager.beginTextEditing(first)

        manager.beginTextEditing(second)

        XCTAssertEqual(manager.elements.map(\.id), [second.id], "没打过字的前一条不留在成品里")
        XCTAssertTrue(manager.isEditingText)
        XCTAssertEqual(manager.selectedElementId, second.id)
    }

    func testCommitBlankTextDeletesElement() {
        let element = makeTextElement(text: "")
        manager.elements = [element]
        manager.beginTextEditing(element)

        manager.commitTextEditing(id: element.id, text: "   ",
                                  layout: AnnotationTextLayoutInfo(containerWidth: 200, contentSize: .zero),
                                  origin: CGPoint(x: 1, y: 1))

        XCTAssertTrue(manager.elements.isEmpty, "落稿全是空白 → 元素应被删掉（空框不留在成品里）")
        XCTAssertFalse(manager.isEditingText)
        XCTAssertNil(manager.selectedElementId)
    }

    func testCommitTextWritesBackTextLayoutAndOrigin() {
        let element = makeTextElement(text: "")
        manager.elements = [element]
        manager.beginTextEditing(element)
        let layout = AnnotationTextLayoutInfo(containerWidth: 200, contentSize: CGSize(width: 100, height: 29))

        manager.commitTextEditing(id: element.id, text: "你好", layout: layout, origin: CGPoint(x: 42, y: 43))

        XCTAssertEqual(manager.elements.count, 1)
        XCTAssertEqual(manager.elements[0].text, "你好")
        XCTAssertEqual(manager.elements[0].textLayout, layout)
        XCTAssertEqual(manager.elements[0].points, [CGPoint(x: 42, y: 43)])
        XCTAssertNil(manager.selectedElementId)
    }

    func testFinishTextEditingCallsHandlerAndIsRepeatable() {
        let element = makeTextElement(text: "你好")
        manager.elements = [element]
        manager.beginTextEditing(element)
        var finishCount = 0
        let editor = AnnotationTextEditorView.makeTextView(initialText: "草稿", fontSize: 20,
                                                           color: .red, containerWidth: 200)
        manager.registerTextEditor(editor, finish: { finishCount += 1 })

        manager.finishTextEditing()
        manager.finishTextEditing()   // 连续调两次不崩
        XCTAssertEqual(finishCount, 2)

        // 编辑器注销后：handler 不再被调，只清编辑态
        manager.unregisterTextEditor(editor)
        manager.finishTextEditing()
        XCTAssertEqual(finishCount, 2)
        XCTAssertNil(manager.selectedElementId, "编辑器已被撤销 → 只清编辑态")
    }

    func testUnregisterOnlyClearsWhenRegisteredEditorMatches() {
        let editor = registerFakeEditor()
        let other = AnnotationTextEditorView.makeTextView(initialText: "", fontSize: 20,
                                                          color: .red, containerWidth: 200)

        manager.unregisterTextEditor(other)   // 注册的不是它 → 不动
        XCTAssertNotNil(manager.activeTextEditor)

        manager.unregisterTextEditor(editor)   // 是它 → 清掉
        XCTAssertNil(manager.activeTextEditor)
        XCTAssertNil(manager.finishTextEditingHandler)
    }

    func testSwitchingToolCommitsDraftFirst() {
        let element = makeTextElement(text: "")
        manager.elements = [element]
        manager.beginTextEditing(element)
        let origin = element.points[0]
        let editor = AnnotationTextEditorView.makeTextView(initialText: "", fontSize: 20,
                                                           color: .red, containerWidth: 200)
        manager.registerTextEditor(editor, finish: {
            self.manager.commitTextEditing(id: element.id, text: "落稿文字",
                                           layout: AnnotationTextLayoutInfo(containerWidth: 200, contentSize: CGSize(width: 80, height: 29)),
                                           origin: origin)
        })

        manager.updateTool(.cursor)

        XCTAssertEqual(manager.elements.first?.text, "落稿文字", "切工具前应先把草稿落稿")
        XCTAssertEqual(manager.selectedTool, .cursor)
        XCTAssertFalse(manager.isEditingText)
    }

    func testResetClearsEditorReferences() {
        _ = registerFakeEditor()

        manager.reset()

        XCTAssertNil(manager.activeTextEditor)
        XCTAssertNil(manager.finishTextEditingHandler)
        XCTAssertFalse(manager.isEditingText)
    }

    func testEscapeWithoutMarkedTextFinishesEditing() {
        let element = makeTextElement(text: "你好")
        manager.elements = [element]
        manager.beginTextEditing(element)
        var finished = false
        let editor = AnnotationTextEditorView.makeTextView(initialText: "草稿", fontSize: 20,
                                                           color: .red, containerWidth: 200)
        manager.registerTextEditor(editor, finish: { finished = true })

        manager.handleTextEditingEscape()   // 假编辑器没有组词 → 直接结束编辑

        XCTAssertTrue(finished)
    }

    /// 落稿入口不在了（刚建框还没注册就被 ⌘S 抢先，或编辑器被撤销）：收尾要自己删掉空框、清选中、卸热键
    func testFinishWithoutEditorRemovesBlankBoxAndUninstallsHotkey() {
        var installed = false
        V2PrimaryScreenStateManager.textEscapeHotkey = ({ installed = true; return true }, { installed = false })
        let element = makeTextElement(text: "")
        manager.elements = [element]
        manager.beginTextEditing(element)
        XCTAssertTrue(installed, "进入编辑要挂 Esc 热键")

        manager.finishTextEditing()         // 没有任何编辑器注册过

        XCTAssertTrue(manager.elements.isEmpty, "没打过字的空框不留在成品里")
        XCTAssertNil(manager.selectedElementId)
        XCTAssertFalse(installed, "结束编辑后 Esc 热键要卸掉")
    }

    /// 选中态被别处直接清掉（绕过了状态机）：下一次 finishTextEditing 仍要把热键卸干净，
    /// 否则之后的 Esc 全被 Carbon 截走、退不出截图
    func testFinishUninstallsHotkeyWhenEditingStateWasClearedElsewhere() {
        var installed = false
        V2PrimaryScreenStateManager.textEscapeHotkey = ({ installed = true; return true }, { installed = false })
        let element = makeTextElement(text: "你好")
        manager.elements = [element]
        manager.beginTextEditing(element)
        XCTAssertTrue(installed)

        manager.selectedElementId = nil      // 绕过状态机
        XCTAssertFalse(manager.isEditingText)

        manager.finishTextEditing()
        XCTAssertFalse(installed, "不在编辑态时热键不该还挂着")
        XCTAssertEqual(manager.elements.first?.text, "你好", "有字的元素不受影响")
    }

    /// 删掉正在编辑的元素（工具栏删除钮走的就是它）：Esc 热键跟着卸
    func testDeletingEditingElementUninstallsHotkey() {
        var installed = false
        V2PrimaryScreenStateManager.textEscapeHotkey = ({ installed = true; return true }, { installed = false })
        let element = makeTextElement(text: "你好")
        manager.elements = [element]
        manager.beginTextEditing(element)
        XCTAssertTrue(installed)

        manager.deleteSelectedElement()

        XCTAssertTrue(manager.elements.isEmpty)
        XCTAssertFalse(installed)
    }

    /// 组词态：monitor 那条路不结束编辑（事件放行给输入法）；Carbon 那条路转交之后编辑还在。
    /// 2026-12-09 测试机实测：系统拼音下组词时按 Esc，编辑框直接没了——转交链上输入法冒回来的
    /// cancelOperation 被当成了"结束编辑"
    func testEscapeDuringCompositionKeepsEditing() {
        let element = makeTextElement(text: "")
        manager.elements = [element]
        manager.beginTextEditing(element)
        var finished = false
        let editor = AnnotationTextEditorView.makeTextView(initialText: "", fontSize: 20,
                                                           color: .red, containerWidth: 200)
        manager.registerTextEditor(editor, finish: { finished = true })
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText(), "测试前提：文本视图处于组词态")

        XCTAssertFalse(manager.handleTextEditingEscapeFromKeyMonitor(), "组词态的 Esc 要放行给输入法，不能吃掉")
        manager.handleTextEditingEscape()          // 撞上组词态的 Carbon 路径：转交（这里没有输入上下文，等于什么都不做）
        XCTAssertFalse(finished, "组词态的 Esc 不能结束编辑")
        XCTAssertTrue(manager.isEditingText)

        editor.unmarkText()
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertTrue(manager.handleTextEditingEscapeFromKeyMonitor(), "不组词了，Esc 才是结束编辑")
        XCTAssertTrue(finished)
    }

    /// 组词期间不挂 Esc 热键（把 Esc 让给输入法），组词结束再挂回来。
    /// 2026-12-09 测试机实测：热键挂着时合成转交的 Esc，系统拼音和微信输入法都不认，组词取消不了
    func testHotkeyIsSuspendedWhileComposing() {
        var installed = false
        V2PrimaryScreenStateManager.textEscapeHotkey = ({ installed = true; return true }, { installed = false })
        let element = makeTextElement(text: "")
        manager.elements = [element]
        manager.beginTextEditing(element)
        let editor = AnnotationTextEditorView.makeTextView(initialText: "", fontSize: 20,
                                                           color: .red, containerWidth: 200)
        manager.registerTextEditor(editor, finish: {})
        editor.onCompositionChanged = { [weak manager] _ in manager?.textCompositionChanged() }
        XCTAssertTrue(installed, "进入编辑要挂 Esc 热键")

        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(installed, "组词期间把 Esc 让给输入法")
        XCTAssertTrue(manager.isEditingText)

        editor.unmarkText()
        XCTAssertTrue(installed, "组词结束重新挂上")
    }

    // MARK: - 键位路由（keyAction 纯函数）

    /// Esc：编辑文字时 = 结束编辑；不在编辑时 = 全局退出阶梯
    func testKeyActionEscapeDependsOnEditingState() {
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 53, commandOnly: false, characters: "\u{1b}",
                                             isEditingText: true, textSelectionActive: false),
            .finishTextEditing)
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 53, commandOnly: false, characters: "\u{1b}",
                                             isEditingText: false, textSelectionActive: false),
            .globalExit)
    }

    /// ⌘C：编辑中且有选区 = 复制文字（归文本框）；编辑中无选区 / 不在编辑 = 复制截图
    func testKeyActionCommandCDependsOnTextSelection() {
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 8, commandOnly: true, characters: "c",
                                             isEditingText: true, textSelectionActive: true),
            .passThrough, "编辑中且有选区 → ⌘C 归文本框（复制文字）")
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 8, commandOnly: true, characters: "c",
                                             isEditingText: true, textSelectionActive: false),
            .copy, "编辑中但没选区 → ⌘C 把截图复制走（落稿先行，正在打的字不丢）")
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 8, commandOnly: true, characters: "c",
                                             isEditingText: false, textSelectionActive: false),
            .copy)
    }

    /// ⌘S / ⌘O / ⌘R：编辑中也照常触发（monitor 会先落稿再执行）
    func testKeyActionSaveOcrRecordAlwaysIntercepted() {
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 1, commandOnly: true, characters: "s",
                                             isEditingText: true, textSelectionActive: true),
            .save)
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 31, commandOnly: true, characters: "o",
                                             isEditingText: true, textSelectionActive: false),
            .ocr)
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 15, commandOnly: true, characters: "r",
                                             isEditingText: true, textSelectionActive: false),
            .record)
    }

    /// ⌘L → 滚动截图（#258，和 PixPin 同一个键位）。编辑中也照常触发
    func testKeyActionCommandLIsScrollCapture() {
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 37, commandOnly: true, characters: "l",
                                             isEditingText: false, textSelectionActive: false),
            .scrollCapture)
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 37, commandOnly: true, characters: "l",
                                             isEditingText: true, textSelectionActive: true),
            .scrollCapture, "编辑中也照常触发（monitor 会先落稿）")
        // 不带 ⌘ 的 L 归文本框
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 37, commandOnly: false, characters: "l",
                                             isEditingText: true, textSelectionActive: false),
            .passThrough)
    }

    /// 其余键一律放行：⌘V / ⌘A / ⌘Z 归文本框，普通字母归输入
    func testKeyActionOtherKeysPassThrough() {
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 9, commandOnly: true, characters: "v",
                                             isEditingText: true, textSelectionActive: false),
            .passThrough)
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 0, commandOnly: true, characters: "a",
                                             isEditingText: true, textSelectionActive: false),
            .passThrough)
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 6, commandOnly: true, characters: "z",
                                             isEditingText: true, textSelectionActive: false),
            .passThrough)
        XCTAssertEqual(
            V2ScreenshotController.keyAction(keyCode: 18, commandOnly: false, characters: "1",
                                             isEditingText: true, textSelectionActive: false),
            .passThrough)
    }

    // MARK: - 字号重量

    /// 档位改字号后 textLayout 必须重新量（折行宽度沿用原值，高度随字号增长）
    func testUpdateElementSizeRemeasuresTextLayout() throws {
        let element = makeTextElement(text: String(repeating: "字", count: 10))
        manager.elements = [element]
        let oldHeight = try XCTUnwrap(manager.elements[0].textLayout).contentSize.height

        manager.updateElementSize(element.id, level: 3)   // → 36 号

        XCTAssertEqual(manager.elements[0].fontSize, 36)
        let newLayout = try XCTUnwrap(manager.elements[0].textLayout)
        let expected = AnnotationTextLayout.contentSize(text: element.text, fontSize: 36,
                                                        containerWidth: newLayout.containerWidth)
        XCTAssertEqual(newLayout.contentSize.height, expected.height, accuracy: 0.01)
        XCTAssertGreaterThan(newLayout.contentSize.height, oldHeight, "同一折行宽度下字号变大，高度应增长")
    }
}
