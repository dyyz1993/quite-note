import AppKit
import SwiftUI
import XCTest
@testable import QuiteNote

@MainActor
final class FeedbackFormTests: XCTestCase {
    override func setUp() {
        super.setUp()
        TestStorageIsolation.activate
    }

    func testSettingsAndScreenshotFormsKeepIndependentDrafts() {
        let settings = FeedbackFormModel()
        let screenshot = FeedbackFormModel()
        settings.kind = .idea
        settings.contact = "test@example.invalid"
        settings.text = "  \n "
        XCTAssertFalse(settings.canSubmit)
        settings.text = "  反馈正文\n"
        XCTAssertEqual(settings.trimmedText, "反馈正文")
        XCTAssertTrue(settings.canSubmit)
        settings.sending = true
        XCTAssertFalse(settings.canSubmit)
        XCTAssertEqual(screenshot.kind, .bug)
        XCTAssertTrue(screenshot.text.isEmpty && screenshot.contact.isEmpty)
        XCTAssertFalse(screenshot.sending)
    }

    func testDuplicateAndExtraAttachmentsAreIgnored() {
        let model = FeedbackFormModel()
        func attachment(_ index: Int) -> FeedbackAttachment {
            FeedbackAttachment(name: "item-\(index).png", mime: "image/png",
                               data: Data([UInt8(index)]), preview: nil)
        }
        let first = attachment(0)
        model.addAttachment(first)
        model.addAttachment(attachment(0))
        XCTAssertEqual(model.attachments.map(\.id), [first.id])
        for index in 1...FeedbackService.maxAttachments { model.addAttachment(attachment(index)) }
        XCTAssertEqual(model.attachments.map(\.data), (0..<FeedbackService.maxAttachments).map { attachment($0).data })
        XCTAssertFalse(model.canSubmit, "只有截图而没有正文时不能提交")
    }

    func testPickerHighlightFollowsSelection() throws {
        // 取第一个按钮的左内边距，避开字体、表情和圆角的栅格化差异。
        func sample(_ kind: FeedbackKind) throws -> NSColor {
            let picker = FeedbackKindPicker(selection: .constant(kind))
                .environment(\.layoutDirection, .leftToRight)
                .frame(width: 440, height: 60)
                .background(Color.black)
            let image = try XCTUnwrap(ImageRenderer(content: picker).cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            return try XCTUnwrap(bitmap.colorAt(x: 6, y: image.height / 2)?.usingColorSpace(.sRGB))
        }
        let selected = try sample(.bug)
        let unselected = try sample(.idea)
        XCTAssertGreaterThan(selected.blueComponent - selected.redComponent, 0.4)
        XCTAssertLessThan(unselected.blueComponent, 0.2)
    }

    func testSuccessBannerPreservesBothInsets() throws {
        func height(_ inset: CGFloat) throws -> Int {
            let banner = FeedbackSuccessBanner(id: 42, padding: inset).frame(width: 440)
            return try XCTUnwrap(ImageRenderer(content: banner).cgImage).height
        }
        XCTAssertEqual(try height(12) - height(10), 4)
    }
}
