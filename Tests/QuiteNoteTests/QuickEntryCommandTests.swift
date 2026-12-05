import XCTest
@testable import QuiteNote

/// 快捷入口：URL 契约的解析（纯函数）+ 收件口到 addRecord 的参数映射。
///
/// 设计稿 4.6：每条路由、缺参、非法输入、超长文本、回跳地址过滤、参数映射。
/// URL 契约不许悄悄变——这里的断言就是契约；要改契约，连这里和冒烟一起改。
final class QuickEntryCommandTests: XCTestCase {


    private func parse(_ raw: String) -> Result<QuickEntryCommand, QuickEntryError> {
        QuickEntryCommand.parse(URL(string: raw)!)
    }

    private func url(_ raw: String) -> URL { URL(string: raw)! }

    // MARK: - 各路由的正常解析

    func testSaveWithTextAndTitle() throws {
        let command = try parse("quitenote://save?text=hello%20world&title=My%20Title").get()
        guard case .save(let save) = command else { return XCTFail("应为 save，实际 \(command)") }
        XCTAssertEqual(save.text, "hello world")
        XCTAssertEqual(save.title, "My Title")
        XCTAssertNil(save.url)
        XCTAssertFalse(save.wasTruncated)
        XCTAssertEqual(save.callback, .none)
    }

    func testSaveDecodesChineseAndSpecialCharacters() throws {
        let command = try parse("quitenote://save?text=%E4%BD%A0%E5%A5%BD%2C%20a%26b%3Dc").get()
        guard case .save(let save) = command else { return XCTFail("应为 save") }
        XCTAssertEqual(save.text, "你好, a&b=c")
    }

    func testSaveWithLinkOnly() throws {
        let command = try parse("quitenote://save?url=https%3A%2F%2Fexample.com%2Fa%3Fb%3D1").get()
        guard case .save(let save) = command else { return XCTFail("应为 save") }
        XCTAssertNil(save.text)
        XCTAssertEqual(save.url, "https://example.com/a?b=1")
    }

    func testScreenshotSearchShowHistory() throws {
        XCTAssertEqual(try parse("quitenote://screenshot").get(), .screenshot(callback: .none))
        XCTAssertEqual(try parse("quitenote://search?q=hello").get(), .search(query: "hello", callback: .none))
        XCTAssertEqual(try parse("quitenote://show").get(), .show(callback: .none))
        XCTAssertEqual(try parse("quitenote://history").get(), .history(callback: .none))
    }

    func testRouteIsCaseInsensitiveAndAcceptsPathForm() throws {
        XCTAssertEqual(try parse("QUITENOTE://Show").get(), .show(callback: .none))
        XCTAssertEqual(try parse("quitenote:///search?q=x").get(), .search(query: "x", callback: .none))
    }

    func testQueryTrimsSurroundingWhitespace() throws {
        let command = try parse("quitenote://search?q=%20%20hello%20%20").get()
        XCTAssertEqual(command, .search(query: "hello", callback: .none))
    }

    func testDuplicateParameterTakesTheFirstValue() throws {
        let command = try parse("quitenote://search?q=first&q=second").get()
        guard case .search(let query, _) = command else { return XCTFail("应为 search") }
        XCTAssertEqual(query, "first")
    }

    func testEveryShippedExampleParses() {
        // 设置页给用户复制的例子必须都是合法契约
        for example in QuickEntryCommand.examples {
            guard let url = URL(string: example.url) else { return XCTFail("例子不是合法 URL：\(example.url)") }
            XCTAssertNoThrow(try QuickEntryCommand.parse(url).get(), "例子解析失败：\(example.url)")
        }
    }

    // MARK: - 缺参

    func testSaveWithoutTextOrURLFails() {
        XCTAssertEqual(parse("quitenote://save").failureValue, .missingText)
        XCTAssertEqual(parse("quitenote://save?title=only-title").failureValue, .missingText)
        XCTAssertEqual(parse("quitenote://save?text=").failureValue, .missingText)
        XCTAssertEqual(parse("quitenote://save?text=%20%20%0A").failureValue, .missingText, "纯空白 text 且没给 url")
    }

    func testSearchWithoutQueryFails() {
        XCTAssertEqual(parse("quitenote://search").failureValue, .missingQuery)
        XCTAssertEqual(parse("quitenote://search?q=").failureValue, .missingQuery)
        XCTAssertEqual(parse("quitenote://search?q=%20").failureValue, .missingQuery)
    }

    // MARK: - 未知路由 / 非法输入

    func testUnknownRouteFails() {
        XCTAssertEqual(parse("quitenote://export").failureValue, .unknownRoute("export"))
        XCTAssertEqual(parse("quitenote://delete?id=1").failureValue, .unknownRoute("delete"),
                       "外部入口没有删除：只能往里加")
    }

    func testMissingRouteFails() {
        XCTAssertEqual(parse("quitenote://").failureValue, .missingRoute)
        XCTAssertEqual(parse("quitenote:///").failureValue, .missingRoute)
    }

    func testOtherSchemeFails() {
        XCTAssertEqual(parse("https://example.com/save?text=a").failureValue, .wrongScheme("https"))
    }

    func testMalformedRawStringFails() {
        guard case .failure = QuickEntryCommand.parse("not a url") else { return XCTFail("应失败") }
        guard case .failure = QuickEntryCommand.parse("") else { return XCTFail("空串应失败") }
    }

    func testSaveRejectsNonWebURLParameter() {
        XCTAssertEqual(parse("quitenote://save?url=javascript:alert(1)").failureValue, .invalidParameter("url"))
        XCTAssertEqual(parse("quitenote://save?url=notaurl").failureValue, .invalidParameter("url"))
        XCTAssertEqual(parse("quitenote://save?url=file:///etc/passwd").failureValue, .invalidParameter("url"))
    }

    // MARK: - 回跳地址

    func testCallbackAcceptsHTTPAndCustomSchemes() throws {
        let command = try parse("quitenote://save?text=a&x-success=https://example.com/done&x-cancel=shortcuts://back").get()
        guard case .save(let save) = command else { return XCTFail("应为 save") }
        XCTAssertEqual(save.callback.success, url("https://example.com/done"))
        XCTAssertEqual(save.callback.cancel, url("shortcuts://back"))
    }

    func testCallbackWithoutParametersIsNone() throws {
        let command = try parse("quitenote://show").get()
        XCTAssertEqual(command, .show(callback: .none))
    }

    func testCallbackRejectsAddressesWithoutScheme() {
        for bad in ["www.apple.com", "example.com/done", "%2Fetc%2Fpasswd"] {
            XCTAssertEqual(parse("quitenote://show?x-success=\(bad)").failureValue, .invalidCallback("x-success"), bad)
            XCTAssertEqual(parse("quitenote://show?x-cancel=\(bad)").failureValue, .invalidCallback("x-cancel"), bad)
        }
    }

    func testCallbackRejectsEmptyFileAndSelfScheme() {
        XCTAssertEqual(parse("quitenote://show?x-success=").failureValue, .invalidCallback("x-success"))
        XCTAssertEqual(parse("quitenote://show?x-success=file:///etc/passwd").failureValue, .invalidCallback("x-success"),
                       "不给外部调用方打开本地文件")
        XCTAssertEqual(parse("quitenote://show?x-success=quitenote://show").failureValue, .invalidCallback("x-success"),
                       "自己调自己会绕环")
    }

    func testInvalidCallbackFailsTheWholeCommand() {
        // 回跳地址非法 = 输入非法：不执行 save，也不帮调用方打开任何地址
        XCTAssertEqual(parse("quitenote://save?text=a&x-success=www.apple.com").failureValue, .invalidCallback("x-success"))
    }

    func testValidCallbackURLHelper() {
        XCTAssertNotNil(QuickEntryCommand.validCallbackURL("https://a.b/c?d=e"))
        XCTAssertNotNil(QuickEntryCommand.validCallbackURL("my-app+2.v1://x"), "RFC 3986 scheme 允许 + - . 和数字")
        XCTAssertNotNil(QuickEntryCommand.validCallbackURL(" HTTPS://A.B "), "大小写和首尾空白不敏感")
        XCTAssertNil(QuickEntryCommand.validCallbackURL("1abc://x"), "scheme 必须字母开头")
        XCTAssertNil(QuickEntryCommand.validCallbackURL("ab c://x"), "scheme 里不能有空白")
    }

    // MARK: - 超长文本

    func testTextOverLimitIsTruncatedAndFlagged() throws {
        let oversized = String(repeating: "a", count: QuickEntryCommand.maxTextLength + 1)
        let command = try parse("quitenote://save?text=\(oversized)").get()
        guard case .save(let save) = command else { return XCTFail("应为 save") }
        XCTAssertEqual(save.text?.count, QuickEntryCommand.maxTextLength)
        XCTAssertTrue(save.wasTruncated)
    }

    func testTextAtLimitIsKeptWhole() throws {
        let exact = String(repeating: "a", count: QuickEntryCommand.maxTextLength)
        let command = try parse("quitenote://save?text=\(exact)").get()
        guard case .save(let save) = command else { return XCTFail("应为 save") }
        XCTAssertEqual(save.text?.count, QuickEntryCommand.maxTextLength)
        XCTAssertFalse(save.wasTruncated)
    }

    func testTruncationCountsCharactersNotBytes() throws {
        // 「你」在 UTF-8 里是 3 字节：上限按字符数算
        let oversized = String(repeating: "你", count: QuickEntryCommand.maxTextLength + 5)
        let command = try parse("quitenote://save?text=\(oversized.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)").get()
        guard case .save(let save) = command else { return XCTFail("应为 save") }
        XCTAssertEqual(save.text?.count, QuickEntryCommand.maxTextLength)
        XCTAssertTrue(save.wasTruncated)
    }

    func testSearchQueryIsCapped() throws {
        let long = String(repeating: "q", count: QuickEntryCommand.maxQueryLength + 50)
        let command = try parse("quitenote://search?q=\(long)").get()
        guard case .search(let query, _) = command else { return XCTFail("应为 search") }
        XCTAssertEqual(query.count, QuickEntryCommand.maxQueryLength)
    }

    // MARK: - 宽松解析（URLComponents 判坏时的兜底）

    func testLooseQueryParserSplitsAndDecodes() {
        let query = QuickEntryQuery(rawQuery: "text=a|b&title=%E4%BD%A0%E5%A5%BD&flag&b=1&b=2")
        XCTAssertEqual(query.first("text"), "a|b")
        XCTAssertEqual(query.first("title"), "你好")
        XCTAssertEqual(query.first("flag"), "")
        XCTAssertEqual(query.first("b"), "1", "同名取第一个")
        XCTAssertNil(query.first("missing"))
    }

    func testUnescapedPipeDoesNotLoseTheText() throws {
        // 没转义的竖线在部分系统上会让 URLComponents 返回 nil；两种情况下文本都要在
        let command = try parse("quitenote://save?text=a|b").get()
        guard case .save(let save) = command else { return XCTFail("应为 save") }
        XCTAssertEqual(save.text, "a|b")
    }

    // MARK: - 收件口 → addRecord 的参数映射（纯函数）

    func testRecordInputLinkOnlyBecomesURLRecord() {
        let input = QuickEntryService.recordInput(for: .init(text: nil, title: nil, url: "https://example.com/a",
                                                            wasTruncated: false, callback: .none))
        XCTAssertEqual(input.content, "https://example.com/a")
        XCTAssertEqual(input.type, .url)
        XCTAssertEqual(input.sourceUrl, "https://example.com/a")
        XCTAssertEqual(input.sourceApp, QuickEntryCommand.sourceMarker)
        XCTAssertEqual(input.hash, ClipboardService.sha1("https://example.com/a"),
                       "hash 与剪贴板采集同口径：同一内容从两个入口进来只会有一条记录")
    }

    func testRecordInputPureLinkTextBecomesURLRecord() {
        let input = QuickEntryService.recordInput(for: .init(text: "https://example.com/b", title: nil, url: nil,
                                                            wasTruncated: false, callback: .none))
        XCTAssertEqual(input.type, .url)
        XCTAssertEqual(input.content, "https://example.com/b")
        XCTAssertEqual(input.sourceUrl, "https://example.com/b")
    }

    func testRecordInputTextWithTitle() {
        let input = QuickEntryService.recordInput(for: .init(text: "正文", title: " 标题 ", url: "https://example.com/src",
                                                            wasTruncated: false, callback: .none))
        XCTAssertEqual(input.type, .text)
        XCTAssertEqual(input.content, "标题\n\n正文", "标题在第一行")
        XCTAssertEqual(input.sourceUrl, "https://example.com/src", "url 参数是这条记录的来源链接")
    }

    func testRecordInputTextOnlyHasNoSourceURL() {
        let input = QuickEntryService.recordInput(for: .init(text: "正文", title: nil, url: nil,
                                                            wasTruncated: false, callback: .none))
        XCTAssertEqual(input.type, .text)
        XCTAssertEqual(input.content, "正文")
        XCTAssertNil(input.sourceUrl)
    }

    func testRecordInputDoesNotAlterTruncatedText() {
        let truncated = String(repeating: "x", count: QuickEntryCommand.maxTextLength)
        let input = QuickEntryService.recordInput(for: .init(text: truncated, title: nil, url: nil,
                                                            wasTruncated: true, callback: .none))
        XCTAssertEqual(input.content.count, QuickEntryCommand.maxTextLength)
    }

    func testIsPureLink() {
        XCTAssertTrue(QuickEntryService.isPureLink("https://a.b"))
        XCTAssertTrue(QuickEntryService.isPureLink("mailto:a@b.c"))
        XCTAssertFalse(QuickEntryService.isPureLink("https://a.b 还有一段话"), "带空白就不是纯链接")
        XCTAssertFalse(QuickEntryService.isPureLink(""))
        XCTAssertFalse(QuickEntryService.isPureLink("plain text"))
    }
}

// MARK: - 收件服务（假环境，不碰窗口 / 剪贴板 / NSWorkspace）

final class QuickEntryServiceTests: XCTestCase {

    /// 把收件服务碰到的每个外部能力都记下来
    private final class Spy {
        var records: [(content: String, hash: String, sourceApp: String?, sourceUrl: String?, type: RecordType)] = []
        var screenshots = 0
        var panelShows = 0
        var searches: [String] = []
        var historyShows = 0
        var opened: [URL] = []
        var hints: [String] = []
        var logs: [String] = []
        var writesEnabled = true
        var saveSucceeds = true

        var environment: QuickEntryService.Environment {
            QuickEntryService.Environment(
                addRecord: { content, hash, sourceApp, sourceUrl, type in
                    self.records.append((content, hash, sourceApp, sourceUrl, type))
                    return self.saveSucceeds
                },
                startScreenshot: { self.screenshots += 1 },
                showPanel: { self.panelShows += 1 },
                search: { self.searches.append($0) },
                showHistory: { self.historyShows += 1 },
                openURL: { self.opened.append($0) },
                hint: { self.hints.append($0) },
                writesEnabled: { self.writesEnabled },
                log: { level, message in self.logs.append("\(level): \(message)") }
            )
        }
    }

    private var spy: Spy!
    private var service: QuickEntryService!

    override func setUp() {
        super.setUp()
        spy = Spy()
        service = QuickEntryService(environment: spy.environment)
    }

    private func handle(_ raw: String) -> QuickEntryService.Outcome {
        service.handle(URL(string: raw)!)
    }

    func testSaveGoesThroughAddRecordWithMappedParameters() {
        let outcome = handle("quitenote://save?url=https%3A%2F%2Fexample.com%2Fa")
        XCTAssertEqual(outcome, .saved(wasTruncated: false))
        XCTAssertEqual(spy.records.count, 1)
        let call = spy.records[0]
        XCTAssertEqual(call.content, "https://example.com/a")
        XCTAssertEqual(call.hash, ClipboardService.sha1("https://example.com/a"))
        XCTAssertEqual(call.sourceApp, QuickEntryCommand.sourceMarker)
        XCTAssertEqual(call.sourceUrl, "https://example.com/a")
        XCTAssertEqual(call.type, .url)
        XCTAssertEqual(spy.panelShows, 1, "保存后把主面板亮出来")
        XCTAssertTrue(spy.hints.isEmpty)
        XCTAssertTrue(spy.logs.contains { $0.hasPrefix("info:") && $0.contains("URL scheme 写入记录") })
    }

    /// 保存失败（addRecord 没落库）必须报失败：记 error 日志、给用户一句提示，不亮面板、不回 x-success。
    /// 2026-12-05 评审发现：此前照样回 success、返回 saved——快捷指令里会显示「已存入 Quite Note」
    func testFailedSaveIsReportedAsFailed() {
        spy.saveSucceeds = false
        XCTAssertEqual(handle("quitenote://save?text=a&x-success=https://example.com/done"), .failed(.saveFailed))
        XCTAssertTrue(spy.logs.contains { $0.hasPrefix("error:") && $0.contains("写入失败") })
        XCTAssertEqual(spy.hints, ["没能存进 Quite Note，请稍后再试"], "要给用户一句看得见的提示")
        XCTAssertTrue(spy.opened.isEmpty, "没存上不得回 x-success")
        XCTAssertEqual(spy.panelShows, 0, "没存上不亮面板")
    }

    /// 截断了也没存上：只算失败，不再叠一句「已截断」
    func testFailedTruncatedSaveIsStillAFailure() {
        spy.saveSucceeds = false
        let oversized = String(repeating: "a", count: QuickEntryCommand.maxTextLength + 1)
        XCTAssertEqual(handle("quitenote://save?text=\(oversized)"), .failed(.saveFailed))
        XCTAssertEqual(spy.hints, ["没能存进 Quite Note，请稍后再试"])
    }

    func testSaveOpensSuccessCallback() {
        _ = handle("quitenote://save?text=a&x-success=https://example.com/done")
        XCTAssertEqual(spy.opened, [URL(string: "https://example.com/done")!])
    }

    func testTruncatedSaveHintsTheUser() {
        let oversized = String(repeating: "a", count: QuickEntryCommand.maxTextLength + 1)
        XCTAssertEqual(handle("quitenote://save?text=\(oversized)"), .saved(wasTruncated: true))
        XCTAssertEqual(spy.records[0].content.count, QuickEntryCommand.maxTextLength, "落库的是截断后的文本")
        XCTAssertEqual(spy.hints.count, 1, "超长要给用户可见的提示")
    }

    func testDisabledSwitchRefusesTheWriteAndCancelsBack() {
        spy.writesEnabled = false
        let outcome = handle("quitenote://save?text=a&x-success=https://example.com/done&x-cancel=shortcuts://back")
        XCTAssertEqual(outcome, .refusedWritesDisabled)
        XCTAssertTrue(spy.records.isEmpty, "开关关着时不得写任何数据")
        XCTAssertEqual(spy.opened, [URL(string: "shortcuts://back")!], "回 x-cancel，不回 x-success")
        XCTAssertEqual(spy.hints.count, 1, "关着时给一条轻提示")
        XCTAssertEqual(spy.panelShows, 0)
        XCTAssertTrue(spy.logs.contains { $0.hasPrefix("warning:") })
    }

    func testOtherRoutesAreNotGatedByTheWriteSwitch() {
        spy.writesEnabled = false
        XCTAssertEqual(handle("quitenote://screenshot"), .screenshot)
        XCTAssertEqual(handle("quitenote://search?q=a"), .searched("a"))
        XCTAssertEqual(handle("quitenote://show"), .shown)
        XCTAssertEqual(handle("quitenote://history"), .history)
        XCTAssertEqual(spy.screenshots, 1)
        XCTAssertEqual(spy.searches, ["a"])
        XCTAssertEqual(spy.panelShows, 1)
        XCTAssertEqual(spy.historyShows, 1)
        XCTAssertTrue(spy.hints.isEmpty)
    }

    func testFailedParseDoesNothingAndOpensNothing() {
        XCTAssertEqual(handle("quitenote://export"), .failed(.unknownRoute("export")))
        XCTAssertEqual(handle("quitenote://save"), .failed(.missingText))
        XCTAssertEqual(handle("quitenote://save?text=a&x-success=www.apple.com"), .failed(.invalidCallback("x-success")))
        XCTAssertTrue(spy.records.isEmpty)
        XCTAssertTrue(spy.opened.isEmpty, "非法输入不帮调用方打开任何地址")
        XCTAssertEqual(spy.panelShows, 0)
        XCTAssertTrue(spy.logs.contains { $0.hasPrefix("warning:") && $0.contains("URL scheme 解析失败") })
    }

    func testParseFailureLogDoesNotLeakTheTextParameter() {
        _ = handle("quitenote://export?text=SECRET-BODY")
        let failureLog = spy.logs.first { $0.contains("URL scheme 解析失败") } ?? ""
        XCTAssertFalse(failureLog.contains("SECRET-BODY"), "日志不带正文：\(failureLog)")
    }

}

private extension Result {
    var failureValue: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

// MARK: - 真 RecordStore 走一遍（隔离库）

final class QuickEntryRecordStoreIntegrationTests: XCTestCase {

    override func setUp() {
        super.setUp()
        // 数据隔离红线：触达存储单例前先把存储根指到临时目录
        TestStorageIsolation.activate
    }

    /// 收件口 → 真 addRecord：类型 / 来源标记落库正确；同一内容第二次进来走 store 现成的 hash 去重
    func testSaveEndsUpInStoreAndDeduplicatesByHash() {
        let store = RecordStore()
        let environment = QuickEntryService.Environment(
            addRecord: { content, hash, sourceApp, sourceUrl, type in
                store.addRecord(content: content, hash: hash, sourceApp: sourceApp, sourceUrl: sourceUrl, type: type) != nil
            },
            startScreenshot: {}, showPanel: {}, search: { _ in }, showHistory: {},
            openURL: { _ in }, hint: { _ in }, writesEnabled: { true }, log: { _, _ in })
        let service = QuickEntryService(environment: environment)

        let token = UUID().uuidString
        let link = "https://example.com/\(token)"
        XCTAssertEqual(service.handle(URL(string: "quitenote://save?url=\(link)")!), .saved(wasTruncated: false))

        let hash = ClipboardService.sha1(link)
        // addRecord 往内存列表的插入是 DispatchQueue.main.async（代码实锤）——等待一律轮询，不写死 sleep
        let record = pollUntil(timeout: 5) { store.records.first { $0.hash == hash } }
        XCTAssertNotNil(record, "纯链接应作为一条记录入库")
        XCTAssertEqual(record?.type, .url)
        XCTAssertEqual(record?.sourceApp, QuickEntryCommand.sourceMarker)
        XCTAssertEqual(record?.content, link)

        // 同一内容再进来：addRecord 按 hash 命中已有记录，不新增
        XCTAssertEqual(service.handle(URL(string: "quitenote://save?url=\(link)")!), .saved(wasTruncated: false))
        XCTAssertEqual(store.records.filter { $0.hash == hash }.count, 1, "同内容只留一条")
    }

    /// 在主线程上轮询到条件成立为止（每 20ms 让一次 runloop）
    private func pollUntil<T>(timeout: TimeInterval, _ condition: () -> T?) -> T? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let value = condition() { return value }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }
}
