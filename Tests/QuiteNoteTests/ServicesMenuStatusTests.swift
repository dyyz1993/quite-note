import XCTest
@testable import QuiteNote

/// 服务菜单在系统设置里勾没勾：读的是系统服务管理器（pbs）的偏好，键和形状照系统设置真正写出来的样子
/// （2026-12-06 测试机 macOS 13.7.8 实测，`defaults read pbs`）。只往临时域里写，不碰真的 pbs 偏好——
/// 第一版实现里读取时写死了域名 pbs，测试以为在查临时域、其实读的是这台机器的真实偏好（CI 上 6 条断言红）。
/// 所以域名是参数（`read(suite:)`），测试和产品读的是同一个入口。
final class ServicesMenuStatusTests: XCTestCase {
    private let bundleID = "com.quitenote.app.dev"
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "test.pbs.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        try super.tearDownWithError()
    }

    private func writeEntry(_ entry: Any) {
        defaults.set(["\(bundleID) - 存入 Quite Note - saveSelectionToQuiteNote": entry], forKey: "NSServicesStatus")
    }

    func testEntryKeyIsWhatSystemSettingsWrites() {
        XCTAssertEqual(ServicesMenuStatus.entryKey(bundleID: bundleID),
                       "com.quitenote.app.dev - 存入 Quite Note - saveSelectionToQuiteNote")
    }

    func testUnreadableDomainIsUnknownNotDisabled() {
        // 整份偏好都读不到（比如读别人偏好的路径不通）：不能谎称「还没勾选」
        let missing = "test.pbs.missing.\(UUID().uuidString)"
        XCTAssertEqual(ServicesMenuStatus.read(suite: missing, bundleID: bundleID), .unknown)
        XCTAssertEqual(ServicesMenuStatus.read(suite: "", bundleID: bundleID), .unknown)
    }

    func testNoEntryMeansDisabledByDefault() {
        // 系统默认不勾选新 App 的服务：这份偏好里有别的键、没有这一项
        defaults.set(false, forKey: "ServicesShortcutsPresent")
        XCTAssertEqual(ServicesMenuStatus.read(suite: suiteName, bundleID: bundleID), .disabled)

        // 别的服务的条目不相关
        defaults.set(["com.apple.Dictionary - Look Up in Dictionary": ["enabled_context_menu": true]],
                     forKey: "NSServicesStatus")
        XCTAssertEqual(ServicesMenuStatus.read(suite: suiteName, bundleID: bundleID), .disabled)

        // 键名差一点（少了 NSMessage 那一截的手写键）系统也不认，这里同样当作没勾
        defaults.set(["\(bundleID) - 存入 Quite Note": ["enabled_context_menu": true, "enabled_services_menu": true]],
                     forKey: "NSServicesStatus")
        XCTAssertEqual(ServicesMenuStatus.read(suite: suiteName, bundleID: bundleID), .disabled)
    }

    func testTickedInBothMenusIsEnabled() {
        writeEntry(["enabled_context_menu": true, "enabled_services_menu": true,
                    "presentation_modes": ["ContextMenu": 1, "ServicesMenu": 1]])
        XCTAssertEqual(ServicesMenuStatus.read(suite: suiteName, bundleID: bundleID), .enabled)
    }

    func testTickedInOneMenuOnlyIsPartial() {
        writeEntry(["enabled_context_menu": false, "enabled_services_menu": true])
        XCTAssertEqual(ServicesMenuStatus.read(suite: suiteName, bundleID: bundleID), .partial)
        writeEntry(["enabled_context_menu": true, "enabled_services_menu": false])
        XCTAssertEqual(ServicesMenuStatus.read(suite: suiteName, bundleID: bundleID), .partial)
    }

    func testUntickedIsDisabled() {
        writeEntry(["enabled_context_menu": false, "enabled_services_menu": false])
        XCTAssertEqual(ServicesMenuStatus.read(suite: suiteName, bundleID: bundleID), .disabled)
    }

    func testEntryOfUnexpectedShapeIsUnknown() {
        writeEntry("不是字典")
        XCTAssertEqual(ServicesMenuStatus.read(suite: suiteName, bundleID: bundleID), .unknown)
        writeEntry(["enabled_context_menu": true])
        XCTAssertEqual(ServicesMenuStatus.read(suite: suiteName, bundleID: bundleID), .unknown)
    }

    func testSettingsPaneAddressOpensTheKeyboardPane() {
        // macOS 13 起这个面板标识没变过（27.3 上核对过 KeyboardSettings.appex 的 CFBundleIdentifier）
        XCTAssertEqual(ServicesMenuStatus.settingsPaneURL.absoluteString,
                       "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
    }
}
