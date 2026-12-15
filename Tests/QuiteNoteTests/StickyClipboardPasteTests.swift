import XCTest
import QuiteNoteSharedStorage
@testable import QuiteNote

/// 便利贴里唤起剪贴板面板（issue #247）：选中的条目直接写进便签，不找原应用、不模拟 ⌘V
final class StickyClipboardPasteTests: XCTestCase {

    private func entry(_ type: ClipboardEntryType, text: String?) -> ClipboardEntry {
        ClipboardEntry(type: type, plainText: text, contentHash: "t-\(UUID())")
    }

    func testTextEntriesGoStraightIntoTheNote() {
        XCTAssertEqual(
            ClipboardPasteService.stickyPastePlan(for: entry(.text, text: "周会记录\n- 待办")),
            .insert("周会记录\n- 待办")
        )
        XCTAssertEqual(
            ClipboardPasteService.stickyPastePlan(for: entry(.link, text: "https://example.com")),
            .insert("https://example.com")
        )
    }

    func testImagesAndFilesAreOnlyCopied() {
        XCTAssertEqual(ClipboardPasteService.stickyPastePlan(for: entry(.image, text: nil)), .copyOnly)
        XCTAssertEqual(ClipboardPasteService.stickyPastePlan(for: entry(.file, text: "/Users/x/a.png")), .copyOnly, "文件的「纯文本」是路径，不当文字写进便签")
        XCTAssertEqual(ClipboardPasteService.stickyPastePlan(for: entry(.text, text: "")), .copyOnly, "空内容没东西可写")
        XCTAssertEqual(ClipboardPasteService.stickyPastePlan(for: entry(.text, text: nil)), .copyOnly)
    }
}
