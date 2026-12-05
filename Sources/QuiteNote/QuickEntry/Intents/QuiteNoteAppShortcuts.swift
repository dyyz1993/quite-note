import AppIntents

/// 让「快捷指令」一打开就能建议 Quite Note 的动作，并带一句默认短语（喊 Siri / 建快捷指令时用）。
///
/// 每条短语都必须含 `\(.applicationName)`，这是 AppShortcut 的硬规矩。`@AppShortcutsBuilder` 不能省：
/// 系统靠它把短语抽成静态元数据，少了它 `autoShortcuts` 是空的（2026-12-05 可行性验证实锤）。
/// 两个版本都带。`shortTitle` 是键字面量，译文在 Localizable.strings（同 QuickEntryIntents.swift 头注释）。
struct QuiteNoteAppShortcuts: AppShortcutsProvider {
    @AppShortcutsBuilder
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SaveToQuiteNote(),
            phrases: ["存到 \(.applicationName)", "Save to \(.applicationName)"],
            shortTitle: "quickentry.intent.shorttitle.save",
            systemImageName: "tray.and.arrow.down")
        AppShortcut(
            intent: SearchQuiteNote(),
            phrases: ["在 \(.applicationName) 里搜索", "Search \(.applicationName)"],
            shortTitle: "quickentry.intent.shorttitle.search",
            systemImageName: "magnifyingglass")
        AppShortcut(
            intent: StartQuiteNoteScreenshot(),
            phrases: ["用 \(.applicationName) 截图", "Screenshot with \(.applicationName)"],
            shortTitle: "quickentry.intent.shorttitle.screenshot",
            systemImageName: "camera.viewfinder")
    }
}
