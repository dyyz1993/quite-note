import Foundation

/// 快捷指令动作 / 服务菜单 → 收件口的进程内转发点。
///
/// `AppDelegate` 在启动完成时 `install` 一个闭包（里面就是 `QuickEntryService`，和 URL scheme 同一个实例）；
/// `AppIntent.perform()` 和服务菜单的接收方法都从这里过。不另建第二套保存逻辑。
///
/// 为什么要「等」：系统为了跑一个动作 / 送一次服务，会先把 App 拉起来，`perform()` 可能先于
/// `applicationDidFinishLaunching` 到达——那时 store 和主面板都还没建，命令只能等一会儿再交。
@MainActor
enum QuickEntryRelay {
    typealias Handler = (Result<QuickEntryCommand, QuickEntryError>, QuickEntryCommand.Source) -> QuickEntryService.Outcome

    private static var handler: Handler?

    static var isInstalled: Bool { handler != nil }

    static func install(_ handler: @escaping Handler) {
        self.handler = handler
    }

    /// 撤掉转发点（单测收尾用）
    static func uninstall() {
        handler = nil
    }

    /// 交给收件口；App 在 `timeout` 内没启动完（handler 没装上）返回 nil，调用方按「App 没就绪」报错
    @discardableResult
    static func dispatch(_ result: Result<QuickEntryCommand, QuickEntryError>, source: QuickEntryCommand.Source,
                         timeout: TimeInterval = 10) async -> QuickEntryService.Outcome? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let handler { return handler(result, source) }
            if Date() >= deadline { return nil }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }
}
