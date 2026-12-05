import AppIntents

/// 让「快捷指令」一打开就能建议 Quite Note 的动作，并带一句默认短语（喊 Siri / 建快捷指令时用）。
///
/// 每条短语都必须含 `\(.applicationName)`，这是 AppShortcut 的硬规矩。`@AppShortcutsBuilder` 不能省：
/// 系统靠它把短语抽成静态元数据，少了它 `autoShortcuts` 是空的（2026-12-05 可行性验证实锤）。
/// 两个版本都带。
struct QuiteNoteAppShortcuts: AppShortcutsProvider {
    @AppShortcutsBuilder
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SaveToQuiteNote(),
            phrases: ["存到 \(.applicationName)", "Save to \(.applicationName)"],
            shortTitle: "存入闪记",
            systemImageName: "tray.and.arrow.down")
        AppShortcut(
            intent: SearchQuiteNote(),
            phrases: ["在 \(.applicationName) 里搜索", "Search \(.applicationName)"],
            shortTitle: "搜索闪记",
            systemImageName: "magnifyingglass")
        AppShortcut(
            intent: StartQuiteNoteScreenshot(),
            phrases: ["用 \(.applicationName) 截图", "Screenshot with \(.applicationName)"],
            shortTitle: "开始截图",
            systemImageName: "camera.viewfinder")
    }
}
