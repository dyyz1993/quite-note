import Foundation

import SwiftUI

/// 记录类型
enum RecordType: String, Codable, CaseIterable {
    case text = "text"
    case url = "url"
    case file = "file"
    case folder = "folder"
    case image = "image"
    case video = "video"
    case screenshot = "screenshot"
    case note = "note"  // 便签类型

    var localizedName: String {
        switch self {
        case .text: return L("filter.text", fallback: "Text")
        case .url: return L("filter.link", fallback: "Links")
        case .file: return L("filter.file", fallback: "Files")
        case .folder: return L("filter.folder", fallback: "Folders")
        case .image: return L("filter.image", fallback: "Images")
        case .video: return L("recordType.video", fallback: "Videos")
        case .screenshot: return L("filter.screenshot", fallback: "Screenshots")
        case .note: return L("filter.sticky", fallback: "Sticky Notes")
        }
    }

    /// 左侧栏悬停说明：一句话讲清这类记录从哪来。
    /// 相机图标实际是「截图」、图片图标是「照片」——光看图标认不出来时靠这句话。
    var localizedHoverDescription: String {
        switch self {
        case .text: return L("filter.text.hint", fallback: "Copied text")
        case .url: return L("filter.link.hint", fallback: "Copied links")
        case .file: return L("filter.file.hint", fallback: "Copied or dropped files")
        case .folder: return L("filter.folder.hint", fallback: "Folders dropped into the panel")
        case .image: return L("filter.image.hint", fallback: "Copied images")
        case .video: return L("recordType.video.hint", fallback: "Screen recordings")
        case .screenshot: return L("filter.screenshot.hint", fallback: "Taken with the screenshot tool")
        case .note: return L("filter.sticky.hint", fallback: "Sticky notes you created")
        }
    }

    /// 统一图标
    var icon: IconName {
        switch self {
        case .text: return .type
        case .url: return .link
        case .file: return .fileText
        case .folder: return .folder
        case .image: return .image
        case .video: return .video
        case .screenshot: return .camera
        case .note: return .clipboard
        }
    }

    /// 统一主题色
    var themeColor: Color {
        switch self {
        case .text: return .themeTextSecondary
        case .url: return .themeBlue400
        case .file: return .themePurple400
        case .folder: return .themeYellow500
        case .image: return .themeGreen500
        case .video: return .themeRed500
        case .screenshot: return .themeBlue400
        case .note: return .themeOrange400
        }
    }
}

extension RecordType {
    /// These records keep a readable still image in `Record.sourceUrl`, so they can
    /// use the same multimodal summary path even when their text is only metadata.
    var isVisualRecord: Bool {
        self == .image || self == .screenshot || self == .video
    }
}

/// 记录模型：标题、内容、创建时间与去重哈希
struct Record: Identifiable, Equatable {
    let id: UUID
    var title: String? = nil
    let content: String
    var createdAt: Date
    let hash: String
    var aiStatus: String? = nil
    var summary: String? = nil
    var summaryConfidence: Double? = nil
    var starred: Bool = false
    var copiedAt: Date? = nil
    var tags: [String] = []
    var keywords: [String] = []
    var sourceApp: String? = nil
    var sourceUrl: String? = nil
    var type: RecordType = .text
    var skipAI: Bool = false
    var fileCount: Int? = nil  // 文件夹包含的文件数量
    var size: Int64 = 0       // 文件大小 (bytes)
    var noteFrame: NSRect? = nil  // 便签窗口位置
    var noteColor: String? = nil  // 便签底色（StickyNoteColor 的 rawValue；非便签记录为空）

    static func == (lhs: Record, rhs: Record) -> Bool {
        lhs.id == rhs.id &&
        lhs.title == rhs.title &&
        lhs.content == rhs.content &&
        lhs.createdAt == rhs.createdAt &&
        lhs.hash == rhs.hash &&
        lhs.aiStatus == rhs.aiStatus &&
        lhs.summary == rhs.summary &&
        lhs.summaryConfidence == rhs.summaryConfidence &&
        lhs.starred == rhs.starred &&
        lhs.copiedAt == rhs.copiedAt &&
        lhs.tags == rhs.tags &&
        lhs.keywords == rhs.keywords &&
        lhs.sourceApp == rhs.sourceApp &&
        lhs.sourceUrl == rhs.sourceUrl &&
        lhs.type == rhs.type &&
        lhs.skipAI == rhs.skipAI &&
        lhs.fileCount == rhs.fileCount &&
        lhs.size == rhs.size &&
        lhs.noteFrame == rhs.noteFrame &&
        lhs.noteColor == rhs.noteColor
    }
}
