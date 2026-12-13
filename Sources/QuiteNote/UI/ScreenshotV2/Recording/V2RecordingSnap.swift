import Foundation

/// 时间线全手势统一吸附计算（#240 扩展自原有把手吸附）。
///
/// 播放头拖动、轨道拖动和左右裁剪把手共用同一套规则：
/// - 吸附范围随当前缩放按屏幕像素折算（默认 10pt，夹在 0.06s...0.45s），放大细剪不黏手、缩小也能吸住；
/// - 区分吸附目标类型（转场 / 开口 / 停顿 / 片段边界 / 播放头），供 UI 高亮对应标记与「已吸附」胶囊。
enum V2RecordingSnap {
    // 兼容旧调用的固定秒阈值（约 30fps 时间线上的 5 帧）
    static let threshold: Double = 0.18
    static let defaultPixelRange: Double = 10

    enum SnapKind: Equatable {
        case sceneCut
        case speechStart
        case speechEnd
        case segmentEdge
        case playhead

        var label: String {
            switch self {
            case .sceneCut: return "转场"
            case .speechStart: return "开口"
            case .speechEnd: return "停顿"
            case .segmentEdge: return "片段边界"
            case .playhead: return "播放头"
            }
        }
    }

    struct Candidate: Equatable {
        let time: Double
        let kind: SnapKind
    }

    struct Hit: Equatable {
        let time: Double
        let kind: SnapKind

        var key: String { "\(kind)-\(Int((time * 1000).rounded()))" }
    }

    /// 按屏幕像素半径折算吸附秒数，避免放大后吸附区过宽黏手或缩小时吸不住。
    static func pixelThreshold(
        zoom: Double,
        pixelRange: Double = defaultPixelRange,
        minSeconds: Double = 0.06,
        maxSeconds: Double = 0.45
    ) -> Double {
        guard zoom > 0 else { return threshold }
        return min(maxSeconds, max(minSeconds, pixelRange / zoom))
    }

    /// 带目标类型的吸附查找（距离相同时优先选优先级更高的标记：转场 > 开口/停顿 > 边界 > 播放头）。
    static func hit(
        proposed: Double,
        lowerBound: Double,
        upperBound: Double,
        candidates: [Candidate],
        threshold: Double = Self.threshold
    ) -> Hit? {
        let lower = min(lowerBound, upperBound)
        let upper = max(lowerBound, upperBound)
        let valid = candidates.filter { $0.time >= lower - 1e-9 && $0.time <= upper + 1e-9 }
        guard let nearest = valid.min(by: { lhs, rhs in
            let dl = abs(lhs.time - proposed)
            let dr = abs(rhs.time - proposed)
            if abs(dl - dr) > 1e-6 { return dl < dr }
            return priority(of: lhs.kind) < priority(of: rhs.kind)
        }) else {
            return nil
        }
        guard abs(nearest.time - proposed) <= threshold else { return nil }
        return Hit(time: nearest.time, kind: nearest.kind)
    }

    /// 兼容原有签名（只返回吸附时刻）。
    static func target(
        proposed: Double,
        lowerBound: Double,
        upperBound: Double,
        candidates: [Double],
        threshold: Double = Self.threshold
    ) -> Double? {
        hit(
            proposed: proposed,
            lowerBound: lowerBound,
            upperBound: upperBound,
            candidates: candidates.map { Candidate(time: $0, kind: .segmentEdge) },
            threshold: threshold
        )?.time
    }

    /// 跳到相邻转场：`direction > 0` 找下一个，`direction < 0` 找上一个。
    static func adjacentCut(
        from current: Double,
        direction: Int,
        cuts: [Double],
        epsilon: Double = 0.02
    ) -> Double? {
        let sorted = cuts.sorted()
        if direction > 0 {
            return sorted.first { $0 > current + epsilon }
        } else if direction < 0 {
            return sorted.last { $0 < current - epsilon }
        }
        return nil
    }

    private static func priority(of kind: SnapKind) -> Int {
        switch kind {
        case .sceneCut: return 0
        case .speechStart, .speechEnd: return 1
        case .segmentEdge: return 2
        case .playhead: return 3
        }
    }
}
