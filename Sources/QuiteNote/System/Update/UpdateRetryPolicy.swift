//
//  UpdateRetryPolicy.swift
//  QuiteNote
//
//  后台更新检查失败后的补查节奏。纯逻辑、不依赖 Sparkle，单测直接测。
//
//  来历（v1.12.0 的回归）：Sparkle 对「没有新版本」也走 updater(_:didAbortWithError:)，
//  带的是 SUNoUpdateError。当时的重试把每一次 didAbortWithError 都当成失败：
//  「已是最新」→ 10 分钟后重试 → 重试又「已是最新」→ 再排……应用开着就每 10 分钟一轮，
//  而且重试走的是用户主动检查的入口，每轮弹出「正在检查更新」和「已是最新版本」两个窗口。
//  1.12.1 起三道闸：只有真失败才补查；补查走后台入口、不出界面；连续失败到上限就停。
//

import Foundation

enum UpdateRetryPolicy {
    static let sparkleErrorDomain = "SUSparkleErrorDomain"

    /// SUNoUpdateError：这一轮检查正常结束、没有新版本
    static let noUpdateCode = 1001

    /// Sparkle 错误域里不是「检查失败」的码：
    /// 1001 = SUNoUpdateError（已是最新）；4007 = SUInstallationCanceledError（用户取消安装）；
    /// 4008 = SUInstallationAuthorizeLaterError（授权稍后再装）
    private static let nonFailureCodes: Set<Int> = [1001, 4007, 4008]

    /// 这一轮是不是正常结束的「没有新版本」（Sparkle 用同一个回调上报它和真失败）
    static func isNoUpdate(domain: String, code: Int) -> Bool {
        domain == sparkleErrorDomain && code == noUpdateCode
    }

    /// 一轮检查带着这个错误结束时，值不值得过一会儿在后台补查一次
    static func isRetryableFailure(domain: String, code: Int) -> Bool {
        if domain == sparkleErrorDomain { return !nonFailureCodes.contains(code) }
        return true   // 认不出的错误域：按失败处理
    }
}

/// 一轮检查结束后关于补查的决定
enum UpdateRetryDecision: Equatable {
    /// 不补查：正常结束，或者这一轮是用户手动发起的
    case noRetry
    /// 延迟后在后台补查一次（第 n 次）
    case retry(Int)
    /// 连续失败到上限，放弃这一轮，等下一个检查周期
    case gaveUp
}

/// 补查计数。每轮检查会话结束时来报一次，由它决定补不补查。
struct UpdateRetrySchedule {
    let maxAttempts: Int
    private(set) var attempts = 0

    init(maxAttempts: Int = 5) {
        self.maxAttempts = maxAttempts
    }

    /// - Parameters:
    ///   - error: 这一轮结束时的错误；发现新版这类正常结束传 nil
    ///   - startedManually: 这一轮是不是用户点了「检查更新」
    mutating func sessionEnded(with error: (domain: String, code: Int)?, startedManually: Bool) -> UpdateRetryDecision {
        guard !startedManually, let error,
              UpdateRetryPolicy.isRetryableFailure(domain: error.domain, code: error.code) else {
            attempts = 0
            return .noRetry
        }
        guard attempts < maxAttempts else {
            attempts = 0
            return .gaveUp
        }
        attempts += 1
        return .retry(attempts)
    }

    mutating func reset() {
        attempts = 0
    }
}
