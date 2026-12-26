import SwiftUI

// MARK: - Element Renderer Protocol

/// 元素渲染器协议
protocol ElementRenderer {
    /// 渲染元素到 Canvas
    /// - Parameters:
    ///   - element: 要渲染的绘图元素
    ///   - context: Canvas 图形上下文
    ///   - config: 渲染配置
    func render(
        element: DrawingElement,
        in context: inout GraphicsContext,
        config: RendererConfig
    )
}

// MARK: - Renderer Configuration

/// 渲染器配置
struct RendererConfig {
    let canvasSize: CGSize
    let baseImage: NSImage?
    let selectionArea: CGRect?  // ✨ 选区信息（用于放大镜等元素）
}

// MARK: - Renderer Factory

/// 渲染器工厂
struct ElementRendererFactory {
    static func renderer(for tool: AnnotationTool) -> any ElementRenderer {
        switch tool {
        case .rectangle, .circle, .line, .dashedLine:
            return ShapeRenderer()
        case .arrow:
            return ArrowRenderer()
        case .pen:
            return PenRenderer()
        case .steps:
            return StepsRenderer()
        case .mosaic:
            return MosaicRenderer()
        case .magnifier:
            return MagnifierRenderer()
        case .spotlight:
            return SpotlightRenderer()
        case .text:
            return V2TextRenderer()
        case .cursor:
            return SelectionRenderer()
        }
    }
}

/// 选择工具不产生绘制内容。返回空渲染器可容忍旧数据或异常状态，避免截图进程崩溃。
private struct SelectionRenderer: ElementRenderer {
    func render(
        element: DrawingElement,
        in context: inout GraphicsContext,
        config: RendererConfig
    ) {}
}
