//
//  UpdateRetryPolicyTests.swift
//  QuiteNoteTests
//
//  v1.12.0 回归的钉子：后台检查「已是最新」被当成失败 → 每 10 分钟补查一轮，
//  而补查走的是用户主动检查的入口，每轮弹「正在检查更新」和「已是最新版本」两个窗口。
//  三件事各钉一条：已是最新不算失败、只有真失败才补查且到上限就停、补查必须是后台入口。
//  被测类型不依赖 Sparkle，商店版风味里也编进来。
//

import XCTest
@testable import QuiteNote

final class UpdateRetryPolicyTests: XCTestCase {
    private let sparkle = UpdateRetryPolicy.sparkleErrorDomain

    // MARK: - 哪些错误算失败

    func testUpToDateIsNotAFailure() {
        XCTAssertTrue(UpdateRetryPolicy.isNoUpdate(domain: sparkle, code: 1001))
        XCTAssertFalse(UpdateRetryPolicy.isRetryableFailure(domain: sparkle, code: 1001), "已是最新不是失败")
        XCTAssertFalse(UpdateRetryPolicy.isRetryableFailure(domain: sparkle, code: 4007), "用户取消安装不是检查失败")
        XCTAssertFalse(UpdateRetryPolicy.isRetryableFailure(domain: sparkle, code: 4008), "稍后再装不是检查失败")

        XCTAssertTrue(UpdateRetryPolicy.isRetryableFailure(domain: sparkle, code: 1002), "更新清单拉不下来要补查")
        XCTAssertTrue(UpdateRetryPolicy.isRetryableFailure(domain: "NSURLErrorDomain", code: -1009), "断网要补查")
        XCTAssertFalse(UpdateRetryPolicy.isNoUpdate(domain: "NSURLErrorDomain", code: 1001), "别的错误域里的 1001 不是「已是最新」")
    }

    // MARK: - 补查计数

    /// 已知坏样本：1.12.0 在这条序列上每一次都返回「重试」
    func testRepeatedUpToDateNeverSchedulesARetry() {
        var schedule = UpdateRetrySchedule()
        for round in 1...50 {
            XCTAssertEqual(schedule.sessionEnded(with: (sparkle, 1001), startedManually: false), .noRetry, "第 \(round) 次「已是最新」不该补查")
            XCTAssertEqual(schedule.attempts, 0)
        }
    }

    func testRealFailuresRetryUpToTheLimitThenStop() {
        var schedule = UpdateRetrySchedule(maxAttempts: 5)
        let offline = (domain: "NSURLErrorDomain", code: -1009)
        for attempt in 1...5 {
            XCTAssertEqual(schedule.sessionEnded(with: offline, startedManually: false), .retry(attempt))
            XCTAssertEqual(schedule.attempts, attempt)
        }
        XCTAssertEqual(schedule.sessionEnded(with: offline, startedManually: false), .gaveUp, "连试 5 次都失败就停，等下一个检查周期")
        XCTAssertEqual(schedule.attempts, 0)
        // 下一个周期又失败：重新从第 1 次数起
        XCTAssertEqual(schedule.sessionEnded(with: offline, startedManually: false), .retry(1))
    }

    func testSuccessOrUpToDateResetsTheCounter() {
        var schedule = UpdateRetrySchedule()
        let offline = (domain: "NSURLErrorDomain", code: -1009)
        XCTAssertEqual(schedule.sessionEnded(with: offline, startedManually: false), .retry(1))
        XCTAssertEqual(schedule.sessionEnded(with: offline, startedManually: false), .retry(2))

        XCTAssertEqual(schedule.sessionEnded(with: nil, startedManually: false), .noRetry, "发现新版：正常结束")
        XCTAssertEqual(schedule.attempts, 0)
        XCTAssertEqual(schedule.sessionEnded(with: offline, startedManually: false), .retry(1), "成功过一次，重新从 1 数")

        XCTAssertEqual(schedule.sessionEnded(with: offline, startedManually: false), .retry(2))
        XCTAssertEqual(schedule.sessionEnded(with: (sparkle, 1001), startedManually: false), .noRetry)
        XCTAssertEqual(schedule.attempts, 0, "「已是最新」同样清零")
    }

    func testManualCheckNeverSchedulesARetry() {
        var schedule = UpdateRetrySchedule()
        let offline = (domain: "NSURLErrorDomain", code: -1009)
        XCTAssertEqual(schedule.sessionEnded(with: offline, startedManually: true), .noRetry, "手动检查失败：用户在场，可以直接再点")
        XCTAssertEqual(schedule.sessionEnded(with: (sparkle, 1001), startedManually: true), .noRetry)
    }

    // MARK: - 补查必须是后台入口

    /// SPUUpdater 在单测里造不出来，这条钉住源码：retryTick 里不能出现用户主动检查的入口
    func testRetryTickUsesTheBackgroundEntryPoint() throws {
        let manager = URL(fileURLWithPath: #filePath)          // Tests/QuiteNoteTests/本文件
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/QuiteNote/System/Update/UpdateManager.swift")
        let source = try String(contentsOf: manager, encoding: .utf8)
        let tick = try XCTUnwrap(functionBody(named: "retryTick", in: source), "找不到 retryTick")
        XCTAssertTrue(tick.contains("checkForUpdatesInBackground()"), "补查要走后台入口")
        XCTAssertFalse(tick.contains("updater.checkForUpdates()"), "checkForUpdates() 是用户主动检查的入口，会弹「正在检查更新」和结果窗口")
    }

    /// 从 `func name(` 起到同缩进（4 格）的第一条 `}`；注释行不算
    private func functionBody(named name: String, in source: String) -> String? {
        guard let start = source.range(of: "func \(name)(") else { return nil }
        let rest = source[start.lowerBound...]
        guard let end = rest.range(of: "\n    }") else { return nil }
        let lines = rest[..<end.lowerBound].split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        return lines.joined(separator: "\n")
    }
}
