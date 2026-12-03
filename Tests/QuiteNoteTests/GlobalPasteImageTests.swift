import XCTest
import AppKit
import QuiteNoteSharedStorage
@testable import QuiteNote

/// 悬停浮球按 ⌘V：文本走原路；图片不再被静默丢掉，而是按内容哈希找回剪贴板历史里
/// 复制时那条，再走「加入闪记」。全程只用独立的命名 pasteboard，不碰系统剪贴板。
@MainActor
final class GlobalPasteImageTests: XCTestCase {
    override func setUp() {
        super.setUp()
        TestStorageIsolation.activate
    }

    // MARK: - 载荷分类（只看类型和有无文本）

    func testStringOnPasteboardIsText() {
        let pasteboard = makePasteboard()
        pasteboard.setString("  hello Quite Note  \n", forType: .string)
        XCTAssertEqual(ClipboardService.globalPastePayload(on: pasteboard), .text("  hello Quite Note  \n"))
    }

    func testImageOnlyPasteboardIsImage() throws {
        let pasteboard = makePasteboard()
        pasteboard.declareTypes([.png], owner: nil)
        pasteboard.setData(try pngData(of: makeImage(width: 1, height: 1, color: .black)), forType: .png)
        XCTAssertEqual(ClipboardService.globalPastePayload(on: pasteboard), .image)
    }

    func testImageWithHTMLButNoPlainStringIsImage() throws {
        // 浏览器「复制图片」的常见形态：html + 位图，没有纯文本
        let pasteboard = makePasteboard()
        pasteboard.declareTypes([.html, .tiff], owner: nil)
        pasteboard.setString("<img src='x.png'>", forType: .html)
        let tiff = try XCTUnwrap(makeImage(width: 3, height: 2, color: .red).tiffRepresentation)
        pasteboard.setData(tiff, forType: .tiff)
        XCTAssertEqual(ClipboardService.globalPastePayload(on: pasteboard), .image)
    }

    func testCopiedFileIsNoneNotImage() {
        // 访达里「拷贝图片文件」只有 file URL：不能当成位图去读
        let pasteboard = makePasteboard()
        pasteboard.declareTypes([.fileURL], owner: nil)
        pasteboard.setString("file:///tmp/a.png", forType: .fileURL)
        XCTAssertEqual(ClipboardService.globalPastePayload(on: pasteboard), .none)
    }

    func testEmptyAndWhitespaceOnlyPasteboardsAreNone() {
        XCTAssertEqual(ClipboardService.globalPastePayload(on: makePasteboard()), .none)

        let blank = makePasteboard()
        blank.setString(" \n\t ", forType: .string)
        XCTAssertEqual(ClipboardService.globalPastePayload(on: blank), .none)
    }

    func testMonitorReadsABitmapFromAnImagePasteboard() throws {
        let pasteboard = makePasteboard()
        pasteboard.declareTypes([.png], owner: nil)
        pasteboard.setData(try pngData(of: makeImage(width: 1, height: 1, color: .black)), forType: .png)
        let image = try XCTUnwrap(ClipboardMonitor.image(from: pasteboard))
        XCTAssertEqual(image.size, NSSize(width: 1, height: 1))
    }

    // MARK: - 哈希与自动捕获同口径

    func testPayloadHashMatchesCaptureFormula() throws {
        let image = makeImage(width: 8, height: 6, color: .red)
        let payload = try XCTUnwrap(ClipboardImagePayload.payload(for: image))

        // 复刻 ClipboardMonitor.captureImage 原先内联的算法：TIFF → 位图 → PNG → 十六进制串 → 哈希
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        let manualPNG = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let manualHex = manualPNG.reduce(into: "") { $0 += String(format: "%02x", $1) }
        XCTAssertEqual(payload.png, manualPNG)
        XCTAssertEqual(payload.hash, ClipboardContentHasher.hash(manualHex))

        // 同一张图两次一致；换一张图哈希不同——这是「在历史里找回复制时那条」的前提
        XCTAssertEqual(ClipboardImagePayload.payload(for: image)?.hash, payload.hash)
        let other = try XCTUnwrap(ClipboardImagePayload.payload(for: makeImage(width: 8, height: 6, color: .blue)))
        XCTAssertNotEqual(other.hash, payload.hash)
    }

    func testImageEntryLookupNeedsBothImageTypeAndHash() {
        let hash = ClipboardContentHasher.hash("same-hash")
        let image = ClipboardEntry(type: .image, contentHash: hash)
        let text = ClipboardEntry(type: .text, contentHash: hash)

        XCTAssertEqual(ClipboardFlashNoteService.imageEntry(matchingContentHash: hash, in: [text, image])?.id, image.id)
        XCTAssertNil(ClipboardFlashNoteService.imageEntry(matchingContentHash: "another-hash", in: [image]))
    }

    // MARK: - 存成图片闪记

    func testSaveClipboardImageCreatesOneImageRecordAndDoesNotDuplicate() throws {
        let store = RecordStore()
        let service = ClipboardFlashNoteService.shared
        service.recordStore = store

        let image = makeImage(width: 12, height: 9, color: .green)
        let payload = try XCTUnwrap(ClipboardImagePayload.payload(for: image))

        // 历史里没有这条：现做一条历史条目再提升为闪记
        let first = try XCTUnwrap(service.saveClipboardImage(image: image, payload: payload, sourceApp: "Tests"))
        let settled = expectation(description: "RecordStore main-queue insert")
        DispatchQueue.main.async { settled.fulfill() }
        wait(for: [settled], timeout: 3)

        let record = try XCTUnwrap(store.record(id: first))
        XCTAssertEqual(record.type, .image)
        XCTAssertEqual(record.sourceApp, "Tests")
        XCTAssertNotNil(record.sourceUrl, "原图应已落盘，记录里拿到虚拟路径")

        // 再按一次 ⌘V：历史里已能按哈希找回这条，返回同一条记录，不重复建
        let second = try XCTUnwrap(service.saveClipboardImage(image: image, payload: payload, sourceApp: "Tests"))
        XCTAssertEqual(second, first)
        // 只数这张图的记录：测试进程共用一个隔离库，别的用例落过盘的图片记录可能在本用例跑到一半时被
        // RecordStore 的后台加载读进来（2026-12-03 CI 实锤：负载高时数到 3）。「不重复」问的是同一张图
        // 是否只建了一条，不是库里总共有没有别的图
        XCTAssertEqual(store.records.filter { $0.type == .image && $0.hash == payload.hash }.count, 1)
    }

    func testSaveClipboardImageRejectsFailedOrOversizedPayload() {
        let store = RecordStore()
        let service = ClipboardFlashNoteService.shared
        service.recordStore = store

        let image = makeImage(width: 4, height: 4, color: .orange)
        XCTAssertNil(service.saveClipboardImage(image: image, payload: nil, sourceApp: "Tests"), "编码失败不得建记录")

        let huge = ClipboardImagePayload.Payload(png: Data(count: ClipboardMonitor.maxImageBytes + 1), hash: "huge")
        XCTAssertNil(service.saveClipboardImage(image: image, payload: huge, sourceApp: "Tests"), "超过自动捕获的大小上限不得建记录")
        XCTAssertTrue(store.records.filter { $0.type == .image }.isEmpty)
    }

    // MARK: - 辅助

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: .init("GlobalPasteImageTests-\(UUID().uuidString)"))
    }

    private func makeImage(width: Int, height: Int, color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: width, height: height))
        image.lockFocus()
        color.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()
        image.unlockFocus()
        return image
    }

    private func pngData(of image: NSImage) throws -> Data {
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}
