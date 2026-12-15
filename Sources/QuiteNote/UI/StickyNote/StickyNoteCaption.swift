import Foundation

/// 失焦蒙层上显示的字（issue #245 / #246）：标题 → 第 1 页第一行 → 「便签 · 第 N 页」。
///
/// 纯函数。以前蒙层的字只取第 1 页第一行的前 10 个字，而且首行为空就整层不盖——
/// 写在第 2、3 页的便签失焦后看不出已经失焦。现在失焦一定盖，没有标题和第一行也有占位字
enum StickyNoteCaption {
    enum Source: Equatable {
        /// 用户填的标题
        case title
        /// 第 1 页第一行（去掉标记、待办前缀，截 10 个字）
        case firstLine
        /// 没有标题也没有第一行时的占位
        case placeholder
    }

    struct Caption: Equatable {
        let text: String
        let source: Source
    }

    static func caption(title: String?, pages: [StickyNotePage], currentPageIndex: Int) -> Caption {
        if let title = singleLine(title) {
            return Caption(text: title, source: .title)
        }
        let firstLine = StickyNoteModel(pages: pages).extractProjectInfo().name
        if !firstLine.isEmpty {
            return Caption(text: firstLine, source: .firstLine)
        }
        return Caption(text: placeholder(currentPageIndex: currentPageIndex), source: .placeholder)
    }

    /// 标题存成一行：换行换成空格、两端空白去掉；空串算没有标题
    static func singleLine(_ text: String?) -> String? {
        guard let text else { return nil }
        let flattened = text.components(separatedBy: .newlines).joined(separator: " ")
        let trimmed = flattened.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 没有可显示的名字时的占位：在第 1 页就写「便签」，在别的页带上页码
    static func placeholder(currentPageIndex: Int) -> String {
        guard currentPageIndex > 0 else {
            return L("sticky.caption.blank", fallback: "便签")
        }
        return String(format: L("sticky.caption.blankPage", fallback: "便签 · 第 %d 页"), currentPageIndex + 1)
    }
}
