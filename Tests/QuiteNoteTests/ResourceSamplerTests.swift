import XCTest
@testable import QuiteNote

/// 资源采样器测试：只测纯函数（格式化 / 日解析 / 汇总 / 去重判断），
/// 不 start()（不装定时器、不写真实日志），与 DiagnosticLogTests 同约定
final class ResourceSamplerTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("qn-resource-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    /// 采样行格式必须稳定（grep 依赖它）：cpu=一位小数、mem 整数 MB、sysmem 整数
    func test_formatSample_isStableAndGrepable() {
        XCTAssertEqual(ResourceSampler.formatSample(cpuPercent: 12.34, memoryMB: 185, systemMemPercent: 54.2),
                       "cpu=12.3% mem=185MB sysmem=54%")
        XCTAssertEqual(ResourceSampler.formatSample(cpuPercent: 0, memoryMB: 0, systemMemPercent: 0),
                       "cpu=0.0% mem=0MB sysmem=0%")
    }

    /// 日解析：卡死 / 主线程卡顿 / 慢操作 / 资源峰值分开数，恢复行与无关分类不误计
    func test_parseDayLog_countsEventsAndPeaks() {
        let text = """
        2026-12-07 10:00:00.000 [INFO][App] 会话启动 — 版本 1.12.1
        2026-12-07 10:00:00.000 [INFO][Resource] cpu=3.5% mem=120MB sysmem=50%
        2026-12-07 10:05:00.000 [INFO][Resource] cpu=34.5% mem=213MB sysmem=52%
        2026-12-07 10:06:00.000 [ERROR][Hang] ⚠️ 主线程无响应 6 秒（疑似卡死，超过 5 秒阈值）
        2026-12-07 10:06:09.000 [WARNING][Hang] ✅ 主线程恢复响应，本次卡死持续约 9 秒
        2026-12-07 10:07:00.000 [WARNING][PERF] 主线程卡顿约 1.2s（滚动/渲染类卡顿，看此时间段前后的其他日志定位来源）
        2026-12-07 10:08:00.000 [WARNING][PERF] 慢操作 Clipboard/历史加载：450ms（阈值 200ms）
        2026-12-07 10:09:00.000 [ERROR][Save] 导出失败: boom
        """
        let stats = ResourceSampler.parseDayLog(text)

        XCTAssertEqual(stats.hangCount, 1, "卡死 episode 应计 1（恢复行不计）")
        XCTAssertEqual(stats.stallCount, 1, "主线程卡顿应计 1")
        XCTAssertEqual(stats.slowOpCount, 1, "慢操作应计 1")
        XCTAssertTrue(stats.hasResourceSamples)
        XCTAssertEqual(stats.maxCpuPercent, 34.5, accuracy: 0.001, "CPU 峰值应取最大采样")
        XCTAssertEqual(stats.maxMemoryMB, 213, "内存峰值应取最大采样")
    }

    /// 空日志 / 没有资源采样行：次数为 0 且 hasResourceSamples=false（汇总行据此写"无资源采样"）
    func test_parseDayLog_emptyAndMissingSamples() {
        let stats = ResourceSampler.parseDayLog("")
        XCTAssertEqual(stats, ResourceSampler.DayResourceStats())

        let noSamples = ResourceSampler.parseDayLog("2026-12-07 10:00:00.000 [WARNING][PERF] 慢操作 X/Y：999ms（阈值 300ms）")
        XCTAssertEqual(noSamples.slowOpCount, 1)
        XCTAssertFalse(noSamples.hasResourceSamples)
    }

    /// 汇总行格式与"无资源采样"分支
    func test_summaryLine_formatsCountsAndPeaks() {
        var stats = ResourceSampler.DayResourceStats()
        stats.hangCount = 2
        stats.stallCount = 5
        stats.slowOpCount = 12
        stats.maxCpuPercent = 34.5
        stats.maxMemoryMB = 213
        stats.hasResourceSamples = true
        XCTAssertEqual(ResourceSampler.summaryLine(for: "2026-12-06", stats: stats),
                       "每日汇总 2026-12-06: 卡死 2 次 · 主线程卡顿 5 次 · 慢操作 12 次 · CPU 峰值 34.5% · 内存峰值 213MB")

        stats.hasResourceSamples = false
        XCTAssertEqual(ResourceSampler.summaryLine(for: "2026-12-06", stats: stats),
                       "每日汇总 2026-12-06: 卡死 2 次 · 主线程卡顿 5 次 · 慢操作 12 次 · 无资源采样")
    }

    /// 去重：汇总写过一次后（无论写在当天还是次日的日志里），再判断应返回已汇总
    func test_dayAlreadySummarized_deduplicates() {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: Date())
        let nextDay = f.string(from: Date().addingTimeInterval(86400))

        XCTAssertFalse(ResourceSampler.dayAlreadySummarized(day, in: tempDir))

        // 写在次日的日志里（跨天 rollover 的实际落点）
        let nextFile = tempDir.appendingPathComponent("app-\(nextDay).log")
        FileManager.default.createFile(atPath: nextFile.path,
                                       contents: Data("每日汇总 \(day): 卡死 0 次".utf8))
        XCTAssertTrue(ResourceSampler.dayAlreadySummarized(day, in: tempDir), "次日日志里的汇总应被识别为已汇总")
    }

    /// 真实采集：两个静态指标在测试进程上应能读到非零值（CPU 累计时间、内存足迹）
    func test_liveMetrics_nonZero() {
        XCTAssertGreaterThan(ResourceSampler.currentCPUTimeNanoseconds(), 0, "测试进程自身应有累计 CPU 时间")
        XCTAssertGreaterThan(ResourceSampler.currentMemoryFootprintMB(), 0, "测试进程自身应有内存足迹")
    }
}
