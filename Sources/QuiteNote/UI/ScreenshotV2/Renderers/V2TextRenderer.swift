import SwiftUI

/// 文本渲染器 - 将文本元素渲染到 Canvas
/// 排版与编辑器共用 AnnotationTextLayout（TextKit 1）：容器宽一致时逐字形一致，
/// 导出的成品和编辑时所见是同一份排版结果
struct V2TextRenderer: ElementRenderer {

    func render(
        element: DrawingElement,
        in context: inout GraphicsContext,
        config: RendererConfig
    ) {
        guard !element.text.isEmpty else { return }
        guard let startPoint = element.points.first else { return }

        // 折行宽度：有排版快照直接用；没有（旧路径建出来的元素）按不折行现量
        let containerWidth = element.textLayout?.containerWidth
            ?? AnnotationTextLayout.unwrappedContainerWidth(text: element.text, fontSize: element.fontSize)
        // origin = 文字内容区（不含内边距）的左上角 = 框原点 + (8, 6)，
        // 与编辑框内 textContainerInset(8, 6) 对齐，提交前后文字位置不变
        let origin = CGPoint(x: startPoint.x + AnnotationTextLayout.horizontalPadding,
                             y: startPoint.y + AnnotationTextLayout.verticalPadding)

        context.withCGContext { cg in
            AnnotationTextLayout.draw(text: element.text, fontSize: element.fontSize, color: element.color,
                                      containerWidth: containerWidth, in: cg, origin: origin)
        }
    }

    static func supports(_ tool: AnnotationTool) -> Bool {
        return tool == .text
    }
}
