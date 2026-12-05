import XCTest
@testable import QuiteNote

/// 双版本护栏 #2：两版的差异只在能力表里声明。
/// 这里断言**整张**能力矩阵——任何一处预设被改动，本测试必须失败（改预设 = 有意的版本决策，要连测试一起改）。
/// 商店版风味（CI 的「App Store flavor」job 带 `-D APP_STORE` 跑同一份测试）下 `current` 应换成商店版预设。
final class AppEditionTests: XCTestCase {

    func testDirectPresetMatrix() {
        let c = EditionCapabilities.direct
        XCTAssertFalse(c.supportsExternalPlugins, "官网版：插件第二步才开，现在必须为 false")
        XCTAssertFalse(c.canDownloadRuntime, "官网版：按需运行时第三步才开，现在必须为 false")
        XCTAssertEqual(c.updateChannel, .sparkle, "官网版用 Sparkle 在线更新")
        XCTAssertEqual(c.displayName, "官网版")
    }

    func testAppStorePresetMatrix() {
        let c = EditionCapabilities.appStore
        XCTAssertFalse(c.supportsExternalPlugins, "商店版不得支持外部插件（审核指南 2.4.5(iv)）")
        XCTAssertFalse(c.canDownloadRuntime, "商店版不得下载运行时（审核指南 2.4.5(iv)）")
        XCTAssertEqual(c.updateChannel, .appStore, "商店版更新走 App Store")
        XCTAssertEqual(c.displayName, "App Store 版")
    }

    func testEditionMapsToItsOwnPreset() {
        XCTAssertEqual(AppEdition.appStore.capabilities, .appStore)
        XCTAssertEqual(AppEdition.direct.capabilities, .direct)
        XCTAssertNotEqual(AppEdition.appStore.capabilities, AppEdition.direct.capabilities,
                          "两版至少更新方式和显示名不同，预设不应完全相同")
    }

    func testCurrentProcessEditionMatchesCompileFlag() {
        // 单测默认是官网版风味（不带 -D APP_STORE）；CI 的商店版 job 带开关跑同一份测试
        #if APP_STORE
        XCTAssertEqual(AppEdition.current, .appStore, "带 -D APP_STORE 编译时必须是商店版")
        XCTAssertEqual(AppEdition.capabilities, .appStore)
        XCTAssertEqual(AppEdition.capabilities.updateChannel, .appStore)
        #else
        XCTAssertEqual(AppEdition.current, .direct, "不带 -D APP_STORE 编译时必须是官网版")
        XCTAssertEqual(AppEdition.capabilities, .direct)
        XCTAssertEqual(AppEdition.capabilities.updateChannel, .sparkle)
        #endif
    }
}
