import AppKit
import Foundation

/// 录屏成片怎么进剪贴板（#197）。
///
/// 「复制视频」放的是**文件本体**（file URL）：聊天框、邮件里直接 ⌘V 就是发这个文件。
/// 以前停止后自动放进剪贴板的是路径文本，要发视频得去访达里翻。
/// 「复制路径」保留，给要把路径贴进终端 / 文档的人。
enum RecordingClipboard {

    /// 把视频文件放进剪贴板。返回是否写成功
    @discardableResult
    static func copyVideo(at fileURL: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        copyFile(at: fileURL, to: pasteboard)
    }

    /// 把任意文件放进剪贴板（GIF 导出也走这里，#202）。返回是否写成功
    @discardableResult
    static func copyFile(at fileURL: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.writeObjects([fileURL as NSURL])
    }

    /// 把路径文本放进剪贴板。返回是否写成功
    @discardableResult
    static func copyPath(of fileURL: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(fileURL.path, forType: .string)
    }

    /// 剪贴板里现在放的是不是这个视频（结果条上「已复制」的状态用：中间复制过别的东西就不算了）
    static func holdsVideo(_ fileURL: URL, in pasteboard: NSPasteboard = .general) -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else {
            return false
        }
        // 按「解析过符号链接的路径」比：读回来的 URL 写法未必和写进去的一样（/tmp 与 /private/tmp）
        let wanted = fileURL.resolvingSymlinksInPath().path
        return urls.contains { $0.resolvingSymlinksInPath().path == wanted }
    }
}
