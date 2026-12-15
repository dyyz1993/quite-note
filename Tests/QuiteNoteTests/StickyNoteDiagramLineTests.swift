import AppKit
import CoreText
import XCTest
@testable import QuiteNote

/// 目录树、表格这一类含框线字符的行用等宽字体（issue #248）：渲染、边打边收敛、
/// 字体自身、制表符四条路都要对得齐。不进窗口、不碰剪贴板
@MainActor
final class StickyNoteDiagramLineTests: XCTestCase {
    private typealias Markdown = StickyNoteMarkdown

    private let tree = [
        ".codex/",
        "├── agents/",
        "│   └── review.md",
        "└── config.toml",
        "普通一行",
    ].joined(separator: "\n")

    private func fonts(of attributed: NSAttributedString, in line: String) -> [NSFont] {
        let result = NSMutableAttributedString(attributedString: attributed)
        Markdown.applyDiagramLines(to: result)
        let ns = result.string as NSString
        let range = ns.range(of: line)
        XCTAssertNotEqual(range.location, NSNotFound, "找不到这一行：\(line)")
        var fonts: [NSFont] = []
        result.enumerateAttribute(.font, in: range) { value, runRange, _ in
            fonts.append(contentsOf: Array(repeating: value as! NSFont, count: runRange.length))
        }
        return fonts
    }

    /// 以前整篇都是比例字体，竖线对不齐
    func testRenderedTreeLinesUseTheMonospacedFont() {
        let rendered = Markdown.render(tree)
        for line in ["├── agents/", "│   └── review.md", "└── config.toml"] {
            let fonts = fonts(of: rendered, in: line)
            XCTAssertTrue(fonts.allSatisfy { $0 == Markdown.monospaceFont }, "\(line) 整行等宽：\(Set(fonts))")
        }
        XCTAssertTrue(fonts(of: rendered, in: "普通一行").allSatisfy { $0 == Markdown.baseFont }, "没有框线字符的行还是正文字体")
        XCTAssertTrue(fonts(of: rendered, in: ".codex/").allSatisfy { $0 == Markdown.baseFont })
    }

    func testMonospaceFlagIsSetPerCharacterAndNotSerialized() throws {
        let rendered = Markdown.render(tree)
        let ns = rendered.string as NSString
        let range = ns.range(of: "├── agents/")
        var flagged = 0
        rendered.enumerateAttribute(Markdown.monospaceKey, in: range) { value, runRange, _ in
            if value != nil { flagged += runRange.length }
        }
        XCTAssertEqual(flagged, range.length)
        XCTAssertEqual(Markdown.serialize(rendered), tree, "等宽只是显示属性，存下来的还是原文")
    }

    func testBoldInsideADiagramLineUsesTheBoldMonospacedFont() {
        let rendered = Markdown.render("├── **重点**")
        XCTAssertEqual(fonts(of: rendered, in: "重点"), Array(repeating: Markdown.boldMonospaceFont, count: 2))
    }

    /// 光标所在段落每次按键都会收敛：敲进去一个框线字符，这一行当场变等宽；
    /// 删掉以后回到正文字体
    func testTypingABoxCharacterSwitchesTheLiveLineAndBack() {
        let storage = NSTextStorage(string: "abc\nplain", attributes: Markdown.baseAttributes)
        storage.replaceCharacters(in: NSRange(location: 3, length: 0), with: NSAttributedString(string: " ├", attributes: Markdown.baseAttributes))
        Markdown.normalizeLiveParagraph(storage, cursorLocation: 5)

        XCTAssertEqual((storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont), Markdown.monospaceFont, "第一行整行变等宽")
        XCTAssertEqual((storage.attribute(.font, at: 7, effectiveRange: nil) as? NSFont), Markdown.baseFont, "第二行不受影响")
        let typing = Markdown.canonicalTypingAttributes(storage.attributes(at: 4, effectiveRange: nil))
        XCTAssertEqual(typing[.font] as? NSFont, Markdown.monospaceFont, "接着打的字也是等宽")

        storage.replaceCharacters(in: NSRange(location: 4, length: 1), with: "")
        Markdown.normalizeLiveParagraph(storage, cursorLocation: 4)
        XCTAssertEqual((storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont), Markdown.baseFont, "框线字符删掉后回到正文字体")
        XCTAssertNil(storage.attribute(Markdown.monospaceKey, at: 0, effectiveRange: nil), "等宽标记要摘掉，否则删掉框线字符后这一行还是等宽")
    }

    /// 一次属性运行跨了多行（粘贴、或者从上一行回车下来）：只给含框线的那一行等宽
    func testOnlyTheDiagramLineChangesWhenARunSpansSeveralLines() {
        let storage = NSTextStorage(string: "before\n├── x\nafter", attributes: Markdown.baseAttributes)
        Markdown.normalize(storage, range: NSRange(location: 0, length: storage.length))
        XCTAssertEqual(storage.attribute(.font, at: 1, effectiveRange: nil) as? NSFont, Markdown.baseFont)
        XCTAssertEqual(storage.attribute(.font, at: 8, effectiveRange: nil) as? NSFont, Markdown.monospaceFont)
        XCTAssertEqual(storage.attribute(.font, at: 14, effectiveRange: nil) as? NSFont, Markdown.baseFont)
    }

    func testTodoIconsKeepTheirOwnFontOnADiagramLine() {
        let storage = NSTextStorage(string: "☐ ├── x", attributes: Markdown.baseAttributes)
        Markdown.normalizeLiveParagraph(storage, cursorLocation: storage.length)
        // 对照：同一个图标在普通行上是什么字体，示意图行上就该是什么字体
        //（☐ 在有的系统上由字体回退来画，读回来的字体名不一定是 iconFont）
        let control = NSTextStorage(string: "☐ x", attributes: Markdown.baseAttributes)
        Markdown.normalizeLiveParagraph(control, cursorLocation: control.length)
        XCTAssertEqual(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
                       control.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertNotEqual(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, Markdown.monospaceFont, "图标不能跟着这一行变成等宽")
        XCTAssertEqual(storage.attribute(.font, at: 4, effectiveRange: nil) as? NSFont, Markdown.monospaceFont)
    }

    func testDiagramDetectionCoversBoxDrawingAndBlocksOnly() {
        XCTAssertTrue(Markdown.isDiagramLine("├── a"))
        XCTAssertTrue(Markdown.isDiagramLine("▛▀▀▜"))
        XCTAssertTrue(Markdown.isDiagramLine("┌─┐"))
        XCTAssertFalse(Markdown.isDiagramLine("- [ ] 待办"), "待办标记不是框线")
        XCTAssertFalse(Markdown.isDiagramLine("☐ 待办"), "待办图标不是框线")
        XCTAssertFalse(Markdown.isDiagramLine("普通文字 —— 破折号"))
    }

    /// 框线字符必须是等宽字体自己的字形：落到别的字体去补，竖线和空格就不一样宽
    func testBoxCharactersAreDrawnByTheMonospacedFontItself() throws {
        for sample in ["─│├└", "M M", "├── x"] {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: sample, attributes: [.font: Markdown.monospaceFont]))
            let runs = CTLineGetGlyphRuns(line) as! [CTRun]
            for run in runs {
                let value = try XCTUnwrap((CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String])
                let font = value as! CTFont
                XCTAssertEqual(CTFontCopyPostScriptName(font) as String, CTFontCopyPostScriptName(Markdown.monospaceFont) as String, "「\(sample)」里有字符换到了别的字体")
            }
        }
    }

    func testEveryBoxCharacterHasTheSameAdvanceAsASpace() {
        let widths = ["─", "│", "├", "└", "┌", "┐", "M", " ", "a"].map {
            ($0 as NSString).size(withAttributes: [.font: Markdown.monospaceFont]).width
        }
        for width in widths {
            XCTAssertEqual(width, widths[0], accuracy: 0.01, "框线、字母、空格要一样宽，列才对得齐")
        }
    }

    /// 粘贴进来的目录树用空格缩进；自己敲 Tab 时也按 4 个等宽字符走
    func testTabInADiagramLineIsFourColumns() throws {
        let attrs = Markdown.displayAttributes(bold: false, strikethrough: false, underline: false, colorHex: nil, isTodoIcon: false, checked: false, monospaced: true)
        let tab = try NSAttributedString(string: "\t", attributes: attrs).size().width
        XCTAssertEqual(tab, Markdown.monospaceAdvance * 4, accuracy: 0.6)
        let style = try XCTUnwrap(attrs[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(style.defaultTabInterval, Markdown.monospaceAdvance * 4, accuracy: 0.01)
    }
}
