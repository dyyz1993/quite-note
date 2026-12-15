import XCTest
@testable import QuiteNote

/// 失焦蒙层上显示什么（issue #245 / #246）：标题 → 第 1 页第一行 → 「便签 · 第 N 页」
final class StickyNoteCaptionTests: XCTestCase {

    private func caption(title: String? = nil, pages: [String], current: Int = 0) -> StickyNoteCaption.Caption {
        StickyNoteCaption.caption(
            title: title,
            pages: pages.map { StickyNotePage(content: $0) },
            currentPageIndex: current
        )
    }

    func testTitleWinsOverTheFirstLine() {
        let result = caption(title: "周会记录", pages: ["第一行正文"])
        XCTAssertEqual(result.text, "周会记录")
        XCTAssertEqual(result.source, .title)
    }

    func testBlankTitleFallsBackToTheFirstLine() {
        for blank in ["", "   ", "\n", " \n "] {
            let result = caption(title: blank, pages: ["采购清单", ""])
            XCTAssertEqual(result.source, .firstLine, "标题「\(blank.debugDescription)」算没填")
            XCTAssertEqual(result.text, "采购清单")
        }
    }

    func testFirstLineCaptionStripsMarkersAndKeepsTenCharacters() {
        let result = caption(pages: ["[c:FACC15]**采购**~~清单~~ <u>明细</u>一二三四五六七八九十"])
        XCTAssertEqual(result.text, "采购清单 明细一二三", "去掉标记后取前 10 个字（下划线前的空格是原文里的）")
        XCTAssertEqual(result.source, .firstLine)
    }

    /// issue #245：以前首行为空就没有字可显示，蒙层整层不盖
    func testNoteWrittenOnTheSecondPageStillGetsACaption() {
        let result = caption(pages: ["", "第 2 页的备忘", ""], current: 1)
        XCTAssertEqual(result.source, .placeholder)
        XCTAssertFalse(result.text.isEmpty, "首行为空也要有字可显示，失焦态才看得出来")
        XCTAssertEqual(result.text, StickyNoteCaption.placeholder(currentPageIndex: 1))
        XCTAssertTrue(result.text.contains("2"), "占位里带上页码：\(result.text)")
    }

    func testPlaceholderOnTheFirstPageHasNoPageNumber() {
        let result = caption(pages: ["", "", ""], current: 0)
        XCTAssertEqual(result.source, .placeholder)
        XCTAssertEqual(result.text, StickyNoteCaption.placeholder(currentPageIndex: 0))
        XCTAssertFalse(result.text.contains("1"), "第 1 页不带页码：\(result.text)")
    }

    func testOnlyTheFirstPageCountsForTheFirstLine() {
        // 第 2 页第一行有字不算：蒙层的字一直只取第 1 页
        let result = caption(pages: ["", "第 2 页"], current: 1)
        XCTAssertEqual(result.source, .placeholder)
    }

    func testTitleIsFlattenedToASingleLine() {
        XCTAssertEqual(StickyNoteCaption.singleLine("  周会\n记录\t "), "周会 记录", "换行换成空格，两端空白去掉")
        XCTAssertEqual(StickyNoteCaption.singleLine("\n\n"), nil)
        XCTAssertNil(StickyNoteCaption.singleLine(nil))
        let result = caption(title: "第一行\n第二行", pages: ["x"])
        XCTAssertEqual(result.text, "第一行 第二行")
        XCTAssertFalse(result.text.contains("\n"), "蒙层上只显示一行")
    }
}
