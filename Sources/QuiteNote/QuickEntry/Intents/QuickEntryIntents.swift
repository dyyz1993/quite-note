import AppIntents

// 「快捷指令」App 里的 Quite Note 动作（App Intents）。两个版本都带：App Intents 在沙盒里可用，
// 不涉及下载代码（审核指南 2.4.5(iv)）。
//
// 这里的动作只做两件事：把快捷指令给的参数交给 `QuickEntryRelay`（后面就是 URL scheme 用的同一个
// `QuickEntryService`），把结果翻成快捷指令里看得懂的一句话。保存、去重、长度上限都不在这里。
//
// 快捷指令能发现这些动作，靠的是包里的 `Contents/Resources/Metadata.appintents/`——SwiftPM 不会
// 自动产出，`build-app.sh` 构建后跑 `xcrun appintentsmetadataprocessor` 生成（tools/build_app_intents_metadata.sh），
// 产物校验 `tools/validate_bundle_info_plist.py` 盯着它在不在、动作列表空不空。

/// 动作失败时给快捷指令看的错误（`errorDescription` 会显示在快捷指令的报错里）
struct QuickEntryIntentError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 存入闪记
struct SaveToQuiteNote: AppIntent {
    static var title: LocalizedStringResource = "存入闪记"
    static var description = IntentDescription("把一段文字或一条链接存进 Quite Note")

    /// 要存的内容
    @Parameter(title: "内容") var text: String
    /// 可选的标题，显示在正文上方
    @Parameter(title: "标题") var title: String?
    /// 可选的来源链接
    @Parameter(title: "链接") var url: URL?

    /// 不抢前台：存完由收件口把主面板亮出来（和 URL scheme 一样）
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = QuickEntryCommand.shortcutsSave(text: text, title: title, url: url?.absoluteString)
        let outcome = try await QuickEntryIntentRunner.run(result, source: .shortcuts)
        return .result(dialog: IntentDialog(LocalizedStringResource(stringLiteral: QuickEntryIntentRunner.dialog(for: outcome))))
    }
}

/// 搜索闪记
struct SearchQuiteNote: AppIntent {
    static var title: LocalizedStringResource = "搜索闪记"
    static var description = IntentDescription("打开 Quite Note 的主面板并搜索")

    @Parameter(title: "关键词") var query: String

    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = QuickEntryCommand.shortcutsSearch(query: query)
        let outcome = try await QuickEntryIntentRunner.run(result, source: .shortcuts)
        return .result(dialog: IntentDialog(LocalizedStringResource(stringLiteral: QuickEntryIntentRunner.dialog(for: outcome))))
    }
}

/// 开始截图
struct StartQuiteNoteScreenshot: AppIntent {
    static var title: LocalizedStringResource = "开始截图"
    static var description = IntentDescription("用 Quite Note 截取屏幕上的一块区域")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = try await QuickEntryIntentRunner.run(.success(.screenshot(callback: .none)), source: .shortcuts)
        return .result(dialog: IntentDialog(LocalizedStringResource(stringLiteral: QuickEntryIntentRunner.dialog(for: outcome))))
    }
}

/// 三个动作共用的一小段：交给收件口，把结果翻成一句话（纯函数部分可单测）
enum QuickEntryIntentRunner {
    @MainActor
    static func run(_ result: Result<QuickEntryCommand, QuickEntryError>,
                    source: QuickEntryCommand.Source) async throws -> QuickEntryService.Outcome {
        // 入参不合法在这里就报给快捷指令（收件口只会记日志，用户看不到）
        guard case .success = result else {
            if case .failure(let error) = result {
                throw QuickEntryIntentError(message: QuickEntryIntentRunner.message(for: error))
            }
            throw QuickEntryIntentError(message: "QuickEntry: unusable result")
        }
        guard let outcome = await QuickEntryRelay.dispatch(result, source: source) else {
            throw QuickEntryIntentError(message: L("quickentry.intent.notready", fallback: "Quite Note 还没启动完成，请稍后再试"))
        }
        return outcome
    }

    /// 执行结果 → 快捷指令里显示的一句话
    static func dialog(for outcome: QuickEntryService.Outcome) -> String {
        switch outcome {
        case .saved(let wasTruncated):
            return wasTruncated
                ? String(format: L("quickentry.truncated.hint", fallback: "内容超过 %ld 字符上限，只存了前 %ld 字"),
                         QuickEntryCommand.maxTextLength, QuickEntryCommand.maxTextLength)
                : L("quickentry.intent.saved", fallback: "已存入 Quite Note")
        case .searched(let query):
            return String(format: L("quickentry.intent.searched", fallback: "正在 Quite Note 里搜索「%@」"), query)
        case .screenshot:
            return L("quickentry.intent.screenshot", fallback: "已开始截图，请选择区域")
        case .refusedWritesDisabled:
            return L("quickentry.refused.hint", fallback: "已忽略其它 App 的写入：可在「设置 → 快捷入口」里重新开启")
        case .shown, .history:
            return ""
        case .failed(let error):
            return message(for: error)
        }
    }

    /// 入参错误 → 一句话（不含正文）
    static func message(for error: QuickEntryError) -> String {
        switch error {
        case .missingText: return L("quickentry.intent.error.empty", fallback: "没有可存入的内容：请给「内容」或「链接」")
        case .missingQuery: return L("quickentry.intent.error.noquery", fallback: "请提供搜索关键词")
        case .invalidParameter("url"): return L("quickentry.intent.error.url", fallback: "链接只能是 http(s) 地址")
        case .invalidParameter(let name): return "参数不合法：\(name)"
        default: return "Quite Note 没能处理这个动作（\(error)）"
        }
    }
}
