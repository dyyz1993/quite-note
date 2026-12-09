import AppKit
import SwiftUI

/// 文字标注排版的单一真值源
/// 编辑器（NSTextView, TextKit 1）、画布成品渲染（CoreGraphics）、命中框（textBoundingRect）
/// 全部走这里的字体 / 段落 / 折行宽度，保证「编辑时所见 = 提交后画布所见 = 导出成品」逐字形一致。
/// 此前是三套各画各的：编辑用 SwiftUI Text、渲染逐行 Text、命中框按全角 1.0 / 半角 0.6 估算，
/// 中文标注的光标位置、折行位置和点击热区互相对不上。
enum AnnotationTextLayout {
    /// 编辑框内边距：文字内容区 = 框原点 + (8, 6)（沿用旧值，提交后渲染按同一偏移）
    static let horizontalPadding: CGFloat = 8
    static let verticalPadding: CGFloat = 6
    /// 编辑框圆角（仅编辑期的虚线描边用）
    static let cornerRadius: CGFloat = 4
    /// 排版容器高度上限：只约束宽度让文本自然折行，高度给足够大
    static let containerHeightLimit: CGFloat = 1_000_000

    /// 标注统一字体（medium 沿用旧观感）
    static func font(size: CGFloat) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: .medium)
    }

    /// 段落样式：lineSpacing = 字号 × 0.3（沿用旧观感）。
    /// 注意 TextKit 里 lineSpacing 只出现在行与行之间（不叠在最后一行上），
    /// 所以 n 行的实际高度 = n × 行高 + (n-1) × lineSpacing
    static func paragraphStyle(fontSize: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = fontSize * 0.3
        return style
    }

    /// 编辑与渲染共用的全部文字属性
    static func attributes(fontSize: CGFloat, color: Color) -> [NSAttributedString.Key: Any] {
        [
            .font: font(size: fontSize),
            .foregroundColor: NSColor(color),
            .paragraphStyle: paragraphStyle(fontSize: fontSize),
        ]
    }

    /// 标注字体的默认行高（ascender − descender + leading，字号 20 时是 23）。
    /// 只给「空框保底一行高」和「落点计算里一行至少多高」用——实际行高随文字的回退字体走：
    /// 中文落在 PingFang，一行只有 20pt（字号 20 时），英文一行 23pt；行距只加在行与行之间。
    /// 所以非空文本的内容尺寸一律按真实排版量，不要拿这个值去兜底（否则单个中文行的框会比字高出 9pt）
    static func lineHeight(fontSize: CGFloat) -> CGFloat {
        NSLayoutManager().defaultLineHeight(for: font(size: fontSize))
    }

    // MARK: - TextKit 排版

    /// TextKit 1 三件套。与编辑器 NSTextView(usingTextLayoutManager: false) 是同一代排版引擎，
    /// 容器宽度一致时换行位置逐字形一致。调用方必须持有返回的 storage（layoutManager 不持有它）
    static func makeTextKit(text: String, fontSize: CGFloat, color: Color,
                            containerWidth: CGFloat) -> (storage: NSTextStorage, layoutManager: NSLayoutManager, container: NSTextContainer) {
        let storage = NSTextStorage(string: text, attributes: attributes(fontSize: fontSize, color: color))
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: max(1, containerWidth), height: containerHeightLimit))
        container.widthTracksTextView = false   // 折行宽度手动给定，量出来的就是真值
        container.heightTracksTextView = false
        container.lineFragmentPadding = 0       // 与编辑器一致：文字贴容器左缘
        layoutManager.addTextContainer(container)
        return (storage, layoutManager, container)
    }

    /// 内容尺寸（不含内边距），按真实排版量。空文本保住一行高度：
    /// 编辑框不能塌成细条（旧版空框只有一条 2pt 细线就是这个原因）
    static func contentSize(text: String, fontSize: CGFloat, containerWidth: CGFloat) -> CGSize {
        let kit = makeTextKit(text: text, fontSize: fontSize, color: .black, containerWidth: containerWidth)
        kit.layoutManager.ensureLayout(for: kit.container)
        var size = kit.layoutManager.usedRect(for: kit.container).size
        if text.isEmpty {
            size.height = max(size.height, lineHeight(fontSize: fontSize))
        }
        return size
    }

    /// 框尺寸 = 内容尺寸 + 2 × 内边距（含内边距，即编辑框 / 命中框的实际大小）
    static func boxSize(text: String, fontSize: CGFloat, containerWidth: CGFloat) -> CGSize {
        let content = contentSize(text: text, fontSize: fontSize, containerWidth: containerWidth)
        return CGSize(width: content.width + 2 * horizontalPadding,
                      height: content.height + 2 * verticalPadding)
    }

    /// 没排过版（textLayout == nil，旧路径建出来的元素）时的折行宽度：按不折行量，
    /// 各行实际宽度最大值向上取整 + 1
    static func unwrappedContainerWidth(text: String, fontSize: CGFloat) -> CGFloat {
        let kit = makeTextKit(text: text, fontSize: fontSize, color: .black, containerWidth: containerHeightLimit)
        kit.layoutManager.ensureLayout(for: kit.container)
        return ceil(kit.layoutManager.usedRect(for: kit.container).width) + 1
    }

    /// 元素的框尺寸：有排版快照直接用，没有就按不折行现量
    static func boxSize(for element: DrawingElement) -> CGSize {
        if let layout = element.textLayout {
            return CGSize(width: layout.contentSize.width + 2 * horizontalPadding,
                          height: layout.contentSize.height + 2 * verticalPadding)
        }
        return boxSize(text: element.text, fontSize: element.fontSize,
                       containerWidth: unwrappedContainerWidth(text: element.text, fontSize: element.fontSize))
    }

    /// 按 element 当前的文字 / 字号重新排版并写回快照（折行宽度沿用已有值）。
    /// 字号从工具栏改了之后必须重量，命中框才不会停留在旧字号的尺寸上
    static func measure(element: inout DrawingElement) {
        let width = element.textLayout?.containerWidth
            ?? unwrappedContainerWidth(text: element.text, fontSize: element.fontSize)
        let content = contentSize(text: element.text, fontSize: element.fontSize, containerWidth: width)
        element.textLayout = AnnotationTextLayoutInfo(containerWidth: width, contentSize: content)
    }

    // MARK: - 成品渲染

    /// 画到 CoreGraphics 上下文。坐标系左上原点、y 向下（SwiftUI Canvas 的 withCGContext 就是这种）。
    /// origin = 文字内容区（不含内边距）的左上角，即框原点 + (8, 6)
    static func draw(text: String, fontSize: CGFloat, color: Color, containerWidth: CGFloat,
                     in cgContext: CGContext, origin: CGPoint) {
        let kit = makeTextKit(text: text, fontSize: fontSize, color: color, containerWidth: containerWidth)
        kit.layoutManager.ensureLayout(for: kit.container)
        // 用 flipped: true 包一层：CoreGraphics 上下文是左上原点，AppKit 绘制按同一约定落字形
        let graphicsContext = NSGraphicsContext(cgContext: cgContext, flipped: true)
        let saved = NSGraphicsContext.current
        NSGraphicsContext.current = graphicsContext
        defer { NSGraphicsContext.current = saved }
        let glyphRange = kit.layoutManager.glyphRange(for: kit.container)
        kit.layoutManager.drawGlyphs(forGlyphRange: glyphRange, at: origin)
    }

    // MARK: - 新建文字框的落点与折行宽度

    /// 新建文字框的位置 + 折行宽度（纯函数）。返回的 origin 是「框」的左上角，与 element.points.first 语义一致：
    /// - 从点击处开始，向右最多到选区右缘（框的右缘给选区留 8pt），到宽度自动折行
    /// - 点得离右缘太近时，框整体左移（右缘贴住 rightLimit），不越过选区左缘
    /// - 选区本身太窄就占满选区宽
    /// - 竖直方向保证放得下一行：贴近选区下缘时上移（框的底部给选区留 6pt），上缘不越过选区上缘
    /// 不变量：origin.x + containerWidth + 2 × horizontalPadding ≤ selection.maxX - horizontalPadding，
    /// 即文字框整体不出选区
    static func placement(at point: CGPoint, in selection: CGRect, fontSize: CGFloat) -> (origin: CGPoint, containerWidth: CGFloat) {
        let pad = horizontalPadding
        let lineHeight = self.lineHeight(fontSize: fontSize)
        // 框的右缘最多到这里；框的底部给选区下缘留 verticalPadding
        let originY = min(max(selection.minY, point.y),
                          max(selection.minY, selection.maxY - verticalPadding - (lineHeight + 2 * verticalPadding)))

        let rightLimit = selection.maxX - pad   // 框（含右内边距）的右缘最多到这里
        let leftMost = selection.minX + pad     // 框（含左内边距）的左缘最早到这里
        let minWidth = max(120, fontSize * 6)   // 以下都是「容器宽」（不含内边距）
        let maxWidth = max(320, fontSize * 24)

        // 选区太窄：占满选区宽
        if rightLimit - leftMost <= minWidth + 2 * pad {
            let originX = leftMost
            return (CGPoint(x: originX, y: originY), max(20, rightLimit - originX - 2 * pad))
        }

        // 常规：从点击处向右铺，到 rightLimit 或 maxWidth 为止
        let available = rightLimit - point.x - 2 * pad
        if available >= minWidth {
            return (CGPoint(x: point.x, y: originY), min(available, maxWidth))
        }

        // 离右缘太近：框右缘贴住 rightLimit 整体左移
        let originX = max(leftMost, rightLimit - minWidth - 2 * pad)
        return (CGPoint(x: originX, y: originY), rightLimit - originX - 2 * pad)
    }
}
