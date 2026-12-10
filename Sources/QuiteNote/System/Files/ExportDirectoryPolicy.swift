import Foundation

/// 自动导出（录完、截完就落盘，不是用户点了「导出」）的目录从哪来。纯逻辑，可单测。
///
/// 规矩不变的两条：用户选过目录就用它；**沙盒构建绝不猜路径**（沙盒里「下载」会解析到容器目录，
/// 见 `UserExportDirectory` 文件头）。只在「没选过 + 非沙盒」时才落到用户的「下载」文件夹——
/// 以前这种情况会先弹系统的选文件夹面板，第一次录屏刚录完就被打断（#198）。
enum ExportDirectoryPolicy {
    enum Source: Equatable {
        /// 用户选过的目录
        case configured
        /// 非沙盒构建的默认目录：用户的「下载」文件夹
        case defaultDownloads
        /// 弹面板让用户选一次
        case askUser
    }

    /// - Parameters:
    ///   - hasSelectedDirectory: 用户在设置里选过目录
    ///   - authorizationValid: 选过的目录现在还能访问（沙盒书签没失效）
    ///   - isSandboxed: 当前进程在 App 沙盒里
    static func automaticSource(hasSelectedDirectory: Bool, authorizationValid: Bool, isSandboxed: Bool) -> Source {
        if hasSelectedDirectory {
            // 选过但授权失效：必须重新问，不能悄悄写到别处（沿用原来的约束）
            return authorizationValid ? .configured : .askUser
        }
        return isSandboxed ? .askUser : .defaultDownloads
    }

    /// 当前进程是否在 App 沙盒里（沙盒进程的环境里带容器 id；非沙盒构建没有这个变量）
    static var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }
}
