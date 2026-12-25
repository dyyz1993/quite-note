import Foundation

/// 执行快捷入口命令。三个入口（URL scheme / 快捷指令 / 服务菜单）只是插头不同，后面都是这里。
///
/// 输入是纯值类型 `QuickEntryCommand`（解析在那边），这里只负责「照着命令去调现有能力」：
/// 存记录走 `RecordStore.addRecord`（hash 去重是现成的），截图 / 面板走现有的入口。
/// 所有对外部世界的触点都收在 `Environment` 的闭包里——单测塞一份记录用的假环境即可，
/// 不碰窗口、不碰剪贴板、不碰 NSWorkspace。
///
/// 只有「往里加」：没有删除 / 覆盖 / 导出。`save` 受设置开关 `allowExternalURLEntry` 管
/// （默认开；服务菜单是用户亲手选的菜单项，不受它管）；`screenshot` / `search` / `show` / `history` 不写数据，不受开关管。
final class QuickEntryService {

    /// 执行命令要碰的外部能力（全部可替换，便于单测）
    struct Environment {
        /// 存一条记录；返回是否落了库（新建或 hash 命中已有记录都算，保存失败为 false）
        var addRecord: (String, String, String?, String?, RecordType) -> Bool
        /// 开始截图
        var startScreenshot: () -> Void
        /// 对固定矩形开始滚动截图（开发变体才有；正式版里这个环境闭包是空的）
        var startScrollCapture: (CGRect) -> Void = { _ in }
        /// 对固定矩形录屏 / 停止（开发变体才有）
        var startDevRecording: (CGRect, Bool) -> Void = { _, _ in }
        var stopDevRecording: () -> Void = {}
        /// 结束当前的滚动截图会话（开发变体才有）。参数 = 成品存盘用的名字，nil 用默认的
        var stopDevScrollCapture: (String?) -> Void = { _ in }
        /// 显示主面板并展开（浮球 → 面板）
        var showPanel: () -> Void
        /// 打开主面板并搜索
        var search: (String) -> Void
        /// 打开剪贴板历史面板
        var showHistory: () -> Void
        /// 打开回跳地址
        var openURL: (URL) -> Void
        /// 轻提示
        var hint: (String) -> Void
        /// 「允许其它 App 通过 URL scheme 写入」开关当前值
        var writesEnabled: () -> Bool
        /// 诊断日志（level: "info" / "warning" / "error"）
        var log: (String, String) -> Void
    }

    /// 一次收件的结果（给单测和调用方看，不进 UI）
    enum Outcome: Equatable {
        /// URL 解析失败
        case failed(QuickEntryError)
        /// 开关关着，写入被拒
        case refusedWritesDisabled
        case saved(wasTruncated: Bool)
        case screenshot
        case scrollCapture
        case devRecord
        case devRecordStop
        case devScrollStop
        case searched(String)
        case shown
        case history
    }

    private let environment: Environment

    init(environment: Environment) {
        self.environment = environment
    }

    // MARK: - 收件

    @discardableResult
    func handle(_ url: URL, source: QuickEntryCommand.Source = .urlScheme) -> Outcome {
        let command: QuickEntryCommand
        switch QuickEntryCommand.parse(url, isDevBuild: Bundle.main.bundleIdentifier == "com.quitenote.app.dev") {
        case .success(let parsed): command = parsed
        case .failure(let error):
            environment.log("warning", "\(source.logName) 解析失败 \(error)：\(redact(url))")
            // 解析失败只回 x-error（调用方自己给的、过了白名单的地址），不回 x-success / x-cancel。
            // 回跳地址自己就不合法（invalidCallback）时什么都不打开：非法输入不该帮调用方去打开任何地址
            var callbackIsInvalid = false
            if case .invalidCallback = error { callbackIsInvalid = true }
            if !callbackIsInvalid, let target = QuickEntryCommand.errorCallback(from: url) {
                openError(target, error)
            }
            return .failed(error)
        }

        return perform(command, source: source)
    }

    /// 解析结果 → 执行（解析失败只记日志；要给用户看到错误的是 `perform` 之前的事，由入口自己判断）
    @discardableResult
    func perform(_ result: Result<QuickEntryCommand, QuickEntryError>, source: QuickEntryCommand.Source) -> Outcome {
        switch result {
        case .success(let command): return perform(command, source: source)
        case .failure(let error):
            environment.log("warning", "\(source.logName) 入参不合法 \(error)")
            return .failed(error)
        }
    }

    /// 执行一条命令：三个入口的公共路段
    @discardableResult
    func perform(_ command: QuickEntryCommand, source: QuickEntryCommand.Source) -> Outcome {
        switch command {
        case .save(let save):
            return performSave(save, source: source)
        case .screenshot(let callback):
            environment.startScreenshot()
            environment.log("info", "\(source.logName) 触发截图")
            finish(callback)
            return .screenshot
        case .scrollCapture(let rect, let callback):
            environment.startScrollCapture(rect.cgRect)
            environment.log("info", "\(source.logName) 触发滚动截图 \(Int(rect.width))×\(Int(rect.height))")
            finish(callback)
            return .scrollCapture
        case .devRecord(let rect, let includeSelf, let callback):
            environment.startDevRecording(rect.cgRect, includeSelf)
            environment.log("info", "\(source.logName) 开始录屏 \(Int(rect.width))×\(Int(rect.height))\(includeSelf ? "（含本应用界面）" : "")")
            finish(callback)
            return .devRecord
        case .devRecordStop(let callback):
            environment.stopDevRecording()
            environment.log("info", "\(source.logName) 停止录屏")
            finish(callback)
            return .devRecordStop
        case .devScrollStop(let label, let callback):
            environment.stopDevScrollCapture(label)
            environment.log("info", "\(source.logName) 结束滚动截图")
            finish(callback)
            return .devScrollStop
        case .search(let query, let callback):
            environment.search(query)
            environment.log("info", "\(source.logName) 搜索「\(query)」")
            finish(callback)
            return .searched(query)
        case .show(let callback):
            environment.showPanel()
            environment.log("info", "\(source.logName) 显示主面板")
            finish(callback)
            return .shown
        case .history(let callback):
            environment.showHistory()
            environment.log("info", "\(source.logName) 打开剪贴板历史")
            finish(callback)
            return .history
        }
    }

    private func performSave(_ save: QuickEntryCommand.Save, source: QuickEntryCommand.Source) -> Outcome {
        // 服务菜单是用户亲手选的菜单项，不受「允许其它 App 写入」开关管
        guard source == .services || environment.writesEnabled() else {
            environment.log("warning", "\(source.logName) 写入被拒：设置里的「允许其它 App 通过 URL scheme 写入」关着")
            environment.hint(L("quickentry.refused.hint", fallback: "已忽略其它 App 的写入：可在「设置 → 快捷入口」里重新开启"))
            // 被用户拒绝 → 回 x-cancel，调用方（快捷指令）能回到原处
            if let cancel = save.callback.cancel { environment.openURL(cancel) }
            return .refusedWritesDisabled
        }

        let input = Self.recordInput(for: save, source: source)
        let saved = environment.addRecord(input.content, input.hash, input.sourceApp, input.sourceUrl, input.type)
        if !saved {
            // 没存上就不能报成功：不亮面板、不回 x-success，给用户一句看得见的提示
            environment.log("error", "\(source.logName) 写入失败：记录没能保存")
            environment.hint(L("quickentry.savefailed.hint", fallback: "没能存进 Quite Note，请稍后再试"))
            // 调用方在等回跳：把 save_failed 送到 x-error，不用靠超时才知道失败
            if let target = save.callback.error { openError(target, .saveFailed) }
            return .failed(.saveFailed)
        }
        environment.log("info", "\(source.logName) 写入记录（\(input.type.rawValue)，\(input.content.count) 字符\(save.wasTruncated ? "，已截断" : "")）")
        // 调用方多半在别的 App 里：把主面板亮出来，让用户看得见刚存的那条
        environment.showPanel()
        if save.wasTruncated {
            environment.hint(String(
                format: L("quickentry.truncated.hint", fallback: "内容超过 %ld 字符上限，只存了前 %ld 字"),
                QuickEntryCommand.maxTextLength, QuickEntryCommand.maxTextLength))
        }
        if let success = save.callback.success { environment.openURL(success) }
        return .saved(wasTruncated: save.wasTruncated)
    }

    /// 失败回跳：`x-error` 地址 + `errorCode` / `errorMessage`（说明文字随系统语言，不含正文）
    private func openError(_ base: URL, _ error: QuickEntryError) {
        environment.openURL(QuickEntryCommand.errorCallbackURL(base: base, code: error.code, message: error.localizedMessage))
    }

    private func finish(_ callback: QuickEntryCommand.Callback) {
        if let success = callback.success { environment.openURL(success) }
    }

    /// 日志里不带正文：URL 的 text 参数可能是一大段用户的私有内容
    private func redact(_ url: URL) -> String {
        return "quitenote://\(url.host ?? url.path)"
    }

    // MARK: - 收件口 → addRecord 的参数映射（纯函数）

    struct RecordInput: Equatable {
        let content: String
        let hash: String
        let sourceApp: String?
        let sourceUrl: String?
        let type: RecordType
    }

    /// `save` 的载荷 → `RecordStore.addRecord` 的参数：
    /// - 只给 `url`（或 `text` 是空白）：内容就是链接本身，存成链接类型；
    /// - 给了 `text`：标题（有则）+ 正文；正文本身是纯链接（无空白、带 scheme）也存成链接类型；
    /// - `url` 同时是这条记录的来源链接；
    /// - 来源 App 一栏写这个入口的来源标记（`QuickEntryCommand.Source.marker`）；hash 与剪贴板采集同口径（`ClipboardService.sha1`），
    ///   所以同一内容从剪贴板和 URL 各进来一次，只会有一条记录。
    static func recordInput(for save: QuickEntryCommand.Save, source: QuickEntryCommand.Source = .urlScheme) -> RecordInput {
        let marker = source.marker
        let title = save.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let text = save.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if text.isEmpty, let link = save.url {
            return RecordInput(content: link, hash: ClipboardService.sha1(link),
                               sourceApp: marker, sourceUrl: link, type: .url)
        }

        var parts: [String] = []
        if !title.isEmpty { parts.append(title) }
        parts.append(save.text ?? "")
        let content = parts.joined(separator: "\n\n")
        let isLink = isPureLink(text)
        return RecordInput(content: content,
                           hash: ClipboardService.sha1(content),
                           sourceApp: marker,
                           sourceUrl: isLink ? text : save.url,
                           type: isLink ? .url : .text)
    }

    /// 整段正文就是一条链接：没有空白，且带合法 scheme（http(s)、mailto:、自定义 scheme 都算）
    static func isPureLink(_ text: String) -> Bool {
        guard !text.isEmpty,
              text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              QuickEntryCommand.isValidScheme(scheme) else {
            return false
        }
        return true
    }
}
