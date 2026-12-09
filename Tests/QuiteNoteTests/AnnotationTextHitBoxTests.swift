import XCTest
import AppKit
@testable import QuiteNote

/// 文字标注命中框 = 真实排版尺寸（AnnotationTextLayout，TextKit 1）
///
/// 背景：旧实现按"全角 1.0 / 半角 0.6 字号"估算宽高，与真实排版对不上，点击热区偏移；
/// 现在编辑器、成品渲染、命中框共用同一份排版结果。
/// 断言按本机实测字形度量自适应（系统回退字体的全角字宽随版本在 0.96~1.0em 之间浮动，
/// 不能写死 96 这种估算值），"真不真"由 AnnotationTextLayoutTests 的所见即所得钉子兜底。
final class AnnotationTextHitBoxTests: XCTestCase {

    private func makeTextElement(_ text: String, fontSize: CGFloat = 20) -> DrawingElement {
        DrawingElement(
            tool: .text,
            points: [CGPoint(x: 5, y: 5)],
            color: .red,
            lineWidth: 4,
            text: text,
            fontSize: fontSize
        )
    }

    /// 没排过版的元素：按不折行现量。宽度 = 内容宽 + 2 × 水平内边距；
    /// 全角字符单字宽应接近 1em（≥ 0.9em），且不偏离旧估算值 96 太远
    func testChineseTextWidthUsesRealLayout() {
        let rect = V2ScreenshotView.textBoundingRect(for: makeTextElement("你好世界"))
        let contentWidth = AnnotationTextLayout.contentSize(
            text: "你好世界", fontSize: 20,
            containerWidth: AnnotationTextLayout.unwrappedContainerWidth(text: "你好世界", fontSize: 20)).width
        XCTAssertEqual(rect.width, contentWidth + 16, accuracy: 0.5, "命中框宽 = 真实内容宽 + 2 × 水平内边距")
        XCTAssertGreaterThanOrEqual(contentWidth, 4 * 20 * 0.9, "全角字符单字宽应接近 1em（≥0.9em）")
        XCTAssertLessThanOrEqual(rect.width, 96 + 8, "不应比旧估算（4 × 1.0 × 20 + 16 = 96）宽出太多")
    }

    /// 英文文本：真实排版比旧的 0.6 估算（5 × 20 × 0.6 + 16 = 76）更窄，且与 boxSize 一致
    func testEnglishTextIsNarrowerThanOldEstimate() {
        let rect = V2ScreenshotView.textBoundingRect(for: makeTextElement("Hello"))
        XCTAssertLessThan(rect.width, 76, "真实排版应比旧的 76 估算值更窄")
        let expected = AnnotationTextLayout.boxSize(
            text: "Hello", fontSize: 20,
            containerWidth: AnnotationTextLayout.unwrappedContainerWidth(text: "Hello", fontSize: 20))
        XCTAssertEqual(rect.width, expected.width, accuracy: 0.01)
        XCTAssertEqual(rect.height, expected.height, accuracy: 0.01)
    }

    /// 显式换行：高度 = 2 × 行高 + 1 × 行距 + 2 × 垂直内边距（行高按本机字形度量自适应）；
    /// 宽度取最宽行
    func testMultilineUsesRealLineHeights() {
        let rect = V2ScreenshotView.textBoundingRect(for: makeTextElement("你\n你好你好"))
        let singleLineHeight = AnnotationTextLayout.contentSize(text: "你", fontSize: 20, containerWidth: 10_000).height
        let lineSpacing = 20 * 0.3
        // TextKit 里 lineSpacing 只出现在行与行之间（不叠在最后一行上）
        XCTAssertEqual(rect.height, 2 * singleLineHeight + lineSpacing + 12, accuracy: 1.0,
                       "两行高度 = 2 × 行高 + 1 × 行距 + 2 × 垂直内边距")
        let widest = AnnotationTextLayout.contentSize(
            text: "你好你好", fontSize: 20,
            containerWidth: AnnotationTextLayout.unwrappedContainerWidth(text: "你好你好", fontSize: 20)).width
        XCTAssertEqual(rect.width, widest + 16, accuracy: 0.5, "宽度取最宽行")
    }

    /// 有排版快照的元素：直接用快照，不再现量
    func testElementWithLayoutSnapshotUsesSnapshotDirectly() {
        var element = makeTextElement("示例文字")
        element.textLayout = AnnotationTextLayoutInfo(containerWidth: 300, contentSize: CGSize(width: 123, height: 45))
        let rect = V2ScreenshotView.textBoundingRect(for: element)
        XCTAssertEqual(rect.width, 123 + 16, accuracy: 0.01)
        XCTAssertEqual(rect.height, 45 + 12, accuracy: 0.01)
    }
}
