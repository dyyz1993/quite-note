import XCTest
import AppKit
import SwiftUI
@testable import QuiteNote

/// AnnotationTextLayout（文字排版单一真值源）的折行 / 空框 / 落点规则 / 所见即所得测试
final class AnnotationTextLayoutTests: XCTestCase {

    private let fontSize: CGFloat = 20

    // MARK: - 折行

    /// 窄容器：20 个全角字折成两行——高度和「显式换成两行」的同一份文字一样，且比一行多
    /// （不断言具体像素：行高随回退字体走，中文一行 20pt、英文一行 23pt，2026-12-09 实测）
    func testNarrowContainerWrapsToTwoLines() {
        let line = String(repeating: "你", count: 10)
        let explicitTwoLines = AnnotationTextLayout.contentSize(text: line + "\n" + line, fontSize: fontSize, containerWidth: 10_000)
        let single = AnnotationTextLayout.contentSize(text: "你", fontSize: fontSize, containerWidth: 10_000)
        let wrapped = AnnotationTextLayout.contentSize(text: line + line, fontSize: fontSize, containerWidth: 210)
        XCTAssertEqual(wrapped.height, explicitTwoLines.height, accuracy: 0.5, "折成两行后的高度应等于显式换行的两行")
        XCTAssertGreaterThan(wrapped.height, single.height + fontSize * 0.3, "不止一行")
        XCTAssertLessThanOrEqual(wrapped.width, 210 + 0.5, "折行后内容宽不得超过容器宽")
    }

    /// 单个中文行的内容高就是 TextKit 给这一行排出来的高度，不被兜底值垫高——
    /// 虚高的框会让编辑框上下留白不对称（2026-12-09 单测在 CI 上红过一次才发现）。
    /// 行高本身跟系统的字体走：同一份代码，macOS 26 上中文一行 20pt、macOS 15 上 23pt。
    /// 所以期望值当场用 TextKit 量，不写死数字——2026-12-10 v1.13.0 第一次发版就栽在
    /// 写死的 20 上（发版的单测跑在托管的 macos-15，开发机的 CI 全绿）
    func testSingleChineseLineIsNotPaddedToFallbackHeight() {
        let text = "你好世界"
        let kit = AnnotationTextLayout.makeTextKit(text: text, fontSize: fontSize, color: .red, containerWidth: 10_000)
        kit.layoutManager.ensureLayout(for: kit.container)
        let typesetHeight = kit.layoutManager.usedRect(for: kit.container).height

        let single = AnnotationTextLayout.contentSize(text: text, fontSize: fontSize, containerWidth: 10_000)
        XCTAssertEqual(single.height, typesetHeight, accuracy: 0.01, "内容高就是这一行排出来的高度，不垫也不裁")

        // 这一行比标注字体的默认行高矮的系统上（macOS 26：20 < 23）：不垫到默认行高
        let fallback = AnnotationTextLayout.lineHeight(fontSize: fontSize)
        if typesetHeight < fallback - 0.5 {
            XCTAssertLessThan(single.height, fallback, "中文行比标注字体的默认行高还矮，不该被垫到 \(fallback)")
        }
    }

    /// 宽容器：一行放得下，高度就是单行高
    func testWideContainerKeepsSingleLine() {
        let text = String(repeating: "你", count: 20)
        let single = AnnotationTextLayout.contentSize(text: "你", fontSize: fontSize, containerWidth: 10_000)
        let unwrapped = AnnotationTextLayout.contentSize(text: text, fontSize: fontSize, containerWidth: 500)
        XCTAssertEqual(unwrapped.height, single.height, accuracy: 1.0)
        XCTAssertGreaterThan(unwrapped.width, 4 * fontSize, "20 个全角字必然宽于 4em")
    }

    // MARK: - 空文本

    /// 空文本：内容宽 0、高度保住一行——编辑框不能塌成细条（旧版空框只有 2pt 细条的病根）
    func testEmptyTextKeepsOneLineHeight() {
        let content = AnnotationTextLayout.contentSize(text: "", fontSize: fontSize, containerWidth: 200)
        XCTAssertEqual(content.width, 0, accuracy: 0.5)
        XCTAssertEqual(content.height, AnnotationTextLayout.lineHeight(fontSize: fontSize), accuracy: 0.5)

        let box = AnnotationTextLayout.boxSize(text: "", fontSize: fontSize, containerWidth: 200)
        XCTAssertEqual(box.width, 2 * AnnotationTextLayout.horizontalPadding, accuracy: 0.5)
        XCTAssertEqual(box.height, AnnotationTextLayout.lineHeight(fontSize: fontSize) + 2 * AnnotationTextLayout.verticalPadding, accuracy: 0.5)
    }

    // MARK: - 新建框落点（placement）

    /// 不变量（正常情形）：origin.x + containerWidth + 2 × 水平内边距 ≤ selection.maxX - 水平内边距，
    /// 即文字框整体不出选区（右缘给选区留 8pt）
    private func assertPlacementStaysInsideSelection(_ placed: (origin: CGPoint, containerWidth: CGFloat),
                                                     selection: CGRect, line: UInt = #line) {
        XCTAssertLessThanOrEqual(placed.origin.x + placed.containerWidth + 2 * AnnotationTextLayout.horizontalPadding,
                                 selection.maxX - AnnotationTextLayout.horizontalPadding + 0.01,
                                 "文字框整体不得超出选区", line: line)
        XCTAssertGreaterThanOrEqual(placed.origin.x, selection.minX + AnnotationTextLayout.horizontalPadding - 0.01,
                                    "框左缘不得越过选区左缘", line: line)
        XCTAssertGreaterThanOrEqual(placed.origin.y, selection.minY, "上缘不得越过选区上缘", line: line)
    }

    /// 常规：origin = 点击处，available 超过 maxWidth 时被 maxWidth 封顶
    func testPlacementRegularCappedAtMaxWidth() {
        let selection = CGRect(x: 100, y: 200, width: 800, height: 600)
        let placed = AnnotationTextLayout.placement(at: CGPoint(x: 300, y: 300), in: selection, fontSize: fontSize)
        XCTAssertEqual(placed.origin, CGPoint(x: 300, y: 300))
        // available = rightLimit(892) - 300 - 2×8 = 576 → maxWidth = max(320, 20 × 24) = 480
        XCTAssertEqual(placed.containerWidth, 480, accuracy: 0.01)
        assertPlacementStaysInsideSelection(placed, selection: selection)
    }

    /// available 不足 maxWidth：原样使用（不封顶）
    func testPlacementNotCappedWhenAvailableBelowMaxWidth() {
        let selection = CGRect(x: 100, y: 200, width: 800, height: 600)
        let placed = AnnotationTextLayout.placement(at: CGPoint(x: 500, y: 300), in: selection, fontSize: fontSize)
        XCTAssertEqual(placed.origin.x, 500, accuracy: 0.01)
        XCTAssertEqual(placed.containerWidth, 376, accuracy: 0.01, "rightLimit(892) - 500 - 2×8")
        assertPlacementStaysInsideSelection(placed, selection: selection)
    }

    /// 离右缘太近：框右缘贴住 rightLimit 整体左移，不越过选区左缘
    func testPlacementNearRightEdgeSnapsLeftWithinSelection() {
        let selection = CGRect(x: 100, y: 200, width: 800, height: 600)
        let placed = AnnotationTextLayout.placement(at: CGPoint(x: 850, y: 300), in: selection, fontSize: fontSize)
        XCTAssertEqual(placed.origin.x, 756, accuracy: 0.01, "rightLimit(892) - minWidth(120) - 2×8")
        XCTAssertEqual(placed.containerWidth, 120, accuracy: 0.01)
        // 框右缘（含内边距）正好贴住 rightLimit
        XCTAssertEqual(placed.origin.x + placed.containerWidth + 2 * AnnotationTextLayout.horizontalPadding,
                       selection.maxX - AnnotationTextLayout.horizontalPadding, accuracy: 0.01)
        assertPlacementStaysInsideSelection(placed, selection: selection)
    }

    /// 选区太窄：占满选区宽（框含内边距后贴满左右）
    func testPlacementInNarrowSelectionFillsSelectionWidth() {
        let selection = CGRect(x: 100, y: 200, width: 100, height: 600)
        let placed = AnnotationTextLayout.placement(at: CGPoint(x: 150, y: 300), in: selection, fontSize: fontSize)
        XCTAssertEqual(placed.origin.x, 108, accuracy: 0.01)
        XCTAssertEqual(placed.containerWidth, 68, accuracy: 0.01, "max(20, rightLimit - origin - 2×padding)")
        assertPlacementStaysInsideSelection(placed, selection: selection)
    }

    /// 离下缘太近：上移到框底部给选区下缘留 6pt（上缘不越过选区上缘）
    func testPlacementNearBottomLiftsBoxToKeepLineVisible() {
        let selection = CGRect(x: 100, y: 200, width: 800, height: 100)
        let boxHeight = AnnotationTextLayout.lineHeight(fontSize: fontSize) + 2 * AnnotationTextLayout.verticalPadding
        let placed = AnnotationTextLayout.placement(at: CGPoint(x: 300, y: 290), in: selection, fontSize: fontSize)
        XCTAssertEqual(placed.origin.y, selection.maxY - AnnotationTextLayout.verticalPadding - boxHeight, accuracy: 0.01,
                       "上移到框底部留 6pt")
        XCTAssertGreaterThanOrEqual(placed.origin.y, selection.minY)
        // 横向不受影响
        XCTAssertEqual(placed.origin.x, 300, accuracy: 0.01)
        assertPlacementStaysInsideSelection(placed, selection: selection)
    }

    /// 选区高度不足一行：origin 钳在选区上缘（不越过）
    func testPlacementClampsToSelectionTopWhenTooShort() {
        let selection = CGRect(x: 100, y: 200, width: 800, height: 30)
        let boxHeight = AnnotationTextLayout.lineHeight(fontSize: fontSize) + 2 * AnnotationTextLayout.verticalPadding
        let placed = AnnotationTextLayout.placement(at: CGPoint(x: 300, y: 220), in: selection, fontSize: fontSize)
        XCTAssertEqual(placed.origin.y,
                       max(selection.minY, selection.maxY - AnnotationTextLayout.verticalPadding - boxHeight), accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(placed.origin.y, selection.minY)
        assertPlacementStaysInsideSelection(placed, selection: selection)
    }

    // MARK: - 重量（measure）

    /// measure 沿用原折行宽度，只按新字号重量内容尺寸
    func testMeasureKeepsContainerWidthAndRemeasuresContent() {
        var element = DrawingElement(tool: .text, points: [CGPoint(x: 0, y: 0)], color: .red,
                                     lineWidth: 4, text: String(repeating: "字", count: 8), fontSize: fontSize)
        AnnotationTextLayout.measure(element: &element)
        let firstWidth = element.textLayout?.containerWidth
        XCTAssertNotNil(firstWidth, "量过之后必须有排版快照")

        element.fontSize = 36
        AnnotationTextLayout.measure(element: &element)

        XCTAssertEqual(element.textLayout?.containerWidth, firstWidth, "重量沿用原折行宽度")
        XCTAssertEqual(element.textLayout?.contentSize.height ?? 0,
                       AnnotationTextLayout.contentSize(text: element.text, fontSize: 36,
                                                        containerWidth: firstWidth ?? 1).height,
                       accuracy: 0.01)
    }

    // MARK: - 输入法组词

    /// 组词里的文字也算内容，框要跟着长：组词（setMarkedText）不走 didChangeText，
    /// 2026-12-09 测试机实测编辑框宽度停在空框的 16pt，拼音被框裁掉
    func testMarkedTextGrowsTheEditorBox() {
        let editor = AnnotationTextEditorView.makeTextView(initialText: "", fontSize: fontSize,
                                                           color: .red, containerWidth: 300)
        XCTAssertEqual(editor.frame.width, 2 * AnnotationTextLayout.horizontalPadding, accuracy: 0.5, "空框只有内边距宽")

        editor.setMarkedText("ni hao", selectedRange: NSRange(location: 6, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        let expected = AnnotationTextLayout.boxSize(text: "ni hao", fontSize: fontSize, containerWidth: 300).width
        XCTAssertEqual(editor.frame.width, expected, accuracy: 0.5, "组词后框宽跟着拼音长")

        editor.unmarkText()
        XCTAssertEqual(editor.frame.width, expected, accuracy: 0.5, "上屏 / 取消组词后框仍然包得住文字")

        // 输入法上屏（输入上下文调 insertText）：同样要重量（didChangeText）
        (editor as NSTextInputClient).insertText("你好", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(editor.string, "ni hao你好")
        XCTAssertEqual(editor.frame.width,
                       AnnotationTextLayout.boxSize(text: "ni hao你好", fontSize: fontSize, containerWidth: 300).width,
                       accuracy: 0.5, "上屏之后框跟着长")
    }

    // MARK: - 所见即所得钉子

    /// 编辑器（NSTextView, TextKit 1）与 AnnotationTextLayout 的排版必须逐字形相等——
    /// 这是"编辑器和成品共用同一份排版"的回归钉子：断言 usedRect 逐维相等 + 全部字形位置相等
    func testEditorAndRendererShareIdenticalLayout() throws {
        let text = "你好世界 Hello world\n第二行文字再长一点用来折行"
        let width: CGFloat = 150
        let color = Color.red

        let contentSize = AnnotationTextLayout.contentSize(text: text, fontSize: fontSize, containerWidth: width)

        let editor = AnnotationTextEditorView.makeTextView(initialText: text, fontSize: fontSize,
                                                           color: color, containerWidth: width)
        let layoutManager = try XCTUnwrap(editor.layoutManager)
        let container = try XCTUnwrap(editor.textContainer)
        layoutManager.ensureLayout(for: container)
        let editorSize = layoutManager.usedRect(for: container)
        XCTAssertEqual(editorSize.width, contentSize.width, accuracy: 0.01, "编辑器与成品排版的内容宽必须一致")
        XCTAssertEqual(editorSize.height, contentSize.height, accuracy: 0.01, "编辑器与成品排版的内容高必须一致")

        // 逐字形位置相等
        let kit = AnnotationTextLayout.makeTextKit(text: text, fontSize: fontSize, color: color, containerWidth: width)
        kit.layoutManager.ensureLayout(for: kit.container)
        XCTAssertEqual(layoutManager.numberOfGlyphs, kit.layoutManager.numberOfGlyphs, "字形数必须一致")
        for index in 0..<layoutManager.numberOfGlyphs {
            let editorLocation = layoutManager.location(forGlyphAt: index)
            let rendererLocation = kit.layoutManager.location(forGlyphAt: index)
            XCTAssertEqual(editorLocation.x, rendererLocation.x, accuracy: 0.01, "字形 \(index) 的 x 不一致")
            XCTAssertEqual(editorLocation.y, rendererLocation.y, accuracy: 0.01, "字形 \(index) 的 y 不一致")
        }
    }
}
