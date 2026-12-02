import QuiteNoteSharedStorage
import Foundation
import AppKit

/// 剪贴板条目 → 正式闪记（PRD 11）
///
/// 只有用户主动点击「加入闪记」才走 RecordStore.addRecord（自动历史绝不写正式记录）。
/// 取消关联只清 savedRecordID，不删正式记录；正式记录删除由闪记界面处理。
/// 剪贴板清理不会删已加闪记条目引用的图片文件。
@MainActor
final class ClipboardFlashNoteService {
    static let shared = ClipboardFlashNoteService()

    weak var recordStore: RecordStore?

    private init() {}

    struct ImageAIDecision: Equatable {
        let content: String
        let shouldSummarize: Bool
    }

    /// 图片总结优先直接读取原图；OCR 文本只是附加上下文和本地搜索索引。
    nonisolated static func imageAIDecision(ocrText: String?, imagePath: String? = nil) -> ImageAIDecision {
        let content = ocrText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasReadableImage = imagePath.map { AIImagePayloadLoader.canLoad(path: $0) } == true
        return ImageAIDecision(content: content, shouldSummarize: hasReadableImage || !content.isEmpty)
    }

    /// 把条目提升为正式 Record 并建立关联
    /// - Returns: 成功关联的正式记录 id
    @discardableResult
    func save(_ entry: ClipboardEntry) -> UUID? {
        guard let store = recordStore else {
            DiagnosticCenter.error("Clipboard", "加入闪记失败：RecordStore 未接入")
            return nil
        }
        guard entry.savedRecordID == nil else { return entry.savedRecordID }

        let record: Record?
        switch entry.type {
        case .text:
            record = store.addRecord(
                content: entry.plainText ?? "",
                hash: entry.contentHash,
                sourceApp: entry.sourceApp,
                type: .text
            )
        case .link:
            record = store.addRecord(
                content: entry.plainText ?? entry.sourceURL ?? "",
                hash: entry.contentHash,
                sourceApp: entry.sourceApp,
                sourceUrl: entry.sourceURL,
                type: .url
            )
        case .image:
            // 复用同一份原图文件（虚拟路径），OCR 文本进正文便于原搜索命中（PRD 11：保留原图和 OCR 文本）
            let decision = Self.imageAIDecision(ocrText: entry.ocrText, imagePath: entry.assetPath)
            record = store.addRecord(
                content: decision.content,
                hash: entry.contentHash,
                sourceApp: entry.sourceApp,
                sourceUrl: entry.assetPath,
                type: .image,
                skipAI: !decision.shouldSummarize
            )
        case .file:
            record = saveFileRecord(entry, store: store)
        }

        guard let record else {
            DiagnosticCenter.error("Clipboard", "加入闪记失败（\(entry.type.rawValue)）")
            return nil
        }

        ClipboardHistoryStore.shared.linkRecord(entryID: entry.id, recordID: record.id)
        DiagnosticCenter.info("Clipboard", "已加入闪记：\(entry.type.rawValue) → record \(record.id)")
        return record.id
    }

    /// 历史里同一张图的条目（同类型 + 同内容哈希，取列表里最靠前的一条）。纯函数，便于测试。
    nonisolated static func imageEntry(matchingContentHash hash: String, in entries: [ClipboardEntry]) -> ClipboardEntry? {
        entries.first { $0.type == .image && $0.contentHash == hash }
    }

    /// 悬停浮球按 ⌘V 时剪贴板里是图片：按内容哈希在剪贴板历史里找回复制时那条
    /// （原图已落盘、OCR 已排队），再走和「⌘S 加入闪记」完全相同的路径；
    /// 已经加过闪记的直接返回原记录，不重复建。
    /// 历史里没有（复制时被跳过，或已被保留策略清掉）才现做一条历史条目再提升。
    /// - Parameters:
    ///   - image: 主线程从剪贴板读出的图
    ///   - payload: 后台算好的 PNG 数据 + 哈希（与自动捕获同口径）
    ///   - sourceApp: 写剪贴板的应用（只在历史里找不到、需要新建条目时用）
    /// - Returns: 正式记录 id；nil = 失败（编码失败或超过大小上限）
    func saveClipboardImage(
        image: NSImage,
        payload: ClipboardImagePayload.Payload?,
        sourceApp: String?
    ) -> UUID? {
        guard let payload, payload.png.count <= ClipboardMonitor.maxImageBytes else { return nil }

        let history = ClipboardHistoryStore.shared
        history.loadIfNeeded()
        if let existing = Self.imageEntry(matchingContentHash: payload.hash, in: history.entries) {
            return save(existing)
        }

        // 历史里没有：按自动捕获的同一套方式现做一条（缩略图、OCR 队列都会跟上）
        var virtualPath: String?
        do {
            let stored = try FileCoordinator.shared.storeImage(image, type: .clipboard)
            virtualPath = FileCoordinator.shared.convertToVirtualPath(from: stored)
            _ = ThumbnailGenerator.shared.getThumbnailURL(for: stored)
        } catch {
            DiagnosticCenter.error("Clipboard", "⌘V 存图片：原图落盘失败 \(error.localizedDescription)")
        }
        let entry = ClipboardEntry(
            type: .image,
            plainText: nil,
            sourceApp: sourceApp,
            contentHash: payload.hash,
            assetPath: virtualPath,
            ocrStatus: PreferencesManager.shared.clipboardEnableOCR ? .waiting : .disabled,
            byteSize: Int64(payload.png.count)
        )
        return save(history.insertOrUpdate(entry))
    }

    /// 取消关联（不删正式记录，PRD 11）
    func unlink(entryID: UUID) {
        ClipboardHistoryStore.shared.linkRecord(entryID: entryID, recordID: nil)
    }

    /// 文件条目：把文件拷进附件库再建正式记录；文件已丢失则退化为文本记录（路径字符串）
    private func saveFileRecord(_ entry: ClipboardEntry, store: RecordStore) -> Record? {
        guard let path = entry.plainText else { return nil }
        let sourceURL = URL(fileURLWithPath: path)

        guard FileManager.default.fileExists(atPath: path),
              let stored = try? FileCoordinator.shared.storeFile(at: sourceURL, type: .file),
              let virtualPath = FileCoordinator.shared.convertToVirtualPath(from: stored) else {
            // 文件丢失：保留路径为文本记录，至少可搜
            return store.addRecord(
                content: path,
                hash: ClipboardService.sha1("missing-\(entry.contentHash)"),
                sourceApp: entry.sourceApp,
                type: .text,
                skipAI: true
            )
        }

        return store.addRecord(
            content: sourceURL.lastPathComponent,
            hash: entry.contentHash,
            sourceApp: entry.sourceApp,
            sourceUrl: virtualPath,
            type: .file,
            skipAI: true,
            fileName: sourceURL.lastPathComponent
        )
    }
}
