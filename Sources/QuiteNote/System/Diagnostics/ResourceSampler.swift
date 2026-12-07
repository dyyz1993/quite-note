import Foundation
import Darwin

/// 轻量资源采样：定期把本进程的 CPU 占用、内存足迹、系统内存占用率写进诊断日志，
/// 并在跨天时把刚结束那天的汇总（卡死/卡顿/慢操作次数 + 资源峰值）补一条日志。
///
/// 目的：日常统计"App 的 CPU / 内存 / 卡顿"不需要外部工具——grep app-*.log 的
/// [Resource] 行即可；卡顿/卡死的原始事件仍由 DiagnosticCenter 的看门狗产生。
///
/// 日志规范（AGENTS.md：日志不落用户内容）——只落指标数字：
///   每 5 分钟:  [INFO][Resource] cpu=12.3% mem=185MB sysmem=54%
///   每天一条:  [INFO][Resource] 每日汇总 2026-12-06: 卡死 2 次 · 主线程卡顿 5 次 · 慢操作 12 次 · CPU 峰值 34.5% · 内存峰值 213MB
///
/// 内存口径用 phys_footprint（与活动监视器"内存"列一致），不用 resident_size；
/// CPU% 用 PROC_PIDTASKINFO 的累计 CPU 时间差分，可超 100%（多核满载）。
final class ResourceSampler {

    /// 采样间隔（秒）。288 行/天、约 15KB，7 天留存期内无压力
    static let sampleInterval: TimeInterval = 300

    private let logDirectory: URL
    private var timer: DispatchSourceTimer?
    /// 当前采样所在的天（yyyy-MM-dd，本地时区，与日志文件名同口径）
    private var currentDay: String = ""
    /// 上次采样的累计 CPU 时间（纳秒，user+system）与时刻，用于差分出 CPU%
    private var lastCPUTimeNanoseconds: UInt64 = 0
    private var lastSampleDate: Date?

    init(logDirectory: URL) {
        self.logDirectory = logDirectory
    }

    deinit { stop() }

    /// 启动采样； DiagnosticCenter.start() 里调用（测试不调 start()，见 DiagnosticLogTests 头注释）
    func start() {
        guard timer == nil else { return }
        currentDay = Self.dayString(from: Date())
        // 先取基线：第一轮采样（5 分钟后）的 CPU% 从启动算起，不会误报成 0 或爆表
        lastCPUTimeNanoseconds = Self.currentCPUTimeNanoseconds()
        lastSampleDate = Date()
        // 应用在午夜没活着的话，昨天（甚至前天）的汇总在这里补上；已写过会去重
        summarizeYesterdayIfNeeded()

        let source = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        source.schedule(deadline: .now() + Self.sampleInterval,
                        repeating: Self.sampleInterval,
                        leeway: .seconds(60))  // 宽松节拍，允许系统合并唤醒（App Nap 友好）
        source.setEventHandler { [weak self] in self?.sampleAndMaybeSummarize() }
        timer = source
        source.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    // MARK: - 采样与跨天汇总

    func sampleAndMaybeSummarize(now: Date = Date()) {
        let day = Self.dayString(from: now)
        if day != currentDay {
            let finishedDay = currentDay
            currentDay = day
            writeSummaryIfHaveLog(for: finishedDay)
        }

        let cpuTime = Self.currentCPUTimeNanoseconds()
        let wall = now.timeIntervalSince(lastSampleDate ?? now.addingTimeInterval(-Self.sampleInterval))
        let cpuPercent: Double
        if lastCPUTimeNanoseconds > 0, wall > 0, cpuTime >= lastCPUTimeNanoseconds {
            cpuPercent = Double(cpuTime - lastCPUTimeNanoseconds) / 1_000_000_000 / wall * 100
        } else {
            cpuPercent = 0  // 基线缺失（进程休眠过久等），本轮不虚报
        }
        lastCPUTimeNanoseconds = max(cpuTime, lastCPUTimeNanoseconds)
        lastSampleDate = now

        let message = Self.formatSample(cpuPercent: cpuPercent,
                                        memoryMB: Self.currentMemoryFootprintMB(),
                                        systemMemPercent: Self.systemMemoryUsagePercent())
        DiagnosticCenter.shared.writeLine(level: .info, category: "Resource", message: message)
    }

    /// 把刚结束的那天的汇总落日志（跨天时的第一个采样点触发）
    private func writeSummaryIfHaveLog(for day: String) {
        let url = logDirectory.appendingPathComponent("app-\(day).log")
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else { return }
        guard !Self.dayAlreadySummarized(day, in: logDirectory) else { return }
        let stats = Self.parseDayLog(text)
        DiagnosticCenter.shared.writeLine(level: .info, category: "Resource",
                                          message: Self.summaryLine(for: day, stats: stats))
    }

    /// 启动时补写昨天的汇总（应用在午夜没活着时 rollover 不会发生）
    private func summarizeYesterdayIfNeeded(now: Date = Date()) {
        guard let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now) else { return }
        writeSummaryIfHaveLog(for: Self.dayString(from: yesterday))
    }

    // MARK: - 指标采集（静态、无状态、可测）

    static func dayString(from date: Date) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    /// 本进程累计 CPU 时间（纳秒，user+system；proc_taskinfo 无 pti_cpu_time 字段，
    /// 这两列即总耗时）。读不到返回 0
    static func currentCPUTimeNanoseconds(pid: Int32 = ProcessInfo.processInfo.processIdentifier) -> UInt64 {
        var info = proc_taskinfo()
        let byteCount = Int32(MemoryLayout<proc_taskinfo>.size)
        let copied = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: UInt8.self, capacity: Int(byteCount)) {
                proc_pidinfo(pid, PROC_PIDTASKINFO, 0, $0, byteCount)
            }
        }
        guard copied >= byteCount else { return 0 }
        return info.pti_total_user + info.pti_total_system
    }

    /// 本进程内存足迹（MB，phys_footprint，与活动监视器"内存"列同口径）。读不到返回 0
    static func currentMemoryFootprintMB() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Int64(info.phys_footprint) / (1024 * 1024)
    }

    /// 系统内存占用率（0-100，wire+active+inactive 口径，与 MemoryManager 一致）。读不到返回 0
    static func systemMemoryUsagePercent() -> Double {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let totalPages = UInt64(stats.wire_count + stats.active_count + stats.inactive_count + stats.free_count)
        guard totalPages > 0 else { return 0 }
        let usedPages = UInt64(stats.wire_count + stats.active_count + stats.inactive_count)
        return Double(usedPages) / Double(totalPages) * 100
    }

    /// 采样行内容（稳定的可 grep 格式）
    static func formatSample(cpuPercent: Double, memoryMB: Int64, systemMemPercent: Double) -> String {
        "cpu=\(String(format: "%.1f", cpuPercent))% mem=\(memoryMB)MB sysmem=\(String(format: "%.0f", systemMemPercent))%"
    }

    // MARK: - 日解析与汇总（纯函数、可测）

    struct DayResourceStats: Equatable {
        var hangCount = 0        // 卡死 episode 数（[Hang] "主线程无响应"）
        var stallCount = 0       // 主线程卡顿 episode 数（[PERF] "主线程卡顿"）
        var slowOpCount = 0      // 慢操作条数（[PERF] "慢操作"）
        var maxCpuPercent: Double = 0
        var maxMemoryMB: Int64 = 0
        var hasResourceSamples = false
    }

    /// 从一天的日志全文统计卡死/卡顿/慢操作次数与资源峰值。
    /// 卡死 episode 在日志里是"主线程无响应"（恢复行"恢复响应"不重复计）；
    /// [PERF] 分两类：看门狗的"主线程卡顿"与各链路埋点的"慢操作"
    static func parseDayLog(_ text: String) -> DayResourceStats {
        var stats = DayResourceStats()
        for line in text.split(separator: "\n") {
            if line.contains("[Hang]"), line.contains("主线程无响应") {
                stats.hangCount += 1
            } else if line.contains("[PERF]") {
                if line.contains("主线程卡顿") {
                    stats.stallCount += 1
                } else if line.contains("慢操作") {
                    stats.slowOpCount += 1
                }
            } else if line.contains("[Resource]"), line.contains("cpu=") {
                stats.hasResourceSamples = true
                let lineStr = String(line)
                if let cpu = numericField(lineStr, prefix: "cpu="), cpu > stats.maxCpuPercent {
                    stats.maxCpuPercent = cpu
                }
                if let mem = numericField(lineStr, prefix: "mem="), Int64(mem) > stats.maxMemoryMB {
                    stats.maxMemoryMB = Int64(mem)
                }
            }
        }
        return stats
    }

    /// 汇总行内容（与 parseDayLog 配对，写入次日日志）
    static func summaryLine(for day: String, stats: DayResourceStats) -> String {
        var parts = ["卡死 \(stats.hangCount) 次",
                     "主线程卡顿 \(stats.stallCount) 次",
                     "慢操作 \(stats.slowOpCount) 次"]
        if stats.hasResourceSamples {
            parts.append("CPU 峰值 \(String(format: "%.1f", stats.maxCpuPercent))%")
            parts.append("内存峰值 \(stats.maxMemoryMB)MB")
        } else {
            parts.append("无资源采样")
        }
        return "每日汇总 \(day): " + parts.joined(separator: " · ")
    }

    /// 这一天的汇总是否已写过（可能写在当天的日志里，也可能写在次日的日志里）
    static func dayAlreadySummarized(_ day: String, in directory: URL) -> Bool {
        for offset in [0, 1] {
            guard let date = Calendar.current.date(byAdding: .day, value: offset, to: Self.date(fromDay: day)) else { continue }
            let name = "app-\(dayString(from: date)).log"
            if let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
               let text = String(data: data, encoding: .utf8),
               text.contains("每日汇总 \(day):") {
                return true
            }
        }
        return false
    }

    // MARK: - 私有工具

    /// 从日志行里取 "前缀=数字" 的数值（cpu=12.3% / mem=185MB 这类），非数字即停
    private static func numericField(_ line: String, prefix: String) -> Double? {
        guard let range = line.range(of: prefix) else { return nil }
        let token = line[range.upperBound...].prefix { $0.isNumber || $0 == "." }
        return Double(token)
    }

    private static func date(fromDay day: String) -> Date {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: day) ?? Date()
    }
}
