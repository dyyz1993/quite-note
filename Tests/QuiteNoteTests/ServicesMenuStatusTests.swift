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

    func testBadgeFollowsTheTickState() {
        // 入口清单里的小标签：勾了才是「可用」；没勾 / 只勾一处是「待勾选」；读不到偏好不谎称用户没勾
        XCTAssertEqual(ServicesMenuStatus.badge(for: .enabled), .available)
        XCTAssertEqual(ServicesMenuStatus.badge(for: .unknown), .available)
        XCTAssertEqual(ServicesMenuStatus.badge(for: .disabled), .needsSetup)
        XCTAssertEqual(ServicesMenuStatus.badge(for: .partial), .needsSetup)
    }

    func testEntryListReadsTheServicesBadgeAndTheFooterDoesNotGuessIt() throws {
        // 2026-12-06 实拍：系统设置里没勾时，入口清单写着绿色「可用」、footer 写着「服务菜单：可用」，
        // 下面卡片却是黄色「还没勾选」。清单要跟着同一个状态走；footer 是渲染时的一行静态摘要，
        // 刷新不到，所以不再报服务菜单的状态。
        let tab = URL(fileURLWithPath: #filePath)          // Tests/QuiteNoteTests/本文件
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/QuiteNote/UI/SettingsTabs/QuickEntrySettingsTab.swift")
        let source = try String(contentsOf: tab, encoding: .utf8)
        let live = source.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("//") }
            .joined(separator: "\n")

        // 服务菜单那一项的 available / needsSetup 都来自 ServicesMenuStatus.badge(for: servicesStatus)
        let servicesEntry = live.range(of: "Entry(id: \"services\"")
        XCTAssertNotNil(servicesEntry, "入口清单里要有服务菜单这一项")
        let fromEntry = live[(servicesEntry?.lowerBound ?? live.startIndex)...]
        let entryBody = String(fromEntry[..<(fromEntry.range(of: "\n]")?.lowerBound ?? fromEntry.endIndex)])
        XCTAssertTrue(entryBody.contains("available: servicesBadge == .available"), entryBody)
        XCTAssertTrue(entryBody.contains("needsSetup: servicesBadge == .needsSetup"), entryBody)
        XCTAssertTrue(live.contains("let servicesBadge = ServicesMenuStatus.badge(for: servicesStatus)"))
        XCTAssertTrue(live.contains("needsSetup ? needsSetup : soon"), "待勾选的小标签要真的画出来")

        // footer：不再把「服务菜单」和「可用」拼在一起（函数体 = 到下一行顶格的 `}` 为止）
        let footer = live.range(of: "static func footerStatusLines()")
        XCTAssertNotNil(footer)
        let fromFooter = live[(footer?.lowerBound ?? live.startIndex)...]
        let footerBody = String(fromFooter[..<(fromFooter.range(of: "\n}")?.lowerBound ?? fromFooter.endIndex)])
        XCTAssertFalse(footerBody.contains("quickentry.entry.services.title"), "footer 不报服务菜单的状态：\(footerBody)")
        XCTAssertTrue(footerBody.contains("quickentry.entry.shortcuts.title"), footerBody)
    }

    func testSettingsPaneAddressOpensTheKeyboardPane() {
        // macOS 13 起这个面板标识没变过（27.3 上核对过 KeyboardSettings.appex 的 CFBundleIdentifier）
        XCTAssertEqual(ServicesMenuStatus.settingsPaneURL.absoluteString,
                       "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
    }
}
