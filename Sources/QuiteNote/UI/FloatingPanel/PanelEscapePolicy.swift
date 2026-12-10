import Foundation

extension KeyboardInterceptView {
    /// 主面板的 Esc 监听要不要接管这次按键。纯逻辑，可单测。
    ///
    /// 只接管发生在主面板自己窗口里的 Esc；别的窗口（录屏的快剪、设置页、符号面板……）的 Esc 归它们自己。
    /// 以前不分窗口一律吞掉：快剪窗口里按 Esc 被这里吃掉、窗口关不掉，而 ⌘. 走的是同一条
    /// `cancelOperation` 却能关（#194，2026-12-10 测试机对照实锤）。
    static func shouldTakeEscape(keyCode: UInt16, inOwnWindow: Bool,
                                 symbolSuggestionVisible: Bool, symbolBrowserVisible: Bool,
                                 screenshotPanelsVisible: Bool) -> Bool {
        guard keyCode == 53, inOwnWindow else { return false }
        if symbolSuggestionVisible || symbolBrowserVisible { return false }
        return !screenshotPanelsVisible
    }
}
