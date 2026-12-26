import SwiftUI

/// V2 截图功能的几何计算辅助扩展
extension V2ScreenshotView {
    /// 计算元素的边界框（用于交互检测）
    /// - Parameters:
    ///   - element: 要计算的绘图元素
    ///   - selection: 当前选区
    ///   - screenSize: 屏幕尺寸
    /// - Returns: 元素的边界矩形
    static func elementBoundingRect(_ element: DrawingElement, selection: CGRect?, screenSize: CGSize) -> CGRect {
        switch element.tool {
        case .magnifier:
            return boundingRectForMagnifier(element, selection: selection, screenSize: screenSize)
        case .text:
            return textBoundingRect(for: element)
        case .steps:
            return boundingRectForSteps(element)
        default:
            return boundingRectForPoints(element.points)
        }
    }

    // MARK: - 私有辅助方法

    /// 计算步骤元素的边界框
    private static func boundingRectForSteps(_ element: DrawingElement) -> CGRect {
        guard let start = element.points.first else { return .zero }
        let radius: CGFloat = 12 // 与 V2StepsRenderer 中的 radius 一致
        return CGRect(x: start.x - radius, y: start.y - radius, width: radius * 2, height: radius * 2)
    }

    /// 文本元素边界框（静态实现，便于单元测试）
    /// 命中框 = 真实排版尺寸：框 = 框原点（points.first）+ AnnotationTextLayout.boxSize，
    /// 与编辑器 / 成品渲染共用同一份排版，选中框 / 点击热区 / 拖动约束不再按字符估算
    static func textBoundingRect(for element: DrawingElement) -> CGRect {
        guard let start = element.points.first else { return .zero }
        return CGRect(origin: start, size: AnnotationTextLayout.boxSize(for: element))
    }

    /// 计算放大镜元素的边界框
    private static func boundingRectForMagnifier(_ element: DrawingElement, selection: CGRect?, screenSize: CGSize) -> CGRect {
        let layout = MagnifierLayout(fontSize: element.fontSize, bounds: selection ?? CGRect(origin: .zero, size: screenSize))
        let circle = layout.circleRect(at: layout.center(offset: element.magnifierOffset))
        guard let start = element.points.first else { return circle }
        return circle.union(MagnifierLayout.sourceHitRect(at: start))
    }

    /// 计算点集的边界框
    private static func boundingRectForPoints(_ points: [CGPoint]) -> CGRect {
        guard !points.isEmpty else { return .zero }

        let xs = points.map { $0.x }
        let ys = points.map { $0.y }
        let minX = xs.min()!
        let minY = ys.min()!

        return CGRect(
            x: minX,
            y: minY,
            width: max(2, xs.max()! - minX),
            height: max(2, ys.max()! - minY)
        )
    }
}

/// 放大镜的位置由选区（无选区时用画布）和字号决定。拖拽、命中、绘制共用同一套坐标。
struct MagnifierLayout {
    let radius: CGFloat
    let bounds: CGRect

    init(fontSize: CGFloat, bounds: CGRect) {
        self.radius = fontSize * 2.5
        self.bounds = bounds
    }

    /// 固定预览直接使用右上角锚点。已放置的放大镜需要在叠加偏移后才约束到边界。
    var defaultCenter: CGPoint {
        let padding: CGFloat = 20
        return CGPoint(x: bounds.maxX - radius - padding, y: bounds.minY + radius + padding)
    }

    func constrainedCenter(_ point: CGPoint) -> CGPoint {
        // 选区小于直径时，保持原来的左边、上边优先。
        CGPoint(
            x: max(bounds.minX + radius, min(bounds.maxX - radius, point.x)),
            y: max(bounds.minY + radius, min(bounds.maxY - radius, point.y))
        )
    }

    func center(offset: CGSize) -> CGPoint {
        constrainedCenter(CGPoint(x: defaultCenter.x + offset.width, y: defaultCenter.y + offset.height))
    }

    func constrainedOffset(_ offset: CGSize) -> CGSize {
        let point = center(offset: offset)
        return CGSize(width: point.x - defaultCenter.x, height: point.y - defaultCenter.y)
    }

    func circleRect(at center: CGPoint) -> CGRect {
        CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    }

    // 按原图的实际像素数分别换算两轴，不能假设 NSImage.size 就是像素尺寸。
    func pixelRect(source: CGPoint, scale: CGFloat, canvasSize: CGSize, pixelSize: CGSize) -> CGRect {
        let sampleRadius = radius / scale
        let scaleX = pixelSize.width / canvasSize.width
        let scaleY = pixelSize.height / canvasSize.height
        return CGRect(
            x: (source.x - sampleRadius) * scaleX,
            y: (source.y - sampleRadius) * scaleY,
            width: sampleRadius * 2 * scaleX,
            height: sampleRadius * 2 * scaleY
        )
    }

    static func sourceHitRect(at point: CGPoint) -> CGRect {
        CGRect(x: point.x - 15, y: point.y - 15, width: 30, height: 30)
    }
}
