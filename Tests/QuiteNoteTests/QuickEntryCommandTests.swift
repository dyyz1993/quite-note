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

    // MARK: - scrollcapture：只在开发变体里认（#258）

    /// 正式版里这个路由必须不存在：不需要用户框选就能持续截屏，滥用面比 screenshot 大
    func testScrollCaptureIsUnknownRouteOutsideDevBuild() {
        XCTAssertEqual(parse("quitenote://scrollcapture?x=10&y=20&w=400&h=600").failureValue,
                       .unknownRoute("scrollcapture"),
                       "正式版 / 商店版里不认这个路由")
        XCTAssertFalse(QuickEntryCommand.allRoutes.contains("scrollcapture"), "不进对外契约")
    }

    func testScrollCaptureParsesInDevBuild() throws {
        let command = try QuickEntryCommand.parse(
            url("quitenote://scrollcapture?x=10&y=20&w=400&h=600"), isDevBuild: true).get()
        guard case .scrollCapture(let rect, let callback) = command else { return XCTFail("应为 scrollCapture，实际 \(command)") }
        XCTAssertEqual(rect.cgRect, CGRect(x: 10, y: 20, width: 400, height: 600))
        XCTAssertEqual(callback, .none)
    }

    func testScrollCaptureRejectsBadRects() {
        let bad = [
            "quitenote://scrollcapture",                                   // 全缺
            "quitenote://scrollcapture?x=10&y=20&w=400",                   // 缺 h
            "quitenote://scrollcapture?x=a&y=20&w=400&h=600",              // 非数字
            "quitenote://scrollcapture?x=10&y=20&w=10&h=600",              // 太窄
            "quitenote://scrollcapture?x=10&y=20&w=40&h=600",              // 比下限（64）矮/窄
            "quitenote://scrollcapture?x=10&y=20&w=400&h=nan",             // NaN
            "quitenote://scrollcapture?x=inf&y=20&w=400&h=600",            // inf
        ]
        for raw in bad {
            XCTAssertEqual(QuickEntryCommand.parse(url(raw), isDevBuild: true).failureValue,
                           .invalidParameter("rect"), raw)
        }
    }

    // MARK: - dev-record：录屏的 Dev 专属路由（给「录下来给我看」用）

    /// 正式版里不存在
    func testDevRecordIsUnknownRouteOutsideDevBuild() {
        XCTAssertEqual(parse("quitenote://dev-record?x=0&y=0&w=1280&h=800").failureValue, .unknownRoute("dev-record"))
        XCTAssertEqual(parse("quitenote://dev-record-stop").failureValue, .unknownRoute("dev-record-stop"))
        XCTAssertEqual(parse("quitenote://dev-scroll-stop").failureValue, .unknownRoute("dev-scroll-stop"))
    }

    func testDevRecordParsesInDevBuild() throws {
        let start = try QuickEntryCommand.parse(url("quitenote://dev-record?x=0&y=0&w=1280&h=800"), isDevBuild: true).get()
        guard case .devRecord(let rect, let includeSelf, _) = start else { return XCTFail("应为 devRecord，实际 \(start)") }
        XCTAssertEqual(rect.cgRect, CGRect(x: 0, y: 0, width: 1280, height: 800))
        XCTAssertFalse(includeSelf, "默认不录本应用界面")
        let withSelf = try QuickEntryCommand.parse(url("quitenote://dev-record?x=0&y=0&w=640&h=480&self=1"), isDevBuild: true).get()
        guard case .devRecord(_, let includeSelf2, _) = withSelf else { return XCTFail("self=1 没解析出来") }
        XCTAssertTrue(includeSelf2)
        let stop = try QuickEntryCommand.parse(url("quitenote://dev-record-stop"), isDevBuild: true).get()
        guard case .devRecordStop = stop else { return XCTFail("应为 devRecordStop，实际 \(stop)") }
        let stopScroll = try QuickEntryCommand.parse(url("quitenote://dev-scroll-stop"), isDevBuild: true).get()
        guard case .devScrollStop(let plain, _) = stopScroll else { return XCTFail("应为 devScrollStop，实际 \(stopScroll)") }
        XCTAssertNil(plain, "没给 label 就是 nil")
        for (raw, expected) in [("case-1_2", "case-1_2"), ("../evil", nil), ("a b", nil), ("x", "x")] {
            let command = try QuickEntryCommand.parse(url("quitenote://dev-scroll-stop?label=\(raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? raw)"),
                                                      isDevBuild: true).get()
            guard case .devScrollStop(let label, _) = command else { return XCTFail("应为 devScrollStop，实际 \(command)") }
            XCTAssertEqual(label, expected, "label=\(raw)")
        }
    }

    func testScrollCaptureAcceptsTheMinimumSize() throws {
        let side = Int(ScrollCaptureLimits.minimumSelectionPoints)
        let small = try QuickEntryCommand.parse(
            url("quitenote://scrollcapture?x=0&y=0&w=\(side)&h=\(side)"), isDevBuild: true).get()
        guard case .scrollCapture(let rect, _) = small else { return XCTFail("\(side)×\(side) 是下限，应该接受") }
        XCTAssertEqual(rect.cgRect, CGRect(x: 0, y: 0, width: side, height: side))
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

    // MARK: - x-error：解析 / 错误码 / 回跳地址

    func testErrorCallbackIsParsedLikeSuccessAndCancel() throws {
        let command = try parse("quitenote://save?text=a&x-success=https://example.com/done&x-cancel=shortcuts://back&x-error=myapp://fail").get()
        guard case .save(let save) = command else { return XCTFail("应为 save") }
        XCTAssertEqual(save.callback.success, url("https://example.com/done"))
        XCTAssertEqual(save.callback.cancel, url("shortcuts://back"))
        XCTAssertEqual(save.callback.error, url("myapp://fail"))
        // 只给 x-error 时另两个是 nil；`.none` 是三个都 nil
        XCTAssertEqual(try parse("quitenote://show?x-error=myapp://fail").get(), .show(callback: .init(success: nil, cancel: nil, error: url("myapp://fail"))))
        XCTAssertNil(QuickEntryCommand.Callback.none.error)
    }

    func testInvalidErrorCallbackFails() {
        for bad in ["www.apple.com", "", "file:///etc/passwd", "quitenote://show"] {
            XCTAssertEqual(parse("quitenote://show?x-error=\(bad)").failureValue, .invalidCallback("x-error"), bad)
        }
        XCTAssertNil(try? parse("quitenote://show?x-error=file:///etc/passwd").get(), "非法 x-error = 整条命令失败")
    }

    /// 错误码是对外契约：每个 case 都要有，而且固定
    func testEveryErrorHasAStableCode() {
        let samples: [(QuickEntryError, String)] = [
            (.wrongScheme("https"), "wrong_scheme"), (.malformedURL, "malformed_url"), (.missingRoute, "missing_route"),
            (.unknownRoute("delete"), "unknown_route"), (.missingText, "missing_text"),
            (.invalidParameter("url"), "invalid_parameter"), (.missingQuery, "missing_query"),
            (.invalidCallback("x-error"), "invalid_callback"), (.saveFailed, "save_failed"),
        ]
        XCTAssertEqual(Set(samples.map(\.0.code)).count, samples.count, "错误码互不重复")
        for (error, code) in samples {
            XCTAssertEqual(error.code, code)
            XCTAssertFalse(error.localizedMessage.isEmpty, "\(code) 没有说明文字")
            XCTAssertFalse(error.localizedMessage.contains("error("), "\(code) 的说明不能是 enum 的默认描述")
        }
        XCTAssertTrue(QuickEntryError.invalidParameter("url").localizedMessage.contains("url"), "说明里要点名参数")
    }

    /// 两份 Localizable.strings 里都要有每个错误码的说明（`L` 在测试进程里读不到 lproj，所以直接读文件）
    func testErrorMessagesExistInBothLocalizationTables() throws {
        let tables = try LocalizationTables.read()
        let keys: [(String, String)] = [
            ("wrong_scheme", "quickentry.error.wrong_scheme"), ("malformed_url", "quickentry.error.malformed_url"),
            ("missing_route", "quickentry.error.missing_route"), ("unknown_route", "quickentry.error.unknown_route"),
            ("missing_text", "quickentry.error.missing_text"), ("invalid_parameter", "quickentry.error.invalid_parameter"),
            ("missing_query", "quickentry.error.missing_query"), ("invalid_callback", "quickentry.error.invalid_callback"),
            ("save_failed", "quickentry.error.save_failed"),
        ]
        for (code, key) in keys {
            for (language, table) in tables {
                XCTAssertFalse(table[key]?.isEmpty ?? true, "\(language) 缺少 \(key)")
            }
        }
        // 设置页的说明要提到 x-error
        for (language, table) in tables {
            XCTAssertTrue(table["quickentry.examples.note"]?.contains("x-error") ?? true, "\(language) 的说明没提 x-error")
        }
    }

    func testErrorCallbackURLAppendsWithoutQuery() {
        let result = QuickEntryCommand.errorCallbackURL(base: url("myapp://fail"), code: "missing_text", message: "Nothing to save")
        XCTAssertEqual(result.absoluteString, "myapp://fail?errorCode=missing_text&errorMessage=Nothing%20to%20save")
    }

    func testErrorCallbackURLKeepsExistingQueryAndFragment() {
        let result = QuickEntryCommand.errorCallbackURL(base: url("https://example.com/hook?a=1&b=%E4%BD%A0%E5%A5%BD#frag"), code: "save_failed", message: "x")
        XCTAssertEqual(result.absoluteString, "https://example.com/hook?a=1&b=%E4%BD%A0%E5%A5%BD&errorCode=save_failed&errorMessage=x#frag",
                       "原有查询串原样保留（不重新编码），fragment 在最后")
        XCTAssertEqual(result.fragment, "frag")
    }

    func testErrorCallbackURLPercentEncodesTheMessage() {
        let result = QuickEntryCommand.errorCallbackURL(base: url("https://example.com/hook"), code: "save_failed",
                                                       message: "没存上 a&b=c d+e?f#g")
        XCTAssertEqual(result.absoluteString, "https://example.com/hook?errorCode=save_failed&errorMessage=%E6%B2%A1%E5%AD%98%E4%B8%8A%20a%26b%3Dc%20d%2Be%3Ff%23g")
        let items = URLComponents(url: result, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items, [URLQueryItem(name: "errorCode", value: "save_failed"),
                               URLQueryItem(name: "errorMessage", value: "没存上 a&b=c d+e?f#g")], "解码回来一字不差")
    }

    func testErrorCallbackURLReplacesCallerSuppliedParameters() {
        // 调用方自己写的同名参数以我们的为准：旧的全部去掉，新的接在最后
        let result = QuickEntryCommand.errorCallbackURL(base: url("https://example.com/hook?errorCode=old&errorMessage=old%20msg&keep=1"),
                                                       code: "save_failed", message: "new")
        let items = URLComponents(url: result, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items, [URLQueryItem(name: "keep", value: "1"),
                               URLQueryItem(name: "errorCode", value: "save_failed"),
                               URLQueryItem(name: "errorMessage", value: "new")])
        XCTAssertEqual(result.fragment, nil)
        let onlyOld = QuickEntryCommand.errorCallbackURL(base: url("https://example.com/hook?errorCode=old"), code: "a", message: "b")
        XCTAssertEqual(onlyOld.absoluteString, "https://example.com/hook?errorCode=a&errorMessage=b")
    }

    /// 解析失败时的回跳地址：不看路由，但白名单照旧
    func testErrorCallbackExtractorAppliesWhitelist() {
        XCTAssertEqual(QuickEntryCommand.errorCallback(from: url("quitenote://delete?x-error=myapp://fail")), url("myapp://fail"))
        XCTAssertEqual(QuickEntryCommand.errorCallback(from: url("quitenote://?x-error=https%3A%2F%2Fa.b%2Fc%3Fx%3D1")), url("https://a.b/c?x=1"),
                       "和 parse 同一套解码")
        XCTAssertNil(QuickEntryCommand.errorCallback(from: url("quitenote://delete")), "没给参数")
        XCTAssertNil(QuickEntryCommand.errorCallback(from: url("quitenote://delete?x-error=file:///etc/passwd")), "不打开本地文件")
        XCTAssertNil(QuickEntryCommand.errorCallback(from: url("quitenote://delete?x-error=quitenote://show")), "不自己调自己")
        XCTAssertNil(QuickEntryCommand.errorCallback(from: url("quitenote://delete?x-error=www.apple.com")), "没有 scheme")
        XCTAssertNil(QuickEntryCommand.errorCallback(from: url("quitenote://delete?x-error=")), "空串")
        XCTAssertNil(QuickEntryCommand.errorCallback(from: url("https://example.com/?x-error=https://a.b/c")), "不是 quitenote:// 的地址不回")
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

    // MARK: - x-error 回跳（失败只回 x-error）

    private func errorParameters(_ opened: URL) -> (code: String, message: String?) {
        let items = URLComponents(url: opened, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return (items.first { $0.name == "errorCode" }?.value ?? "", items.first { $0.name == "errorMessage" }?.value)
    }

    /// (a) 解析失败 + 合法 x-error：正好打开一次，带 missing_text
    func testParseFailureOpensErrorCallback() {
        XCTAssertEqual(handle("quitenote://save?x-error=https%3A%2F%2Fexample.com%2Fhook%3Fkeep%3D1"), .failed(.missingText))
        XCTAssertEqual(spy.opened.count, 1)
        let opened = spy.opened.first
        XCTAssertEqual(opened?.scheme, "https")
        XCTAssertEqual(opened?.host, "example.com")
        XCTAssertEqual(errorParameters(opened ?? URL(string: "about:invalid")!).code, "missing_text")
        XCTAssertEqual(errorParameters(opened ?? URL(string: "about:invalid")!).message, "缺少要存入的文字或链接", "说明文字随系统语言（测试进程里是兜底中文）")
        XCTAssertTrue(spy.records.isEmpty)
        XCTAssertEqual(spy.panelShows, 0)
    }

    /// (b) addRecord 没落库 + x-error：一次 save_failed，没有 x-success
    func testFailedSaveOpensErrorCallbackWithSaveFailed() {
        spy.saveSucceeds = false
        XCTAssertEqual(handle("quitenote://save?text=a&x-success=https%3A%2F%2Fexample.com%2Fdone&x-error=myapp%3A%2F%2Ffail"), .failed(.saveFailed))
        XCTAssertEqual(spy.opened.count, 1)
        let opened = spy.opened.first ?? URL(string: "about:invalid")!
        XCTAssertEqual(opened.scheme, "myapp", "回的是 x-error")
        XCTAssertEqual(errorParameters(opened).code, "save_failed")
        XCTAssertFalse(spy.opened.contains { $0.host == "example.com" }, "没存上不得回 x-success")
        XCTAssertEqual(spy.hints.count, 1, "用户可见的提示照旧")
        XCTAssertTrue(spy.logs.contains { $0.hasPrefix("error:") && $0.contains("写入失败") })
    }

    /// (c) 被开关拒绝：只回 x-cancel，不叠 x-error
    func testRefusedWriteOnlyCancelsEvenWithErrorCallback() {
        spy.writesEnabled = false
        XCTAssertEqual(handle("quitenote://save?text=a&x-error=myapp%3A%2F%2Ffail&x-cancel=shortcuts%3A%2F%2Fback"), .refusedWritesDisabled)
        XCTAssertEqual(spy.opened, [URL(string: "shortcuts://back")!])
    }

    /// (d) 解析失败但没给 x-error：什么都不打开
    func testParseFailureWithoutErrorCallbackOpensNothing() {
        XCTAssertEqual(handle("quitenote://save?x-success=https%3A%2F%2Fexample.com%2Fdone"), .failed(.missingText))
        XCTAssertEqual(handle("quitenote://delete?id=1"), .failed(.unknownRoute("delete")))
        XCTAssertTrue(spy.opened.isEmpty)
    }

    /// (e) x-error 自己就不合法：什么都不打开
    func testInvalidErrorCallbackOpensNothing() {
        XCTAssertEqual(handle("quitenote://save?x-error=file%3A%2F%2F%2Fetc%2Fpasswd"), .failed(.invalidCallback("x-error")))
        XCTAssertEqual(handle("quitenote://save?x-error=www.apple.com"), .failed(.invalidCallback("x-error")))
        XCTAssertEqual(handle("quitenote://save?x-error=quitenote%3A%2F%2Fshow"), .failed(.invalidCallback("x-error")))
        XCTAssertTrue(spy.opened.isEmpty, "回跳地址自己不合法时不帮调用方打开任何地址")
    }

    /// x-success 坏了但 x-error 是好的：回跳地址不合法 = 输入非法，x-error 也不回
    func testInvalidSuccessCallbackDoesNotOpenErrorCallback() {
        XCTAssertEqual(handle("quitenote://save?x-success=www.apple.com&x-error=myapp%3A%2F%2Ffail"), .failed(.invalidCallback("x-success")))
        XCTAssertTrue(spy.opened.isEmpty)
    }

    /// (f) 成功 + 三个回跳：只回 x-success
    func testSuccessWithAllCallbacksOnlyOpensSuccess() {
        XCTAssertEqual(handle("quitenote://save?text=a&x-success=https%3A%2F%2Fexample.com%2Fdone&x-cancel=shortcuts%3A%2F%2Fback&x-error=myapp%3A%2F%2Ffail"),
                       .saved(wasTruncated: false))
        XCTAssertEqual(spy.opened, [URL(string: "https://example.com/done")!])
    }

    /// (g) 未知路由 + 合法 x-error：unknown_route
    func testUnknownRouteOpensErrorCallbackWithUnknownRoute() {
        XCTAssertEqual(handle("quitenote://delete?id=1&x-error=myapp%3A%2F%2Ffail%3Fa%3D1"), .failed(.unknownRoute("delete")))
        XCTAssertEqual(spy.opened.count, 1)
        let opened = spy.opened.first ?? URL(string: "about:invalid")!
        XCTAssertEqual(errorParameters(opened).code, "unknown_route")
        XCTAssertTrue(opened.absoluteString.hasPrefix("myapp://fail?a=1&"), "原有的查询串保留，实际 \(opened.absoluteString)")

        // 其余几种解析失败也各回各的错误码
        for (raw, code) in [("quitenote://?x-error=myapp%3A%2F%2Ffail", "missing_route"),
                            ("quitenote://search?x-error=myapp%3A%2F%2Ffail", "missing_query"),
                            ("quitenote://save?url=javascript%3Aalert(1)&x-error=myapp%3A%2F%2Ffail", "invalid_parameter")] {
            spy.opened = []
            XCTAssertEqual(errorParameters(handleAndOpen(raw)).code, code, raw)
        }
    }

    private func handleAndOpen(_ raw: String) -> URL {
        _ = handle(raw)
        XCTAssertEqual(spy.opened.count, 1, raw)
        return spy.opened.first ?? URL(string: "about:invalid")!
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
