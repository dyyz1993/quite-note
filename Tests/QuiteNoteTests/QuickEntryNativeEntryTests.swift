import XCTest
import AppIntents
@testable import QuiteNote

/// 快捷入口第二批：快捷指令动作 / 服务菜单 → 同一个收件口。
///
/// 三层都打得到：三个动作的 `perform()`（装一个指向假收件口的 relay，真的调到动作本身）、
/// 收件口对快捷指令这个来源的处理、纯函数部分（参数 → `QuickEntryCommand` 的映射、来源标记、
/// 快捷指令里显示的一句话）。不碰窗口、不碰剪贴板：收件口的触点全在假环境里。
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
        var saveSucceeds = true

        var environment: QuickEntryService.Environment {
            QuickEntryService.Environment(
                addRecord: { content, _, sourceApp, sourceUrl, type in
                    self.records.append((content, sourceApp, sourceUrl, type))
                    return self.saveSucceeds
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

    @MainActor
    override func tearDown() async throws {
        QuickEntryRelay.uninstall()
        try await super.tearDown()
    }

    /// 快捷指令入口的命令（动作里拼的就是它）
    private func shortcutsSave(_ text: String, _ title: String? = nil, _ url: String? = nil) -> Result<QuickEntryCommand, QuickEntryError> {
        QuickEntryCommand.shortcutsSave(text: text, title: title, url: url)
    }

    // MARK: - 三个动作的 perform()：真的调到动作，经 relay 到收件口

    /// 把 relay 指到本用例的假收件口（App 启动时 MainApp 装的就是这个形状的 handler）
    @MainActor
    private func installRelay() {
        let service = self.service!
        QuickEntryRelay.install { result, source in service.perform(result, source: source) }
    }

    @MainActor
    func testSaveActionPerformSavesThroughTheRelay() async throws {
        installRelay()
        let intent = SaveToQuiteNote()
        intent.text = "经动作存进来"
        intent.title = "T"
        _ = try await intent.perform()
        XCTAssertEqual(spy.records.count, 1)
        XCTAssertEqual(spy.records[0].content, "T\n\n经动作存进来")
        XCTAssertEqual(spy.records[0].sourceApp, "快捷入口：快捷指令")
        XCTAssertEqual(spy.records[0].type, .text)
        XCTAssertEqual(spy.panelShows, 1)
        XCTAssertTrue(spy.hints.isEmpty)
    }

    @MainActor
    func testSearchAndScreenshotActionsPerform() async throws {
        spy.writesEnabled = false
        installRelay()
        let search = SearchQuiteNote()
        search.query = "abc"
        _ = try await search.perform()
        let screenshot = StartQuiteNoteScreenshot()
        _ = try await screenshot.perform()
        XCTAssertEqual(spy.searches, ["abc"])
        XCTAssertEqual(spy.screenshots, 1)
        XCTAssertTrue(spy.records.isEmpty)
        XCTAssertEqual(QuickEntryIntentRunner.dialog(for: .searched("abc")), "正在 Quite Note 里搜索「abc」")
    }

    /// 动作给的参数不合法 → 抛 `QuickEntryIntentError`，报错文案是给用户看的那句，什么都没写
    @MainActor
    func testSaveActionWithEmptyInputThrows() async {
        installRelay()
        let intent = SaveToQuiteNote()
        intent.text = "  "
        intent.title = "  "
        intent.url = nil
        await assertThrowsIntentError({ try await intent.perform() }, message: "没有可存入的内容：请给「内容」或「链接」")
        XCTAssertTrue(spy.records.isEmpty)
        XCTAssertEqual(spy.panelShows, 0)
    }

    @MainActor
    func testSearchActionWithoutQueryThrows() async {
        installRelay()
        let intent = SearchQuiteNote()
        intent.query = " "
        await assertThrowsIntentError({ try await intent.perform() }, message: "请提供搜索关键词")
        XCTAssertTrue(spy.searches.isEmpty)
    }

    /// 写入开关关着：写入被拒要抛错——`perform()` 正常返回的话，快捷指令里会显示成成功
    @MainActor
    func testSaveActionRefusedByTheWriteSwitchThrows() async {
        spy.writesEnabled = false
        installRelay()
        let intent = SaveToQuiteNote()
        intent.text = "a"
        await assertThrowsIntentError({ try await intent.perform() },
                                      message: "已忽略其它 App 的写入：可在「设置 → 快捷入口」里重新开启")
        XCTAssertTrue(spy.records.isEmpty)
    }

    /// 记录没存上：动作抛错，不报「已存入」
    @MainActor
    func testSaveActionThrowsWhenTheRecordIsNotStored() async {
        spy.saveSucceeds = false
        installRelay()
        let intent = SaveToQuiteNote()
        intent.text = "a"
        await assertThrowsIntentError({ try await intent.perform() }, message: "没能存进 Quite Note，请稍后再试")
        XCTAssertEqual(spy.panelShows, 0)
    }

    /// App 没装 handler（没启动完）：抛「还没启动完成」，不挂死
    @MainActor
    func testActionThrowsWhenTheRelayHasNoHandler() async {
        QuickEntryRelay.uninstall()
        let intent = StartQuiteNoteScreenshot()
        var message: String?
        do {
            _ = try await intent.perform()
        } catch let error as QuickEntryIntentError {
            message = error.errorDescription
        } catch {
            XCTFail("应该抛 QuickEntryIntentError，实际 \(error)")
        }
        XCTAssertEqual(message, "Quite Note 还没启动完成，请稍后再试")
        XCTAssertEqual(spy.screenshots, 0)
    }

    @MainActor
    private func assertThrowsIntentError(_ body: () async throws -> Void, message expected: String,
                                         file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("应该抛错，实际正常返回了", file: file, line: line)
        } catch let error as QuickEntryIntentError {
            XCTAssertEqual(error.errorDescription, expected, "快捷指令里显示的就是这句", file: file, line: line)
        } catch {
            XCTFail("应该抛 QuickEntryIntentError，实际 \(error)", file: file, line: line)
        }
    }

    // MARK: - 接线与登记（回归钉子）

    /// relay 是启动时的副作用：测试里起不了 App，`applicationDidFinishLaunching` 跑不到，
    /// 所以读 MainApp.swift 的源码断言那一行还在。少了它，三个动作在真机上只会一直等到超时
    /// （2026-12-05 评审发现：把那一行删掉，此前这个文件里没有一个测试会红）。
    func testAppDelegateInstallsTheRelayAtLaunch() throws {
        let mainApp = URL(fileURLWithPath: #filePath)          // Tests/QuiteNoteTests/本文件
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/QuiteNote/App/MainApp.swift")
        let source = try String(contentsOf: mainApp, encoding: .utf8)
        guard let launch = source.range(of: "func applicationDidFinishLaunching") else {
            return XCTFail("MainApp.swift 里找不到 applicationDidFinishLaunching")
        }
        // 方法体 = 从这一行到下一个同级方法声明
        let rest = source[launch.upperBound...]
        let ends = [rest.range(of: "\n    func ")?.lowerBound, rest.range(of: "\n    private var ")?.lowerBound]
            .compactMap { $0 }
        let body = rest[..<(ends.min() ?? rest.endIndex)]
        // 注释掉的不算（红证就是把那一行注释掉）：跳过整行 `//` 和 `/* … */` 块
        var inBlockComment = false
        var installedOnALiveLine = false
        for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if inBlockComment {
                if line.contains("*/") { inBlockComment = false }
                continue
            }
            if line.isEmpty || line.hasPrefix("//") { continue }
            if line.hasPrefix("/*") {
                if !line.dropFirst(2).contains("*/") { inBlockComment = true }
                continue
            }
            if line.contains("QuickEntryRelay.install") { installedOnALiveLine = true }
        }
        XCTAssertTrue(installedOnALiveLine, "applicationDidFinishLaunching 里必须装 QuickEntryRelay")
    }

    /// 「快捷指令」一打开就建议的三个动作：多一个少一个都红（`appShortcuts` 是静态元数据的来源）
    @MainActor
    func testAppShortcutsAreExactlyTheThreeActions() {
        let shortcuts = QuiteNoteAppShortcuts.appShortcuts
        var names: [String] = []
        for shortcut in shortcuts {
            // `AppShortcut` 的属性不公开，动作类型用反射取：preparedIntent（Optional）→ 里面的 intent
            let stored = Mirror(reflecting: shortcut).children.first { $0.label == "preparedIntent" }?.value as Any
            let prepared: Any = Mirror(reflecting: stored).children.first.map(\.value) ?? stored
            let intent: Any = Mirror(reflecting: prepared).children.first { $0.label == "intent" }.map(\.value) ?? prepared
            names.append(String(describing: type(of: intent)))
        }
        XCTAssertEqual(names.count, 3, "\(names)")
        XCTAssertEqual(Set(names), ["SaveToQuiteNote", "SearchQuiteNote", "StartQuiteNoteScreenshot"], "\(names)")
    }

    // MARK: - 收件口对快捷指令这个来源的处理

    func testShortcutsSaveGoesThroughTheSameServiceWithItsOwnMarker() {
        XCTAssertEqual(service.perform(shortcutsSave("a", "T"), source: .shortcuts), .saved(wasTruncated: false))
        XCTAssertEqual(spy.records.count, 1)
        XCTAssertEqual(spy.records[0].content, "T\n\na")
        XCTAssertEqual(spy.records[0].sourceApp, "快捷入口：快捷指令")
        XCTAssertEqual(spy.records[0].type, .text)
        XCTAssertEqual(spy.panelShows, 1)
        XCTAssertTrue(spy.logs.contains { $0.hasPrefix("info:") && $0.contains("快捷指令 写入记录") })
    }

    func testShortcutsSaveIsGatedByTheWriteSwitch() {
        spy.writesEnabled = false
        XCTAssertEqual(service.perform(shortcutsSave("a"), source: .shortcuts), .refusedWritesDisabled)
        XCTAssertTrue(spy.records.isEmpty)
        XCTAssertEqual(spy.hints.count, 1)
    }

    func testShortcutsSearchAndScreenshotAreNotGated() {
        spy.writesEnabled = false
        XCTAssertEqual(service.perform(QuickEntryCommand.shortcutsSearch(query: "x"), source: .shortcuts), .searched("x"))
        XCTAssertEqual(service.perform(.success(.screenshot(callback: .none)), source: .shortcuts), .screenshot)
        XCTAssertEqual(spy.searches, ["x"])
        XCTAssertEqual(spy.screenshots, 1)
        XCTAssertTrue(spy.logs.contains { $0.contains("快捷指令 搜索「x」") })
        XCTAssertTrue(spy.logs.contains { $0.contains("快捷指令 触发截图") })
    }

    func testServicesSaveWorksEvenWhenTheWriteSwitchIsOff() {
        // 服务菜单是用户在当前 App 里亲手选的菜单项，不是「别的程序替用户写」
        spy.writesEnabled = false
        XCTAssertEqual(service.perform(QuickEntryCommand.servicesSave(text: "选中的"), source: .services), .saved(wasTruncated: false))
        XCTAssertEqual(spy.records.count, 1)
        XCTAssertEqual(spy.records[0].sourceApp, "快捷入口：服务菜单")
        XCTAssertEqual(spy.records[0].content, "选中的")
        XCTAssertTrue(spy.hints.isEmpty)
    }

    func testServicesSelectionThatIsALinkBecomesALinkRecord() {
        XCTAssertEqual(service.perform(QuickEntryCommand.servicesSave(text: "https://example.com/x"), source: .services),
                       .saved(wasTruncated: false))
        XCTAssertEqual(spy.records[0].type, .url)
        XCTAssertEqual(spy.records[0].sourceUrl, "https://example.com/x")
    }

    func testInvalidInputIsLoggedNotSaved() {
        XCTAssertEqual(service.perform(shortcutsSave(" "), source: .shortcuts), .failed(.missingText))
        XCTAssertEqual(service.perform(QuickEntryCommand.shortcutsSearch(query: ""), source: .shortcuts), .failed(.missingQuery))
        XCTAssertEqual(service.perform(QuickEntryCommand.servicesSave(text: "  "), source: .services), .failed(.missingText))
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

    /// 入参不合法 / 被拒 / 保存失败：`run` 抛错，不返回一句话（返回的话快捷指令里看着像成功）
    @MainActor
    func testRunnerThrowsInsteadOfReturningUnsuccessfulOutcomes() async {
        installRelay()
        spy.writesEnabled = false
        await assertThrowsIntentError({ _ = try await QuickEntryIntentRunner.run(shortcutsSave("a"), source: .shortcuts) },
                                      message: "已忽略其它 App 的写入：可在「设置 → 快捷入口」里重新开启")
        await assertThrowsIntentError({ _ = try await QuickEntryIntentRunner.run(shortcutsSave(" "), source: .shortcuts) },
                                      message: "没有可存入的内容：请给「内容」或「链接」")
        spy.writesEnabled = true
        spy.saveSucceeds = false
        await assertThrowsIntentError({ _ = try await QuickEntryIntentRunner.run(shortcutsSave("a"), source: .shortcuts) },
                                      message: "没能存进 Quite Note，请稍后再试")
        XCTAssertEqual(QuickEntryIntentRunner.message(for: .saveFailed), "没能存进 Quite Note，请稍后再试")
    }

    func testIntentDialogsForOutcomes() {
        XCTAssertEqual(QuickEntryIntentRunner.dialog(for: .saved(wasTruncated: false)), "已存入 Quite Note")
        XCTAssertTrue(QuickEntryIntentRunner.dialog(for: .saved(wasTruncated: true)).contains("只存了前"))
        XCTAssertEqual(QuickEntryIntentRunner.dialog(for: .searched("abc")), "正在 Quite Note 里搜索「abc」")
        XCTAssertEqual(QuickEntryIntentRunner.dialog(for: .screenshot), "已开始截图，请选择区域")
        // 没成的结果 `run` 不会返回，这里只保证 dialog 不替它们编一句「成功」的话
        XCTAssertEqual(QuickEntryIntentRunner.dialog(for: .refusedWritesDisabled), "")
        XCTAssertEqual(QuickEntryIntentRunner.dialog(for: .failed(.missingText)), "")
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
