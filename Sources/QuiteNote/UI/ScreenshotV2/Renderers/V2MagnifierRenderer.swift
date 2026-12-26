import SwiftUI
import CoreGraphics

struct MagnifierRenderer: ElementRenderer {
    func render(
        element: DrawingElement,
        in context: inout GraphicsContext,
        config: RendererConfig
    ) {
        guard let start = element.points.first, let image = config.baseImage else { return }
        let bounds = config.selectionArea ?? CGRect(origin: .zero, size: config.canvasSize)
        let layout = MagnifierLayout(fontSize: element.fontSize, bounds: bounds)
        let center = layout.center(offset: element.magnifierOffset)

        // 成品的连线止于圆周，源点靠近圆心时隐藏连线和圆点。
        let dx = center.x - start.x
        let dy = center.y - start.y
        let distance = hypot(dx, dy)
        let showSource = distance >= layout.radius * 0.8
        if showSource {
            let edge = CGPoint(
                x: center.x - (dx / distance) * layout.radius,
                y: center.y - (dy / distance) * layout.radius
            )
            var line = Path()
            line.move(to: start)
            line.addLine(to: edge)
            context.stroke(line, with: .color(element.color.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4, 2]))
        }

        // 圆点允许独立移动，镜片仍采样最初锁定的位置。
        Self.drawLens(
            in: &context, image: image, canvasSize: config.canvasSize, layout: layout,
            center: center, source: element.magnifierSourcePoint ?? start,
            scale: element.magnifierScale, color: element.color
        )

        if showSource {
            let dot = Path(ellipseIn: CGRect(x: start.x - 3, y: start.y - 3, width: 6, height: 6))
            context.fill(dot, with: .color(element.color))
            context.stroke(dot, with: .color(.black.opacity(0.3)), lineWidth: 0.5)
        }
    }

    /// 预览和成品共用原图像素采样、无 CGImage 时的缩放回退和镜片描边。
    static func drawLens(
        in context: inout GraphicsContext,
        image: NSImage, canvasSize: CGSize, layout: MagnifierLayout,
        center: CGPoint, source: CGPoint, scale: CGFloat, color: Color
    ) {
        let rect = layout.circleRect(at: center)
        let circle = Path(ellipseIn: rect)
        context.drawLayer { layer in
            layer.clip(to: circle)
            if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let pixels = layout.pixelRect(
                    source: source, scale: scale, canvasSize: canvasSize,
                    pixelSize: CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
                )
                if let cropped = cgImage.cropping(to: pixels) {
                    layer.withCGContext { cgContext in
                        cgContext.interpolationQuality = .high
                        cgContext.setShouldAntialias(true)
                        cgContext.setAllowsAntialiasing(true)
                    }
                    layer.draw(Image(decorative: cropped, scale: 1.0, orientation: .up), in: rect)
                }
            } else {
                layer.translateBy(x: center.x - source.x * scale, y: center.y - source.y * scale)
                layer.scaleBy(x: scale, y: scale)
                layer.draw(Image(nsImage: image), in: CGRect(origin: .zero, size: canvasSize))
            }
        }
        context.stroke(circle, with: .color(color), lineWidth: 3)
        context.stroke(circle, with: .color(.gray.opacity(0.3)), lineWidth: 1)
    }
}
