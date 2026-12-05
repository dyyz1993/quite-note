import XCTest
@testable import QuiteNote

/// 快捷入口第二批：快捷指令动作 / 服务菜单 → 同一个收件口。
///
/// 覆盖的是纯函数部分：三个动作的参数 → `QuickEntryCommand` 的映射、服务菜单的文字 → 命令、
/// 来源标记按入口不同、开关按入口区别对待、进程内转发点。不碰 AppKit（`AppIntent` 类型本身
/// 由系统实例化，这里不构造）。
final class QuickEntryNativeEntryTests: XCTestCase {

    private func failure(_ result: Result<QuickEntryCommand, QuickEntryError>) -> QuickEntryError? {
        if case .failure(let error) = result { return error }
        return nil
    }

    // MARK: - 来源标记

    func testSourceMarkersAreDistinctAndURLSchemeKeepsItsOldMarker() {
        // 第一批写进库的记录带的就是这串字：改了它，老记录的来源一栏会和新记录对不上
        XCTAssertEqual(QuickEntryCommand.sourceMarker, "快捷入口：URL scheme")
        XCTAssertEqual(QuickEntryCommand.Source.urlScheme.marker, QuickEntryCommand.sourceMarker)
        XCTAssertEqual(QuickEntryCommand.Source.shortcuts.marker, "快捷入口：快捷指令")
        XCTAssertEqual(QuickEntryCommand.Source.services.marker, "快捷入口：服务菜单")
        let markers = Set(QuickEntryCommand.Source.allCases.map { $0.marker })
        XCTAssertEqual(markers.count, QuickEntryCommand.Source.allCases.count, "三个入口的来源标记不能重")
    }

    func testURLSchemeMarkerDidNotChangeForRecordInput() {
        // 不传 source 的默认行为 = URL scheme（第一批单测和冒烟依赖它）
        let input = QuickEntryService.recordInput(for: .init(text: "a", title: nil, url: nil,
                                                            wasTruncated: false, callback: .none))
        XCTAssertEqual(input.sourceApp, "快捷入口：URL scheme")
        for source in QuickEntryCommand.Source.allCases {
            XCTAssertEqual(QuickEntryService.recordInput(for: .init(text: "a", title: nil, url: nil,
                                                                    wasTruncated: false, callback: .none),
                                                         source: source).sourceApp, source.marker)
        }
    }

    // MARK: - 快捷指令「存入闪记」的参数 → 命令

    func testShortcutsSaveMapsTextTitleAndURL() throws {
        let command = try QuickEntryCommand.shortcutsSave(text: "hello world", title: "My Title",
                                                          url: "https://example.com/src").get()
        guard case .save(let save) = command else { return XCTFail("应为 save，实际 \(command)") }
        XCTAssertEqual(save.text, "hello world")
        XCTAssertEqual(save.title, "My Title")
        XCTAssertEqual(save.url, "https://example.com/src")
        XCTAssertFalse(save.wasTruncated)
        XCTAssertEqual(save.callback, .none, "快捷指令没有 x-callback-url：不回跳")
    }

    func testShortcutsSaveKeepsCharactersThatNeedNoEscaping() throws {
        // 换行、引号、& = ? # 和 emoji 都要原样到：参数是拼成 URL 再解析的，转义出错这里先红
        let text = "第一行\n第二行 \"引号\" a&b=c?d#e 100% 😀"
        let command = try QuickEntryCommand.shortcutsSave(text: text, title: nil, url: nil).get()
        guard case .save(let save) = command else { return XCTFail("应为 save") }
        XCTAssertEqual(save.text, text)
    }

    func testShortcutsSaveWithOnlyALinkBecomesLinkSave() throws {
        let command = try QuickEntryCommand.shortcutsSave(text: "", title: nil, url: "https://example.com/a").get()
        guard case .save(let save) = command else { return XCTFail("应为 save") }
        XCTAssertNil(save.text, "空文本按「没给」处理：内容就是链接本身")
        XCTAssertEqual(save.url, "https://example.com/a")
    }

    func testShortcutsSaveWithoutAnythingFails() {
        XCTAssertEqual(failure(QuickEntryCommand.shortcutsSave(text: "", title: nil, url: nil)), .missingText)
        XCTAssertEqual(failure(QuickEntryCommand.shortcutsSave(text: "  \n ", title: "只有标题", url: nil)), .missingText)
        XCTAssertEqual(failure(QuickEntryCommand.shortcutsSave(text: "", title: nil, url: "")), .missingText)
    }

    func testShortcutsSaveRejectsNonWebLinks() {
        // 快捷指令的「链接」参数什么 scheme 都可能给；只收 http(s)，和 URL 契约一致
        XCTAssertEqual(failure(QuickEntryCommand.shortcutsSave(text: "", title: nil, url: "file:///etc/passwd")),
                       .invalidParameter("url"))
        XCTAssertEqual(failure(QuickEntryCommand.shortcutsSave(text: "a", title: nil, url: "javascript:alert(1)")),
                       .invalidParameter("url"))
    }

    func testShortcutsSaveTruncatesOverTheLimit() throws {
        let oversized = String(repeating: "字", count: QuickEntryCommand.maxTextLength + 10)
        let command = try QuickEntryCommand.shortcutsSave(text: oversized, title: nil, url: nil).get()
        guard case .save(let save) = command else { return XCTFail("应为 save") }
        XCTAssertEqual(save.text?.count, QuickEntryCommand.maxTextLength)
        XCTAssertTrue(save.wasTruncated)
    }

    // MARK: - 快捷指令「搜索闪记」的参数 → 命令

    func testShortcutsSearchTrimsAndCapsTheQuery() throws {
        let command = try QuickEntryCommand.shortcutsSearch(query: "  关键词 \n").get()
        XCTAssertEqual(command, .search(query: "关键词", callback: .none))
        let long = String(repeating: "q", count: QuickEntryCommand.maxQueryLength + 20)
        guard case .search(let query, _) = try QuickEntryCommand.shortcutsSearch(query: long).get() else {
            return XCTFail("应为 search")
        }
        XCTAssertEqual(query.count, QuickEntryCommand.maxQueryLength)
    }

    func testShortcutsSearchWithoutQueryFails() {
        XCTAssertEqual(failure(QuickEntryCommand.shortcutsSearch(query: "")), .missingQuery)
        XCTAssertEqual(failure(QuickEntryCommand.shortcutsSearch(query: "   ")), .missingQuery)
    }

    // MARK: - 服务菜单的文字 → 命令

    func testServicesSaveMapsTheSelectedText() throws {
        let command = try QuickEntryCommand.servicesSave(text: "选中的一段话\n第二行").get()
        guard case .save(let save) = command else { return XCTFail("应为 save，实际 \(command)") }
        XCTAssertEqual(save.text, "选中的一段话\n第二行")
        XCTAssertNil(save.title)
        XCTAssertNil(save.url)
    }

    func testServicesSaveWithNoSelectionFails() {
        XCTAssertEqual(failure(QuickEntryCommand.servicesSave(text: "")), .missingText)
        XCTAssertEqual(failure(QuickEntryCommand.servicesSave(text: " \n ")), .missingText)
    }

    // MARK: - 收件口：三个入口走同一段路，差别只有来源标记 / 日志 / 开关

    private final class Spy {
        var records: [(content: String, sourceApp: String?, sourceUrl: String?, type: RecordType)] = []
        var panelShows = 0
        var searches: [String] = []
        var screenshots = 0
        var hints: [String] = []
        var logs: [String] = []
        var writesEnabled = true

        var environment: QuickEntryService.Environment {
            QuickEntryService.Environment(
                addRecord: { content, _, sourceApp, sourceUrl, type in
                    self.records.append((content, sourceApp, sourceUrl, type))
                    return true
                },
                startScreenshot: { self.screenshots += 1 },
                showPanel: { self.panelShows += 1 },
                search: { self.searches.append($0) },
                showHistory: {}, openURL: { _ in },
                hint: { self.hints.append($0) },
                writesEnabled: { self.writesEnabled },
                log: { level, message in self.logs.append("\(level): \(message)") })
        }
    }

    private var spy: Spy!
    private var service: QuickEntryService!

    override func setUp() {
        super.setUp()
        spy = Spy()
        service = QuickEntryService(environment: spy.environment)
    }

    func testShortcutsSaveGoesThroughTheSameServiceWithItsOwnMarker() {
        XCTAssertEqual(service.handleShortcutsSave(text: "a", title: "T", url: nil), .saved(wasTruncated: false))
        XCTAssertEqual(spy.records.count, 1)
        XCTAssertEqual(spy.records[0].content, "T\n\na")
        XCTAssertEqual(spy.records[0].sourceApp, "快捷入口：快捷指令")
        XCTAssertEqual(spy.records[0].type, .text)
        XCTAssertEqual(spy.panelShows, 1)
        XCTAssertTrue(spy.logs.contains { $0.hasPrefix("info:") && $0.contains("快捷指令 写入记录") })
    }

    func testShortcutsSaveIsGatedByTheWriteSwitch() {
        spy.writesEnabled = false
        XCTAssertEqual(service.handleShortcutsSave(text: "a", title: nil, url: nil), .refusedWritesDisabled)
        XCTAssertTrue(spy.records.isEmpty)
        XCTAssertEqual(spy.hints.count, 1)
    }

    func testShortcutsSearchAndScreenshotAreNotGated() {
        spy.writesEnabled = false
        XCTAssertEqual(service.handleShortcutsSearch(query: "x"), .searched("x"))
        XCTAssertEqual(service.perform(.success(.screenshot(callback: .none)), source: .shortcuts), .screenshot)
        XCTAssertEqual(spy.searches, ["x"])
        XCTAssertEqual(spy.screenshots, 1)
        XCTAssertTrue(spy.logs.contains { $0.contains("快捷指令 搜索「x」") })
        XCTAssertTrue(spy.logs.contains { $0.contains("快捷指令 触发截图") })
    }

    func testServicesSaveWorksEvenWhenTheWriteSwitchIsOff() {
        // 服务菜单是用户在当前 App 里亲手选的菜单项，不是「别的程序替用户写」
        spy.writesEnabled = false
        XCTAssertEqual(service.handleServices(text: "选中的"), .saved(wasTruncated: false))
        XCTAssertEqual(spy.records.count, 1)
        XCTAssertEqual(spy.records[0].sourceApp, "快捷入口：服务菜单")
        XCTAssertEqual(spy.records[0].content, "选中的")
        XCTAssertTrue(spy.hints.isEmpty)
    }

    func testServicesSelectionThatIsALinkBecomesALinkRecord() {
        XCTAssertEqual(service.handleServices(text: "https://example.com/x"), .saved(wasTruncated: false))
        XCTAssertEqual(spy.records[0].type, .url)
        XCTAssertEqual(spy.records[0].sourceUrl, "https://example.com/x")
    }

    func testInvalidInputIsLoggedNotSaved() {
        XCTAssertEqual(service.handleServices(text: "  "), .failed(.missingText))
        XCTAssertEqual(service.handleShortcutsSearch(query: ""), .failed(.missingQuery))
        XCTAssertTrue(spy.records.isEmpty)
        XCTAssertTrue(spy.logs.contains { $0.contains("服务菜单 入参不合法") })
        XCTAssertTrue(spy.logs.contains { $0.contains("快捷指令 入参不合法") })
    }

    func testURLSchemeBehaviourDidNotChange() {
        XCTAssertEqual(service.handle(URL(string: "quitenote://save?text=a")!), .saved(wasTruncated: false))
        XCTAssertEqual(spy.records[0].sourceApp, "快捷入口：URL scheme")
        XCTAssertTrue(spy.logs.contains { $0.contains("URL scheme 写入记录") }, "冒烟断言的就是这一行")
        XCTAssertEqual(service.handle(URL(string: "quitenote://export")!), .failed(.unknownRoute("export")))
        XCTAssertEqual(service.handle(URL(string: "quitenote://screenshot")!), .screenshot)
        XCTAssertTrue(spy.logs.contains { $0.contains("URL scheme 触发截图") })
    }

    // MARK: - 进程内转发点

    @MainActor
    func testRelayReportsNotReadyUntilTheAppInstallsAHandler() async {
        QuickEntryRelay.uninstall()
        XCTAssertFalse(QuickEntryRelay.isInstalled)
        let started = Date()
        let outcome = await QuickEntryRelay.dispatch(.success(.show(callback: .none)), source: .services, timeout: 0.3)
        XCTAssertNil(outcome, "App 没启动完（没有 handler）→ nil，调用方报「没就绪」")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.25, "要等满超时，不能立刻放弃")
    }

    @MainActor
    func testRelayHandsTheCommandAndTheSourceToTheInstalledHandler() async {
        let service = self.service!
        QuickEntryRelay.install { result, source in service.perform(result, source: source) }
        XCTAssertTrue(QuickEntryRelay.isInstalled)
        let outcome = await QuickEntryRelay.dispatch(QuickEntryCommand.servicesSave(text: "经转发点"), source: .services)
        XCTAssertEqual(outcome, .saved(wasTruncated: false))
        XCTAssertEqual(spy.records.map { $0.content }, ["经转发点"])
        XCTAssertEqual(spy.records[0].sourceApp, "快捷入口：服务菜单", "入口要原样带到收件口")
        QuickEntryRelay.uninstall()
    }

    // MARK: - 快捷指令里显示的一句话

    func testIntentDialogsForOutcomes() {
        XCTAssertEqual(QuickEntryIntentRunner.dialog(for: .saved(wasTruncated: false)), "已存入 Quite Note")
        XCTAssertTrue(QuickEntryIntentRunner.dialog(for: .saved(wasTruncated: true)).contains("只存了前"))
        XCTAssertEqual(QuickEntryIntentRunner.dialog(for: .searched("abc")), "正在 Quite Note 里搜索「abc」")
        XCTAssertEqual(QuickEntryIntentRunner.dialog(for: .screenshot), "已开始截图，请选择区域")
        XCTAssertEqual(QuickEntryIntentRunner.dialog(for: .refusedWritesDisabled),
                       "已忽略其它 App 的写入：可在「设置 → 快捷入口」里重新开启")
        XCTAssertEqual(QuickEntryIntentRunner.dialog(for: .failed(.missingText)), QuickEntryIntentRunner.message(for: .missingText))
    }

    func testIntentErrorMessagesNeverEchoTheInput() {
        XCTAssertEqual(QuickEntryIntentRunner.message(for: .missingText), "没有可存入的内容：请给「内容」或「链接」")
        XCTAssertEqual(QuickEntryIntentRunner.message(for: .missingQuery), "请提供搜索关键词")
        XCTAssertEqual(QuickEntryIntentRunner.message(for: .invalidParameter("url")), "链接只能是 http(s) 地址")
        // 入参错误里不带参数内容：QuickEntryError 只带参数名，这句话不可能带上用户的正文
        XCTAssertEqual(QuickEntryIntentError(message: QuickEntryIntentRunner.message(for: .invalidParameter("url"))).errorDescription,
                       "链接只能是 http(s) 地址")
    }
}
