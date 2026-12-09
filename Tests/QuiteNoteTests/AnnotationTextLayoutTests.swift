import XCTest
import AppKit
import SwiftUI
@testable import QuiteNote

/// AnnotationTextLayout（文字排版单一真值源）的折行 / 空框 / 落点规则 / 所见即所得测试
final class AnnotationTextLayoutTests: XCTestCase {

    private let fontSize: CGFloat = 20

    // MARK: - 折行

    /// 窄容器：20 个全角字折成两行。期望行数与行高都按本机实测字形度量自适应推算
    /// （系统回退字体的全角字宽随版本在 0.96~1.0em 之间浮动，不能写死"每行 10 字"）
    func testNarrowContainerWrapsToTwoLines() {
        let text = String(repeating: "你", count: 20)
        let single = AnnotationTextLayout.contentSize(text: "你", fontSize: fontSize, containerWidth: 10_000)
        let wrapped = AnnotationTextLayout.contentSize(text: text, fontSize: fontSize, containerWidth: 210)
        let perLine = max(1, Int((210 / max(single.width, 1)).rounded(.down)))
        let lines = Int((CGFloat(text.count) / CGFloat(perLine)).rounded(.up))
        let lineSpacing = fontSize * 0.3
        let expectedHeight = CGFloat(lines) * single.height + CGFloat(lines - 1) * lineSpacing
        XCTAssertEqual(wrapped.height, expectedHeight, accuracy: 1.0, "应折成 \(lines) 行（行与行之间加行距）")
        XCTAssertLessThanOrEqual(wrapped.width, 210 + 0.5, "折行后内容宽不得超过容器宽")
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
        XCTAssertEqual(placed.origin.x + placed.containerWidth + AnnotationTextLayout.horizontalPadding,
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
