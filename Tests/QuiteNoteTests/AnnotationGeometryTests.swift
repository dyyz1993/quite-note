import XCTest
import AppKit
import SwiftUI
@testable import QuiteNote

@MainActor
final class AnnotationGeometryTests: XCTestCase {
    private let screen = CGSize(width: 800, height: 600)
    private let selection = CGRect(x: 100, y: 50, width: 400, height: 300)

    func testMagnifierUsesSelectionThenIncludesSourceHitArea() {
        var element = DrawingElement(tool: .magnifier, points: [], color: .red, lineWidth: 1, fontSize: 20)
        // 半径 50，右上角内边距 20。没有选区时按整张画布计算。
        XCTAssertEqual(V2ScreenshotView.elementBoundingRect(element, selection: nil, screenSize: screen),
                       CGRect(x: 680, y: 20, width: 100, height: 100))
        element.points = [CGPoint(x: 150, y: 300)]
        element.magnifierOffset = CGSize(width: -30, height: 40)
        // 镜片 (350, 110)–(450, 210)，源点热区 (135, 285)–(165, 315)。
        XCTAssertEqual(V2ScreenshotView.elementBoundingRect(element, selection: selection, screenSize: screen),
                       CGRect(x: 135, y: 110, width: 315, height: 205))
    }

    func testDraggingClampsAgainstAllEdgesAndStoresRelativeOffset() {
        let layout = MagnifierLayout(fontSize: 20, bounds: selection)
        XCTAssertEqual(layout.defaultCenter, CGPoint(x: 430, y: 120))
        let lowerLeft = layout.constrainedOffset(CGSize(width: -900, height: 900))
        XCTAssertEqual(lowerLeft, CGSize(width: -280, height: 180))
        XCTAssertEqual(layout.center(offset: lowerLeft), CGPoint(x: 150, y: 300))
        let upperRight = layout.constrainedOffset(CGSize(width: 900, height: -900))
        XCTAssertEqual(upperRight, CGSize(width: 20, height: -20))
        XCTAssertEqual(layout.center(offset: upperRight), CGPoint(x: 450, y: 100))
    }

    func testTinySelectionKeepsFixedPreviewAnchorAndClampsPlacedLens() {
        let layout = MagnifierLayout(fontSize: 20, bounds: CGRect(x: 10, y: 20, width: 60, height: 40))
        XCTAssertEqual(layout.defaultCenter, CGPoint(x: 0, y: 90))
        XCTAssertEqual(layout.center(offset: .zero), CGPoint(x: 60, y: 70))
        XCTAssertEqual(layout.constrainedCenter(.zero), CGPoint(x: 60, y: 70))
    }

    func testPixelSamplingUsesBothImageScalesAndTopLeftOrigin() {
        let layout = MagnifierLayout(fontSize: 20, bounds: selection)
        let rect = layout.pixelRect(source: CGPoint(x: 150, y: 90), scale: 2,
                                    canvasSize: screen, pixelSize: CGSize(width: 1600, height: 900))
        XCTAssertEqual(rect, CGRect(x: 250, y: 97.5, width: 100, height: 75))
    }

    func testStepMarkerAndLineKeepTheirMinimumHitAreas() {
        var element = DrawingElement(tool: .steps, points: [], color: .red, lineWidth: 1)
        XCTAssertEqual(V2ScreenshotView.elementBoundingRect(element, selection: nil, screenSize: screen), .zero)
        element.points = [CGPoint(x: 50, y: 70)]
        XCTAssertEqual(V2ScreenshotView.elementBoundingRect(element, selection: nil, screenSize: screen),
                       CGRect(x: 38, y: 58, width: 24, height: 24))
        element.tool = .line
        element.points.append(CGPoint(x: 20, y: 70))
        XCTAssertEqual(V2ScreenshotView.elementBoundingRect(element, selection: nil, screenSize: screen),
                       CGRect(x: 20, y: 70, width: 30, height: 2))
    }

    // 上红下蓝。源点标记移到蓝色区域后，镜片仍应显示锁定位置的红色。
    func testPreviewAndPlacedLensSampleTheLockedSource() throws {
        let size = CGSize(width: 160, height: 120)
        let bounds = CGRect(origin: .zero, size: size)
        let cg = try XCTUnwrap(CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        cg.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        cg.fill(bounds)
        cg.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        cg.fill(CGRect(x: 0, y: 60, width: 160, height: 60))
        let image = NSImage(cgImage: try XCTUnwrap(cg.makeImage()), size: size)
        let source = CGPoint(x: 30, y: 25)
        func preview(followMouse: Bool) -> AnnotationMagnifierPreview {
            AnnotationMagnifierPreview(
                snapshot: image, position: source, canvasSize: size, followMouse: followMouse,
                selectionArea: bounds, currentFontSize: 8, currentScale: 2, color: .green
            )
        }
        let placed = Canvas { context, canvasSize in
            let element = DrawingElement(tool: .magnifier, points: [CGPoint(x: 30, y: 90)],
                                         color: .green, lineWidth: 1, fontSize: 8, magnifierSourcePoint: source)
            MagnifierRenderer().render(
                element: element, in: &context,
                config: RendererConfig(canvasSize: canvasSize, baseImage: image, selectionArea: bounds)
            )
        }.frame(width: size.width, height: size.height)

        let fixedCenter = CGPoint(x: 120, y: 40)
        let samples = [
            (ImageRenderer(content: preview(followMouse: true)).cgImage, source),
            (ImageRenderer(content: preview(followMouse: false)).cgImage, fixedCenter),
            (ImageRenderer(content: placed).cgImage, fixedCenter)
        ]
        for (result, center) in samples {
            let output = try XCTUnwrap(result)
            let pixel = try XCTUnwrap(output.cropping(to: CGRect(origin: center, size: CGSize(width: 1, height: 1))))
            let color = try XCTUnwrap(NSBitmapImageRep(cgImage: pixel).colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(color.redComponent, 0.9)
            XCTAssertLessThan(color.blueComponent, 0.1)
            XCTAssertGreaterThan(color.alphaComponent, 0.9)
        }
    }
}
