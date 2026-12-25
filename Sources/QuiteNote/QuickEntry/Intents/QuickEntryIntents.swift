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
//
// 标题 / 参数标题 / 描述一律写 `LocalizedStringResource` 的键字面量，译文在 Resources/Localization 的两份
// Localizable.strings 里：这些文字是元数据工具从源码里抽出来的静态元数据，英文系统下「快捷指令」里显示英文。
// 不在运行时拼字符串——工具抽不到，元数据里只会剩一句写死的话。

/// 动作失败时给快捷指令看的错误（`errorDescription` 会显示在快捷指令的报错里）
struct QuickEntryIntentError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 存入闪记
struct SaveToQuiteNote: AppIntent {
    static var title: LocalizedStringResource = "quickentry.intent.title.save"
    static var description = IntentDescription("quickentry.intent.desc.save")

    /// 要存的内容
    @Parameter(title: "quickentry.intent.param.text") var text: String
    /// 可选的标题，显示在正文上方
    @Parameter(title: "quickentry.intent.param.title") var title: String?
    /// 可选的来源链接
    @Parameter(title: "quickentry.intent.param.url") var url: URL?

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
    static var title: LocalizedStringResource = "quickentry.intent.title.search"
    static var description = IntentDescription("quickentry.intent.desc.search")

    @Parameter(title: "quickentry.intent.param.query") var query: String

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
    static var title: LocalizedStringResource = "quickentry.intent.title.screenshot"
    static var description = IntentDescription("quickentry.intent.desc.screenshot")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = try await QuickEntryIntentRunner.run(.success(.screenshot(callback: .none)), source: .shortcuts)
        return .result(dialog: IntentDialog(LocalizedStringResource(stringLiteral: QuickEntryIntentRunner.dialog(for: outcome))))
    }
}

/// 三个动作共用的一小段：交给收件口，没成的抛错，成了的翻成一句话（纯函数部分可单测）
enum QuickEntryIntentRunner {
    /// 入参不合法、写入被拒、保存失败都在这里抛出去：`perform()` 正常返回，快捷指令就当成功了
    @MainActor
    static func run(_ result: Result<QuickEntryCommand, QuickEntryError>,
                    source: QuickEntryCommand.Source) async throws -> QuickEntryService.Outcome {
        let command: QuickEntryCommand
        switch result {
        case .failure(let error):
            // 入参不合法在这里就报给快捷指令（收件口只会记日志，用户看不到）
            throw QuickEntryIntentError(message: message(for: error))
        case .success(let parsed):
            command = parsed
        }
        guard let outcome = await QuickEntryRelay.dispatch(.success(command), source: source) else {
            throw QuickEntryIntentError(message: L("quickentry.intent.notready", fallback: "Quite Note 还没启动完成，请稍后再试"))
        }
        switch outcome {
        case .refusedWritesDisabled:
            throw QuickEntryIntentError(message: L("quickentry.refused.hint", fallback: "已忽略其它 App 的写入：可在「设置 → 快捷入口」里重新开启"))
        case .failed(let error):
            throw QuickEntryIntentError(message: message(for: error))
        case .saved, .searched, .screenshot, .shown, .history, .scrollCapture, .devRecord, .devRecordStop, .devScrollStop:
            break
        }
        return outcome
    }

    /// 成功的执行结果 → 快捷指令里显示的一句话（没成的在 `run` 里已经抛了，到不了这里）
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
        default:
            return ""
        }
    }

    /// 入参错误 → 一句话（不含正文）
    static func message(for error: QuickEntryError) -> String {
        switch error {
        case .missingText: return L("quickentry.intent.error.empty", fallback: "没有可存入的内容：请给「内容」或「链接」")
        case .missingQuery: return L("quickentry.intent.error.noquery", fallback: "请提供搜索关键词")
        case .invalidParameter("url"): return L("quickentry.intent.error.url", fallback: "链接只能是 http(s) 地址")
        case .saveFailed: return L("quickentry.intent.error.savefailed", fallback: "没能存进 Quite Note，请稍后再试")
        case .invalidParameter(let name): return "参数不合法：\(name)"
        default: return "Quite Note 没能处理这个动作（\(error)）"
        }
    }
}
