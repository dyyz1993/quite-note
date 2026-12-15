import AppKit
import SwiftUI
import XCTest
@testable import QuiteNote

/// 「文字颜色」按钮自绘（issue #77）。原来用的是 SwiftUI 的 `Menu` + `.borderlessButton`：
/// 系统的菜单按钮会在调色板图标后面画一圈深色底，和同一排细线图标按钮不统一。
/// 这里不进窗口，直接把按钮画成位图来量。
@MainActor
final class StickyNoteTextColorButtonTests: XCTestCase {

    private func renderPixels(of view: NSView, size: CGFloat = 16) throws -> NSBitmapImageRep {
        view.frame = NSRect(x: 0, y: 0, width: size, height: size)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds), "不进窗口也要能画成位图")
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// 图标区域（中间 iconSize × iconSize）之外的不透明像素数——按钮自己画的「底」都算在这里
    private func opaquePixelsOutsideIcon(in rep: NSBitmapImageRep) -> Int {
        let iconRatio = StickyNoteTextColorButtonView.iconSize / 16
        let margin = (1 - iconRatio) / 2
        var count = 0
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh {
                let fx = (CGFloat(x) + 0.5) / CGFloat(rep.pixelsWide)
                let fy = (CGFloat(y) + 0.5) / CGFloat(rep.pixelsHigh)
                let insideIcon = fx > margin && fx < 1 - margin && fy > margin && fy < 1 - margin
                guard !insideIcon else { continue }
                if let alpha = rep.colorAt(x: x, y: y)?.alphaComponent, alpha > 0.05 { count += 1 }
            }
        }
        return count
    }

    func testButtonDrawsNoBackgroundOfItsOwn() throws {
        let rep = try renderPixels(of: StickyNoteTextColorButtonView())
        XCTAssertEqual(opaquePixelsOutsideIcon(in: rep), 0, "按钮只能画图标，图标外面（四角和四条边）必须透明")
    }

    /// 已知坏样本：故意在图标后面画一圈深色底的按钮。上面的量法必须能把它量出来，
    /// 否则「透明」只说明什么都没画
    private final class DarkBackdropView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.setFill()
            NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
        }
    }

    func testTheMeasurementDetectsADarkBackdrop() throws {
        let rep = try renderPixels(of: DarkBackdropView())
        XCTAssertGreaterThan(opaquePixelsOutsideIcon(in: rep), 0, "深色底要被量出来")
    }

    func testIconIsDrawnWhenTheIconBundleIsReachable() throws {
        // 单测进程里不一定找得到 Lucide 资源包（打包后的 App 里才有）；找得到就要求图标真的画出来
        guard LucideView.templateImage(for: .palette) != nil else {
            throw XCTSkip("测试进程里找不到 Lucide 资源包，图标是否画出来由测试机截图验证")
        }
        let rep = try renderPixels(of: StickyNoteTextColorButtonView())
        let iconRatio = StickyNoteTextColorButtonView.iconSize / 16
        var opaqueInside = 0
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh {
                let fx = (CGFloat(x) + 0.5) / CGFloat(rep.pixelsWide)
                let fy = (CGFloat(y) + 0.5) / CGFloat(rep.pixelsHigh)
                let margin = (1 - iconRatio) / 2
                guard fx > margin, fx < 1 - margin, fy > margin, fy < 1 - margin else { continue }
                if let alpha = rep.colorAt(x: x, y: y)?.alphaComponent, alpha > 0.5 { opaqueInside += 1 }
            }
        }
        XCTAssertGreaterThan(opaqueInside, 0, "找得到图标原图时，按钮中间要有不透明的图标像素")
    }

    func testClickDoesNotTakeKeyboardFocusFromTheEditor() {
        XCTAssertFalse(StickyNoteTextColorButtonView().acceptsFirstResponder, "点这个按钮不能把键盘焦点从正文里拿走")
    }

    func testOptionsAreTheFourTextColorsWithValidHex() {
        let colors = StickyNoteTextColorOptions.colors
        XCTAssertEqual(colors.count, 4)
        XCTAssertEqual(colors.map(\.hex), ["FACC15", "60A5FA", "4ADE80", "F87171"], "和工具栏文字颜色的四个选项一致（按住拖过去选的就是这四个）")
        for color in colors {
            XCTAssertNotNil(StickyNoteMarkdown.color(fromHex: color.hex), "\(color.hex) 要能当文字颜色用")
            XCTAssertFalse(color.name.isEmpty)
        }
    }

    /// 常规工具栏里不再有系统菜单按钮当「文字颜色」：按钮是 16pt 的自绘视图，
    /// 常规栏在默认宽度下仍然放得下（换掉之后只可能更窄）
    func testRegularToolbarStillFitsAfterTheSwap() {
        let toolbar = StickyNoteToolbar(note: .constant(StickyNoteModel()), onCommand: { _ in })
        let width = NSHostingController(rootView: toolbar).sizeThatFits(in: CGSize(width: StickyNoteGeometry.defaultSize.width, height: 60)).width
        XCTAssertEqual(width, StickyNoteGeometry.defaultSize.width, accuracy: 0.5)
    }
}
