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
/// 任何路由都可以带 `x-success` / `x-cancel` 回跳地址（x-callback-url 约定），只允许
/// `http(s)` 和自定义 scheme：`file:` 和 `quitenote://` 自己不收。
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
    /// `save` 的载荷。`title` / `url` 可省；文本超限时已截断，`wasTruncated` 告诉执行方给提示。
    struct Save: Equatable {
        let text: String?
        let title: String?
        let url: String?
        let wasTruncated: Bool
        let callback: Callback
    }

    /// x-callback-url 的回跳地址。成功 → `success`，被拒（开关关着）→ `cancel`。
    struct Callback: Equatable {
        let success: URL?
        let cancel: URL?

        static let none = Callback(success: nil, cancel: nil)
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
    /// `x-success` / `x-cancel` 的地址不合法（带参数名）
    case invalidCallback(String)
}

// MARK: - 解析（纯函数）

extension QuickEntryCommand {

    /// 把外部进来的 URL 解析成命令。缺参 / 未知路由 / 非法输入一律返回明确错误，不猜。
    static func parse(_ url: URL) -> Result<QuickEntryCommand, QuickEntryError> {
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
        guard Self.allRoutes.contains(route) else { return .failure(.unknownRoute(route)) }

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

    /// `x-success` / `x-cancel` → 回跳地址。两个都没给就是 `.none`；给了就必须合法。
    static func parseCallback(from query: QuickEntryQuery) -> Result<Callback, QuickEntryError> {
        var success: URL?
        var cancel: URL?
        for name in ["x-success", "x-cancel"] {
            guard let raw = query.first(name) else { continue }
            guard let parsed = validCallbackURL(raw) else {
                return .failure(.invalidCallback(name))
            }
            if name == "x-success" { success = parsed } else { cancel = parsed }
        }
        return .success(Callback(success: success, cancel: cancel))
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
