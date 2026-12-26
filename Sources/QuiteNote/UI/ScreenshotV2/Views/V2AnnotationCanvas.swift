import SwiftUI

/// V2 标注画布 - 纯渲染层，不处理任何事件
/// ⚠️ 符合架构设计：只负责渲染，事件由 Layer 3 处理
struct V2AnnotationCanvas: View {
    @ObservedObject var stateManager: V2PrimaryScreenStateManager
    let baseImage: NSImage?
    var isExporting: Bool = false // ✨ 新增：是否处于导出模式（导出时隐藏选择框等辅助 UI）

    var body: some View {
        Canvas { context, size in
            // 渲染已有元素
            for element in stateManager.elements {
                // ✨ 修复：仅在非导出模式下过滤掉正在编辑的元素，避免“双重显示”
                if !isExporting {
                    // 只有在【文本工具】模式下且选中该元素时，才跳过 Canvas 渲染
                    // 因为这种情况下我们会显示 AnnotationTextEditorView
                    if element.id == stateManager.selectedElementId && stateManager.selectedTool == .text {
                        continue
                    }
                }
                
                renderElement(element, in: &context, size: size)
            }

            // 渲染正在绘制的元素
            if let current = stateManager.currentElement {
                renderElement(current, in: &context, size: size)
            }
        }
        .allowsHitTesting(false)
    }

    /// 渲染单个标注元素
    /// - Parameters:
    ///   - element: 标注元素
    ///   - context: 图形上下文
    ///   - size: 画布尺寸
    private func renderElement(_ element: DrawingElement, in context: inout GraphicsContext, size: CGSize) {
        let renderer = ElementRendererFactory.renderer(for: element.tool)
        renderer.render(
            element: element,
            in: &context,
            config: RendererConfig(
                canvasSize: size,
                baseImage: baseImage,
                selectionArea: stateManager.selectedArea
            )
        )

        // ✨ 仅在非导出模式下显示选中框和手柄
        if !isExporting && element.id == stateManager.selectedElementId && stateManager.selectedTool == .cursor {
            let baseRect = V2ScreenshotView.elementBoundingRect(
                element, selection: stateManager.selectedArea, screenSize: size
            )
            // 基础选中框
            // 💡 关键修复：马赛克工具不需要额外的 inset，因为它本身就是一个精准的填充区域
            // 其他工具（如画笔、形状）需要稍微扩大一点以便选中
            var rect: CGRect
            if element.tool == .mosaic {
                rect = baseRect
            } else {
                rect = baseRect.insetBy(dx: -4, dy: -4)
            }
            
            // 约束选中框在线框（选区）内
            if let selection = stateManager.selectedArea {
                rect = rect.intersection(selection)
            }
            
            // ✨ 序号工具使用圆形选中框，其他工具使用矩形
            if element.tool == .steps {
                context.stroke(Path(ellipseIn: rect), with: .color(.blue.opacity(0.5)), lineWidth: 1)
            } else {
                context.stroke(Path(rect), with: .color(.blue.opacity(0.5)), lineWidth: 1)
            }
            
            // 绘制四个角的控制点
            // ✨ 序号工具不需要控制点（因为它是固定大小的点击标注）
            if element.tool != .steps {
                let corners = [
                    CGPoint(x: rect.minX, y: rect.minY),
                    CGPoint(x: rect.maxX, y: rect.minY),
                    CGPoint(x: rect.minX, y: rect.maxY),
                    CGPoint(x: rect.maxX, y: rect.maxY)
                ]
                
                for corner in corners {
                    context.fill(Path(ellipseIn: CGRect(x: corner.x - 3, y: corner.y - 3, width: 6, height: 6)), with: .color(.white))
                    context.stroke(Path(ellipseIn: CGRect(x: corner.x - 3, y: corner.y - 3, width: 6, height: 6)), with: .color(.blue), lineWidth: 1)
                }
            }
        }
    }
}
