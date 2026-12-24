import Foundation

/// 快捷入口的统一收件口（纯值类型 + 纯函数，不碰 AppKit）。
///
/// 三个原生入口（URL scheme / 快捷指令 / 服务菜单）只是插头不同，后面都交给同一个
/// `QuickEntryCommand`；执行在 `QuickEntryService`。设计稿：
/// `docs/plans/2026-12-05-quick-entry-and-plugin-editions-design.md` 4.1 / 4.2。
///
/// ## URL 契约（`quitenote://`；改动会让调用方悄悄失效——解析单测 + 冒烟是卡点）
/// | 路由 | 动作 |
/// |---|---|
/// | `save?text=…&title=…&url=…` | 存入闪记；纯链接（只给 `url`）存成链接类型 |
/// | `screenshot` | 开始截图 |
/// | `search?q=…` | 打开主面板并搜索 |
/// | `show` | 显示主面板 |
/// | `history` | 打开剪贴板历史面板 |
///
/// 任何路由都可以带 `x-success` / `x-cancel` / `x-error` 回跳地址（x-callback-url 约定），只允许
/// `http(s)` 和自定义 scheme：`file:` 和 `quitenote://` 自己不收。失败时只回 `x-error`
///（带 `errorCode` / `errorMessage`），错误码见 `QuickEntryError.code`。
///
/// 只有「往里加」，没有删除 / 覆盖 / 导出——任何 App 和网页都能触发这个 scheme（浏览器会先问），
/// 滥用面压到最小：文本有上限、同内容按 hash 去重、设置里有开关。
enum QuickEntryCommand: Equatable {
    /// 存入闪记
    case save(Save)
    /// 开始截图
    case screenshot(callback: Callback)
    /// 打开主面板并搜索
    case search(query: String, callback: Callback)
    /// 显示主面板
    case show(callback: Callback)
    /// 打开剪贴板历史面板
    case history(callback: Callback)
    /// 对一块固定矩形做滚动截图（#258）。**只在开发变体里认这个路由**：
    /// 它不需要用户框选就能持续截屏，滥用面比 screenshot 大，不进正式版
    case scrollCapture(rect: ScrollCaptureRect, callback: Callback)
    /// 对一块矩形录屏 / 停止录屏。**只在开发变体里认**：给「录下来给我看」的验证用——
    /// 云机上只有本 App 有录屏权限（ffmpeg / screencapture 是裸二进制，TCC 不认）
    case devRecord(rect: ScrollCaptureRect, includeSelf: Bool, callback: Callback)
    case devRecordStop(callback: Callback)
    /// 结束当前的滚动截图会话（和按 Esc 一样）。**只在开发变体里认**：验「起流途中取消」时，
    /// 两条 URL 之间只隔几十毫秒，云机上合成按键的时序做不到这么准。
    /// `label`（可选）：开了诊断目录（devScrollFrameDumpDir）时，成品用这个名字存盘
    case devScrollStop(label: String?, callback: Callback)

    /// URL scheme 名（与 build-app.sh 写进 Info.plist 的 CFBundleURLSchemes 一致，
    /// 产物校验 tools/validate_bundle_info_plist.py 盯着这一处）
    static let scheme = "quitenote"
    /// `text` 参数的字符上限，超出截断并提示
    static let maxTextLength = 100_000
    /// 搜索词上限：主面板搜索只搜内存里的记录，超长词没有意义
    static let maxQueryLength = 200
    /// 来源标记（写进记录的来源 App 一栏）。URL scheme 入口的；快捷指令 / 服务菜单见 `Source`
    static let sourceMarker = Source.urlScheme.marker

    /// 外部入口是哪一个。三个入口只是插头不同，后面是同一个收件口——区别只剩来源标记和日志里的叫法
    enum Source: String, CaseIterable {
        /// `quitenote://…`
        case urlScheme
        /// 「快捷指令」App 里的 Quite Note 动作（App Intents）
        case shortcuts
        /// 系统服务菜单「存入 Quite Note」
        case services

        /// 写进记录「来源 App」一栏的标记
        var marker: String {
            switch self {
            case .urlScheme: return "快捷入口：URL scheme"
            case .shortcuts: return "快捷入口：快捷指令"
            case .services: return "快捷入口：服务菜单"
            }
        }

        /// 日志里的叫法（冒烟断言 `URL scheme 写入记录` 这一行，别改）
        var logName: String {
            switch self {
            case .urlScheme: return "URL scheme"
            case .shortcuts: return "快捷指令"
            case .services: return "服务菜单"
            }
        }
    }
    /// 外部入口只能「往里加」的动作清单（未知路由对照它）
    static let allRoutes = ["save", "screenshot", "search", "show", "history"]
    /// 只在开发变体（com.quitenote.app.dev）里认的路由，不进 allRoutes
    static let devRoutes = ["scrollcapture", "dev-record", "dev-record-stop", "dev-scroll-stop"]

    /// 给外部调用方看的 URL 例子（设置页「快捷入口」里可复制）。`label` 是本地化 key（`quickentry.example.*`）
    static let examples: [(label: String, url: String)] = [
        ("quickentry.example.save.text", "quitenote://save?text=记下这段话"),
        ("quickentry.example.save.link", "quitenote://save?url=https%3A%2F%2Fexample.com%2Farticle"),
        ("quickentry.example.screenshot", "quitenote://screenshot"),
        ("quickentry.example.search", "quitenote://search?q=关键词"),
    ]
}

// MARK: - 值类型

extension QuickEntryCommand {

    /// `scrollcapture` 的矩形：屏幕局部坐标（左上原点、points）。四个参数都要有，
    /// 且不小于 `ScrollCaptureLimits.minimumSelectionPoints` 见方（和控制器同一个下限）
    struct ScrollCaptureRect: Equatable {
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat

        init?(x: String?, y: String?, w: String?, h: String?) {
            guard let x, let y, let w, let h,
                  let dx = Double(x), let dy = Double(y), let dw = Double(w), let dh = Double(h),
                  dx.isFinite, dy.isFinite, dw.isFinite, dh.isFinite,
                  dw >= Double(ScrollCaptureLimits.minimumSelectionPoints),
                  dh >= Double(ScrollCaptureLimits.minimumSelectionPoints) else { return nil }
            self.x = CGFloat(dx); self.y = CGFloat(dy); self.width = CGFloat(dw); self.height = CGFloat(dh)
        }

        var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    /// `save` 的载荷。`title` / `url` 可省；文本超限时已截断，`wasTruncated` 告诉执行方给提示。
    struct Save: Equatable {
        let text: String?
        let title: String?
        let url: String?
        let wasTruncated: Bool
        let callback: Callback
    }

    /// x-callback-url 的回跳地址。成功 → `success`，被拒（开关关着）→ `cancel`，
    /// 解析失败 / 没存上 → `error`（错误码和一句话说明，见 `errorCallbackURL`）。
    struct Callback: Equatable {
        let success: URL?
        let cancel: URL?
        let error: URL?

        static let none = Callback(success: nil, cancel: nil, error: nil)
    }
}

// MARK: - 错误

enum QuickEntryError: Error, Equatable {
    /// 不是 `quitenote://`（带实际 scheme）
    case wrongScheme(String)
    /// URL 坏到读不出 scheme 或查询串
    case malformedURL
    /// 缺路由（只有 `quitenote://`）
    case missingRoute
    /// 未知路由（带路由名）
    case unknownRoute(String)
    /// `save` 既没给 `text` 也没给 `url`，或 `text` 是空白且没给 `url`
    case missingText
    /// 参数内容非法（带参数名：`url` 不是 http(s) 链接等）
    case invalidParameter(String)
    /// `search` 没带 `q`，或 `q` 是空白
    case missingQuery
    /// `x-success` / `x-cancel` / `x-error` 的地址不合法（带参数名）
    case invalidCallback(String)
    /// 记录没能写进库（`addRecord` 返回 false）；不是入参的问题，是保存这一步失败了
    case saveFailed

    /// 给外部调用方的错误码（**对外契约，不要改已有取值**；新错误码先在这里登记）。
    /// `x-error` 回跳时带在 `errorCode` 里，`errorMessage` 是 `localizedMessage`。
    ///
    /// | 错误码 | 何时发给 `x-error` |
    /// |---|---|
    /// | `missing_route` | 地址只有 `quitenote://`，没有路由 |
    /// | `unknown_route` | 路由不在清单里（如 `delete`） |
    /// | `missing_text` | `save` 没给 `text` 也没给 `url`，或 `text` 是空白 |
    /// | `invalid_parameter` | 参数内容非法（目前只有 `url` 不是 http(s) 链接） |
    /// | `missing_query` | `search` 没带 `q`，或 `q` 是空白 |
    /// | `save_failed` | 解析通过但记录没能写进库 |
    /// | `wrong_scheme` / `malformed_url` / `invalid_callback` | **不会发给 `x-error`**：地址不是 `quitenote://`、读不出查询串，或回跳地址自己就不合法（没有可信的地址可回）。列在这里只为 `code` 穷尽 |
    var code: String {
        switch self {
        case .missingRoute: return "missing_route"
        case .unknownRoute: return "unknown_route"
        case .missingText: return "missing_text"
        case .invalidParameter: return "invalid_parameter"
        case .missingQuery: return "missing_query"
        case .saveFailed: return "save_failed"
        case .wrongScheme: return "wrong_scheme"
        case .malformedURL: return "malformed_url"
        case .invalidCallback: return "invalid_callback"
        }
    }

    /// 给调用方看的一句话（随系统语言；短、不含用户的正文）
    var localizedMessage: String {
        switch self {
        case .invalidParameter(let name):
            return String(format: L("quickentry.error.invalid_parameter", fallback: "参数不合法：%@"), name)
        default:
            return L("quickentry.error.\(code)", fallback: Self.fallbackMessages[code] ?? code)
        }
    }

    /// `L` 读不到译文时的兜底（中文，和调用处的写法一致）
    private static let fallbackMessages = [
        "missing_route": "缺少路由",
        "unknown_route": "未知路由",
        "missing_text": "缺少要存入的文字或链接",
        "invalid_parameter": "参数不合法：%@",
        "missing_query": "缺少搜索关键词",
        "save_failed": "没能存进 Quite Note，请稍后再试",
        "wrong_scheme": "地址不是 quitenote://",
        "malformed_url": "地址格式不对",
        "invalid_callback": "回跳地址不合法",
    ]
}

// MARK: - 解析（纯函数）

extension QuickEntryCommand {

    /// 把外部进来的 URL 解析成命令。缺参 / 未知路由 / 非法输入一律返回明确错误，不猜。
    static func parse(_ url: URL) -> Result<QuickEntryCommand, QuickEntryError> {
        parse(url, isDevBuild: false)
    }

    /// - Parameter isDevBuild: 开发变体才认 `devRoutes`
    static func parse(_ url: URL, isDevBuild: Bool) -> Result<QuickEntryCommand, QuickEntryError> {
        guard let scheme = url.scheme?.lowercased() else { return .failure(.malformedURL) }
        guard scheme == Self.scheme else { return .failure(.wrongScheme(scheme)) }

        // 不按 RFC 3986 严格解析：`quitenote://save?text=a|b` 这类调用方没转义的竖线会让
        // URLComponents 整条判坏。先走 URLComponents，坏了再按 `&` / `=` 手动切分、
        // 逐段解码——让「存一段文本」不至于因为一个字符整条失败
        let host: String?
        let path: String
        let query: QuickEntryQuery
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            host = components.host
            path = components.path
            query = QuickEntryQuery(items: components.queryItems ?? [])
        } else {
            host = url.host
            path = url.path
            query = QuickEntryQuery(rawQuery: url.queryPart)
        }

        // `quitenote://save` 的路由在 host；`quitenote:///save` / `quitenote:save` 的在 path
        //（路径写法的 host 是空串而不是 nil，不能只用 `??` 兜底）
        let hostRoute = host ?? ""
        let route = (hostRoute.isEmpty
                     ? path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                     : hostRoute).lowercased()
        guard !route.isEmpty else { return .failure(.missingRoute) }
        let known = Self.allRoutes.contains(route) || (isDevBuild && Self.devRoutes.contains(route))
        guard known else { return .failure(.unknownRoute(route)) }

        let callback: Callback
        switch parseCallback(from: query) {
        case .success(let value): callback = value
        case .failure(let error): return .failure(error)
        }

        switch route {
        case "save":
            let rawText = query.first("text")
            let link = query.first("url")

            if (rawText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty, (link ?? "").isEmpty {
                return .failure(.missingText)
            }
            if let link, !isWebLink(link) {
                return .failure(.invalidParameter("url"))
            }
            // 文本上限：超出截断，`wasTruncated` 让执行方给提示
            var text: String? = rawText
            var wasTruncated = false
            if let rawText, rawText.count > maxTextLength {
                text = String(rawText.prefix(maxTextLength))
                wasTruncated = true
            }
            return .success(.save(Save(text: text, title: query.first("title"), url: link,
                                       wasTruncated: wasTruncated, callback: callback)))

        case "screenshot":
            return .success(.screenshot(callback: callback))

        case "search":
            guard let q = query.first("q")?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty else {
                return .failure(.missingQuery)
            }
            return .success(.search(query: String(q.prefix(maxQueryLength)), callback: callback))

        case "show":
            return .success(.show(callback: callback))

        case "history":
            return .success(.history(callback: callback))

        case "scrollcapture":
            guard let rect = ScrollCaptureRect(x: query.first("x"), y: query.first("y"),
                                                w: query.first("w"), h: query.first("h")) else {
                return .failure(.invalidParameter("rect"))
            }
            return .success(.scrollCapture(rect: rect, callback: callback))

        case "dev-record":
            guard let rect = ScrollCaptureRect(x: query.first("x"), y: query.first("y"),
                                                w: query.first("w"), h: query.first("h")) else {
                return .failure(.invalidParameter("rect"))
            }
            // self=1：把本应用自己的界面也录进去（录 App 自己的 UI 时用）
            let includeSelf = query.first("self") == "1"
            return .success(.devRecord(rect: rect, includeSelf: includeSelf, callback: callback))

        case "dev-record-stop":
            return .success(.devRecordStop(callback: callback))

        case "dev-scroll-stop":
            // 名字只认字母数字、短横线、下划线（它会成为文件名的一部分），别的字符一律当没给
            let raw = query.first("label") ?? ""
            let label = (raw.count <= 32 && raw.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) ? raw : nil
            return .success(.devScrollStop(label: (label?.isEmpty ?? true) ? nil : label, callback: callback))

        default:
            // allRoutes 已经挡掉未知路由，这里只是让 switch 穷尽
            return .failure(.unknownRoute(route))
        }
    }

    /// 快捷指令「存入闪记」的参数 → 命令。和 URL 走同一条解析：上限、`url` 只收 http(s)、缺参报错都一致
    static func shortcutsSave(text: String, title: String?, url: String?) -> Result<QuickEntryCommand, QuickEntryError> {
        // 空文本按「没给」处理：只给了链接时，记录内容就是链接本身（和 quitenote://save?url=… 一样）
        var items: [URLQueryItem] = []
        if !text.isEmpty { items.append(URLQueryItem(name: "text", value: text)) }
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { items.append(.init(name: "title", value: title)) }
        if let url, !url.isEmpty { items.append(.init(name: "url", value: url)) }
        return makeURL(route: "save", items: items)
    }

    /// 快捷指令「搜索闪记」的参数 → 命令
    static func shortcutsSearch(query: String) -> Result<QuickEntryCommand, QuickEntryError> {
        makeURL(route: "search", items: [URLQueryItem(name: "q", value: query)])
    }

    /// 服务菜单交来的选中文字 → 命令。只有纯文本一种载荷
    static func servicesSave(text: String) -> Result<QuickEntryCommand, QuickEntryError> {
        makeURL(route: "save", items: [URLQueryItem(name: "text", value: text)])
    }

    /// 把入口参数拼成 `quitenote://` 地址再解析——三个入口共用一份契约，不在别处再写一遍上限和校验
    private static func makeURL(route: String, items: [URLQueryItem]) -> Result<QuickEntryCommand, QuickEntryError> {
        var components = URLComponents()
        components.scheme = scheme
        components.host = route
        components.queryItems = items
        guard let url = components.url else { return .failure(.malformedURL) }
        return parse(url)
    }

    /// 解析任意字符串（`onOpenURL` 之外的地方也能用，比如快捷指令的「打开 URL」兜底）
    static func parse(_ raw: String) -> Result<QuickEntryCommand, QuickEntryError> {
        guard let url = URL(string: raw) else { return .failure(.malformedURL) }
        return parse(url)
    }

    static let errorCallbackParameter = "x-error"
    /// `x-error` 回跳时带的两个参数名
    static let errorCodeParameter = "errorCode"
    static let errorMessageParameter = "errorMessage"

    /// `x-success` / `x-cancel` / `x-error` → 回跳地址。三个都没给就是 `.none`；给了就必须合法。
    static func parseCallback(from query: QuickEntryQuery) -> Result<Callback, QuickEntryError> {
        var success: URL?
        var cancel: URL?
        var error: URL?
        for name in ["x-success", "x-cancel", errorCallbackParameter] {
            guard let raw = query.first(name) else { continue }
            guard let parsed = validCallbackURL(raw) else {
                return .failure(.invalidCallback(name))
            }
            if name == "x-success" { success = parsed } else if name == "x-cancel" { cancel = parsed } else { error = parsed }
        }
        return .success(Callback(success: success, cancel: cancel, error: error))
    }

    /// 解析失败时用：不看路由，直接从原始地址的查询串里取 `x-error`（`parse` 先校验路由再读回跳地址，
    /// 路由不合法就拿不到已校验的 `Callback`）。白名单和 `x-success` 同一条（`validCallbackURL`）；
    /// 不是 `quitenote://` 的地址一律 nil——别帮别的 scheme 的地址回跳。
    static func errorCallback(from url: URL) -> URL? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let query: QuickEntryQuery
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            query = QuickEntryQuery(items: components.queryItems ?? [])
        } else {
            query = QuickEntryQuery(rawQuery: url.queryPart)
        }
        guard let raw = query.first(errorCallbackParameter) else { return nil }
        return validCallbackURL(raw)
    }

    /// 给调用方的 `x-error` 地址加上 `errorCode` / `errorMessage`（百分号编码）。
    /// 原有的查询串和 fragment 原样保留（按字符串拼，不重新编码调用方写好的部分）：
    /// 没有查询串用 `?` 接上，有就用 `&`。调用方自己已经写了 `errorCode` / `errorMessage` 时
    /// **以我们的为准**——先去掉同名的旧参数再追加。
    static func errorCallbackURL(base: URL, code: String, message: String) -> URL {
        let absolute = base.absoluteString
        let hash = absolute.firstIndex(of: "#")
        let head = String(absolute[..<(hash ?? absolute.endIndex)])
        let tail = hash.map { String(absolute[$0...]) } ?? ""

        let kept: [String]
        var prefix: Substring
        if let mark = head.firstIndex(of: "?") {
            prefix = head[...mark]
            kept = head[head.index(after: mark)...]
                .split(separator: "&", omittingEmptySubsequences: true)
                .filter { !isErrorParameter($0) }
                .map(String.init)
        } else {
            prefix = head[...]
            kept = []
        }

        let items = "\(errorCodeParameter)=\(queryEncode(code))&\(errorMessageParameter)=\(queryEncode(message))"
        let result: String
        if kept.isEmpty {
            result = prefix.hasSuffix("?") ? "\(prefix)\(items)\(tail)" : "\(prefix)?\(items)\(tail)"
        } else {
            result = "\(prefix)\(kept.joined(separator: "&"))&\(items)\(tail)"
        }
        return URL(string: result) ?? base
    }

    /// 查询串里的一段是不是 `errorCode=` / `errorMessage=`（只认全等，`errorCodeX=` 不算）
    private static func isErrorParameter(_ piece: Substring) -> Bool {
        let name = piece.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return name == errorCodeParameter || name == errorMessageParameter
    }

    /// 查询参数的值：除 URL 查询串允许的字符外，再把 `& = + # ?` 编掉（`+` 不然会被有的服务端当成空格；
    /// `?` 在查询串里本可不编，编掉是为了让调用方按字符串查参数时不产生歧义）
    private static func queryEncode(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#?")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// 回跳地址白名单：`http` / `https` 或自定义 scheme。不收 `file:`（不给外部调用方打开本地文件）
    /// 和 `quitenote://`（自己调自己会绕环）。
    static func validCallbackURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              isValidScheme(scheme),
              scheme != "file",
              scheme != Self.scheme else {
            return nil
        }
        return url
    }

    /// RFC 3986 的 scheme：字母开头，后面是字母 / 数字 / `+` `-` `.`（入参须已小写）
    static func isValidScheme(_ scheme: String) -> Bool {
        let head = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz")
        let body = head.union(CharacterSet(charactersIn: "0123456789+.-"))
        let scalars = Array(scheme.unicodeScalars)
        guard let first = scalars.first, head.contains(first) else { return false }
        return scalars.dropFirst().allSatisfy(body.contains)
    }

    /// `url` 参数只收 http(s)：它是记录的来源链接，其它 scheme 没有可点的意义
    static func isWebLink(_ raw: String) -> Bool {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}

// MARK: - 查询参数

/// 查询参数的只读视图：同名参数取第一个。
struct QuickEntryQuery: Equatable {
    private let values: [String: String]

    init(items: [URLQueryItem]) {
        self.init(pairs: items.map { ($0.name, $0.value ?? "") })
    }

    /// 宽松解析：`a=1&b=2`，每段按第一个 `=` 切开，再各自百分号解码（解不动的保留原文）
    init(rawQuery: String) {
        self.init(pairs: rawQuery
            .split(separator: "&", omittingEmptySubsequences: true)
            .map { part -> (String, String) in
                let piece = String(part)
                guard let eq = piece.firstIndex(of: "=") else { return (piece, "") }
                let rawName = String(piece[..<eq])
                let rawValue = String(piece[piece.index(after: eq)...])
                return (rawName.removingPercentEncoding ?? rawName, rawValue.removingPercentEncoding ?? rawValue)
            })
    }

    private init(pairs: [(String, String)]) {
        var seen = Set<String>()
        var collected: [String: String] = [:]
        for (name, value) in pairs where seen.insert(name).inserted {
            collected[name] = value
        }
        values = collected
    }

    /// 第一个同名参数的值（没有 → nil；`?text=` → 空串）
    func first(_ name: String) -> String? { values[name] }
}

private extension URL {
    /// 问号后面的部分（没有问号 → 空串）
    var queryPart: String {
        guard let start = absoluteString.firstIndex(of: "?") else { return "" }
        return String(absoluteString[absoluteString.index(after: start)...])
    }
}
