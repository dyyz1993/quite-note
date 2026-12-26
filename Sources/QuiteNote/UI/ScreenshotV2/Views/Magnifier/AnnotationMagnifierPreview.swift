import SwiftUI

/// 标注放大镜预览组件（编辑模式下显示）
struct AnnotationMagnifierPreview: View {
    let snapshot: NSImage
    let position: CGPoint  // 源点位置（鼠标位置）
    let canvasSize: CGSize
    let followMouse: Bool  // true=跟随鼠标，false=右上角固定
    let selectionArea: CGRect
    let currentFontSize: CGFloat
    let currentScale: CGFloat
    let color: Color

    var body: some View {
        Canvas { context, _ in
            context.withCGContext { cgContext in
                cgContext.interpolationQuality = .high
                cgContext.setShouldAntialias(true)
                cgContext.setAllowsAntialiasing(true)
            }

            let layout = MagnifierLayout(fontSize: currentFontSize, bounds: selectionArea)
            let center = followMouse ? layout.constrainedCenter(position) : layout.defaultCenter
            if !followMouse {
                // 固定预览的虚线连到圆心，源点画在镜片下方。
                var line = Path()
                line.move(to: position)
                line.addLine(to: center)
                context.stroke(line, with: .color(color.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4, 2]))
                let dot = CGRect(x: position.x - 3, y: position.y - 3, width: 6, height: 6)
                context.fill(Path(ellipseIn: dot), with: .color(color))
            }
            MagnifierRenderer.drawLens(
                in: &context, image: snapshot, canvasSize: canvasSize, layout: layout,
                center: center, source: position, scale: currentScale, color: color
            )
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }
}
