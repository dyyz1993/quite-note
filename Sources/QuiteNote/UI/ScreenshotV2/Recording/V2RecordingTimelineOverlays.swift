import SwiftUI

/// 快剪时间线的统一纵向布局度量（轨头与右侧轨道共用，避免错位；#240）。
enum RecordingTimelineMetrics {
    static let gutterWidth: CGFloat = 148
    static let rulerHeight: CGFloat = 16
    static let sceneBandHeight: CGFloat = 6
    static let thumbTop: CGFloat = rulerHeight + sceneBandHeight   // 22
    static let thumbHeight: CGFloat = 44
    static let visualHeight: CGFloat = thumbTop + thumbHeight      // 66
    static let laneHeight: CGFloat = 24
    static let laneStep: CGFloat = 26
    static let bottomPadding: CGFloat = 6

    static func laneTop(at index: Int) -> CGFloat {
        visualHeight + CGFloat(index) * laneStep + 1
    }

    static func totalHeight(audioCount: Int, hasDub: Bool, hasCaptions: Bool) -> CGFloat {
        visualHeight
            + CGFloat(audioCount) * laneStep
            + (hasDub ? laneStep : 0)
            + (hasCaptions ? laneStep : 0)
            + bottomPadding
    }
}

/// 左侧轨头单行：静音 + 音轨名 + 星标一键调响 + 可点百分比胶囊（点开 0–400% 音量弹层）。
struct RecordingLaneHeaderRow: View {
    let label: String
    let color: Color
    let recommendedBoostGain: Double
    let allowsBoost: Bool
    @Binding var state: AudioLaneState
    @Binding var isPopoverOpen: Bool
    let onCommitUndo: () -> Void

    private var percentage: Int {
        Int((state.volume * 100).rounded())
    }

    private var canBoost: Bool {
        allowsBoost && (state.isBoosted || recommendedBoostGain > 1.02)
    }

    var body: some View {
        HStack(spacing: 3) {
            Button(action: {
                onCommitUndo()
                state.muted.toggle()
            }) {
                LucideView(
                    name: state.muted ? .volumeX : .volume2,
                    size: 12,
                    color: state.muted ? Color.themeRed400 : color
                )
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("静音 / 恢复")

            Text(label)
                .font(.themeCaptionSmall)
                .foregroundColor(color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 0)

            if allowsBoost {
                Button(action: toggleBoost) {
                    LucideView(
                        name: .sparkles,
                        size: 11,
                        color: state.isBoosted ? .white : (canBoost ? color : .themeTextTertiary)
                    )
                    .frame(width: 20, height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(state.isBoosted ? Color.white.opacity(0.18) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canBoost)
                .opacity(canBoost ? 1 : 0.35)
                .help(boostHelpText)
            }

            Button(action: {
                if !isPopoverOpen { onCommitUndo() }
                isPopoverOpen.toggle()
            }) {
                Text("\(percentage)%")
                    .font(.themeCaptionSmall)
                    .monospacedDigit()
                    .foregroundColor(state.isBoosted ? Color.themeBlue300 : Color.themeTextPrimary)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 40, minHeight: 20)
                    .background(
                        Capsule().fill(
                            state.isBoosted
                                ? Color.themeBlue600.opacity(0.40)
                                : Color.white.opacity(0.09)
                        )
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("调节音量（0%–400%）")
            .popover(isPresented: $isPopoverOpen) {
                RecordingVolumePopover(
                    label: label,
                    recommendedBoostGain: recommendedBoostGain,
                    allowsBoost: allowsBoost,
                    state: $state
                )
            }
        }
        .padding(.horizontal, 6)
        .frame(width: RecordingTimelineMetrics.gutterWidth, height: RecordingTimelineMetrics.laneStep, alignment: .leading)
    }

    private var boostHelpText: String {
        if state.isBoosted {
            let prev = Int((state.volumeBeforeBoost * 100).rounded())
            return "已调响到 \(percentage)%，点一下回到 \(prev)%"
        }
        let target = Int((recommendedBoostGain * 100).rounded())
        return canBoost
            ? "一键调响：自动拉到约 \(target)%，带防破音软限幅"
            : "当前音量已足够清晰，无需一键调响"
    }

    private func toggleBoost() {
        onCommitUndo()
        if state.isBoosted {
            state.isBoosted = false
            state.volume = state.volumeBeforeBoost
        } else {
            state.volumeBeforeBoost = state.volume
            state.isBoosted = true
            state.volume = min(RecordingAudioBoost.maxVolume, max(1.0, recommendedBoostGain))
            state.softLimiter = true
        }
    }
}

/// 音量调节弹层：0%–400% 滑块 + 快捷档 + 防破音软限幅开关 + 导出说明。
struct RecordingVolumePopover: View {
    let label: String
    let recommendedBoostGain: Double
    let allowsBoost: Bool
    @Binding var state: AudioLaneState

    private let presets: [Double] = [1.0, 2.0, 3.0, 4.0]

    private var percentage: Int {
        Int((state.volume * 100).rounded())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(label)音量")
                    .font(.themeCaption)
                    .foregroundColor(.themeTextPrimary)
                Spacer()
                Text("\(percentage)%")
                    .font(.themeCaption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundColor(state.volume > 1.01 ? .themeBlue300 : .themeTextSecondary)
            }

            Slider(
                value: Binding(
                    get: { state.volume },
                    set: { newValue in
                        let rounded = (newValue * 10).rounded() / 10
                        state.volume = rounded
                        if state.isBoosted && abs(rounded - recommendedBoostGain) > 0.02 {
                            state.isBoosted = false
                        }
                    }
                ),
                in: 0...RecordingAudioBoost.maxVolume,
                step: 0.1
            )
            .frame(width: 210)

            HStack(spacing: 5) {
                ForEach(presets, id: \.self) { preset in
                    let active = abs(state.volume - preset) < 0.01
                    Button(action: {
                        state.volume = preset
                        state.isBoosted = allowsBoost && abs(preset - recommendedBoostGain) <= 0.02 && preset > 1.02
                    }) {
                        Text("\(Int(preset * 100))%")
                            .font(.themeCaptionSmall)
                            .monospacedDigit()
                            .foregroundColor(active ? .themeBlue300 : .themeTextSecondary)
                            .frame(maxWidth: .infinity, minHeight: 22)
                            .background(
                                Capsule().fill(active ? Color.themeBlue600.opacity(0.35) : Color.white.opacity(0.06))
                            )
                            .overlay(
                                Capsule().stroke(
                                    active ? Color.themeBlue500.opacity(0.75) : Color.white.opacity(0.12),
                                    lineWidth: 1
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Toggle(isOn: $state.softLimiter) {
                Text("防破音软限幅")
                    .font(.themeCaptionSmall)
                    .foregroundColor(state.volume > 1.01 ? .themeTextPrimary : .themeTextTertiary)
            }
            .toggleStyle(.checkbox)
            .disabled(state.volume <= 1.01)

            Text(exportNote)
                .font(.themeCaptionSmall)
                .foregroundColor(.themeTextTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 236)
        .background(Color.themeGray900)
    }

    private var exportNote: String {
        if abs(state.volume - 1.0) <= 0.01 {
            return "100% 时导出走直通，不重新编码"
        }
        if state.volume < 1.0 {
            return "非 100% 音量导出将重新编码（稍慢）"
        }
        if state.softLimiter {
            return "超过 100% 导出将重编码，峰值由软限幅压住防破音"
        }
        return "超过 100% 且未开软限幅，过响段落可能破音"
    }
}

/// 画面转场标记带 + 贯穿淡黄竖线 + 刻度尺小菱形（点击跳转，命中吸附时高亮）。
struct RecordingSceneMarkersOverlay: View {
    let sceneCuts: [Double]
    let zoom: Double
    let totalHeight: CGFloat
    let highlightedTime: Double?
    let onSeek: (Double) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 6pt 标记带底色（刻度尺与缩略图之间）
            Rectangle()
                .fill(Color.white.opacity(0.05))
                .frame(height: RecordingTimelineMetrics.sceneBandHeight)
                .offset(y: RecordingTimelineMetrics.rulerHeight)
                .allowsHitTesting(false)

            ForEach(sceneCuts, id: \.self) { cut in
                let isHit = highlightedTime.map { abs($0 - cut) < 0.005 } ?? false
                let x = CGFloat(cut * zoom)

                // 贯穿竖线（从标记带底到时间线底部）
                Rectangle()
                    .fill(isHit ? Color.themeYellow400 : Color.themeYellow500.opacity(0.55))
                    .frame(width: isHit ? 1.5 : 1, height: max(0, totalHeight - RecordingTimelineMetrics.rulerHeight))
                    .shadow(color: isHit ? Color.themeYellow400.opacity(0.9) : .clear, radius: 4)
                    .offset(x: x - (isHit ? 0.75 : 0.5), y: RecordingTimelineMetrics.rulerHeight)
                    .allowsHitTesting(false)

                // 标记带里的 2×6pt 刻度
                Rectangle()
                    .fill(isHit ? Color.themeYellow400 : Color.themeYellow500)
                    .frame(width: isHit ? 4 : 2, height: RecordingTimelineMetrics.sceneBandHeight)
                    .offset(x: x - (isHit ? 2 : 1), y: RecordingTimelineMetrics.rulerHeight)
                    .allowsHitTesting(false)

                // 刻度尺内的黄色菱形（点击跳转到转场点）
                Rectangle()
                    .fill(isHit ? Color.themeYellow400 : Color.themeYellow500)
                    .frame(width: isHit ? 9 : 6.5, height: isHit ? 9 : 6.5)
                    .rotationEffect(.degrees(45))
                    .frame(width: 14, height: RecordingTimelineMetrics.thumbTop)
                    .contentShape(Rectangle())
                    .onTapGesture { onSeek(cut) }
                    .help(String(format: "转场 %.1f 秒 · 点击跳转", cut))
                    .offset(x: x - 7, y: 0)
            }
        }
    }
}

/// 音轨顶部的「开口 / 停顿」边界刻度（点击跳转，命中吸附时拉高高亮）。
struct RecordingVoiceMarkersOverlay: View {
    let waveforms: [V2RecordingAssetInfo.WaveformTrack]
    let zoom: Double
    let highlightedHit: V2RecordingSnap.Hit?
    let onSeek: (Double) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(waveforms.indices, id: \.self) { laneIndex in
                let lane = waveforms[laneIndex]
                let topY = RecordingTimelineMetrics.laneTop(at: laneIndex)
                ForEach(lane.voiceMarkers) { marker in
                    let isHit: Bool = {
                        guard let hit = highlightedHit else { return false }
                        let kindMatch = (marker.kind == .start && hit.kind == .speechStart)
                            || (marker.kind == .end && hit.kind == .speechEnd)
                        return kindMatch && abs(hit.time - marker.time) < 0.005
                    }()
                    let x = CGFloat(marker.time * zoom)

                    Rectangle()
                        .fill(isHit ? Color.themePurple300 : lane.color)
                        .frame(width: isHit ? 3 : 2, height: isHit ? RecordingTimelineMetrics.laneHeight : 7)
                        .shadow(color: isHit ? lane.color.opacity(0.9) : .clear, radius: 4)
                        .frame(width: 12, height: RecordingTimelineMetrics.laneHeight, alignment: .top)
                        .contentShape(Rectangle())
                        .onTapGesture { onSeek(marker.time) }
                        .help(String(format: "%@ %.1f 秒 · 点击跳转", marker.kind.label, marker.time))
                        .offset(x: x - 6, y: topY - 1)
                }
            }
        }
    }
}

/// 真实电平波形画布：高度 = 真实 RMS × 音量；静音段压暗；超 1.0 峰值开软限幅画白帽、关限幅画红尖预警（#240）。
struct RecordingWaveformCanvas: View {
    let values: [Float]
    let speechRanges: [ClosedRange<Double>]
    let duration: Double
    let volume: Double
    let muted: Bool
    let softLimiter: Bool
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard !values.isEmpty else { return }
            let barWidth = size.width / CGFloat(values.count)
            let centerY = size.height / 2
            let maxHalf = size.height * 0.46
            let baseOpacity = muted ? 0.15 : (0.35 + 0.65 * min(1.0, volume))
            let hasSpeechSplit = !speechRanges.isEmpty && duration > 0
            let bucketDur = hasSpeechSplit ? duration / Double(values.count) : 0

            for (i, v) in values.enumerated() {
                let scaled = max(0, Double(v) * volume)
                let clamped = min(1.0, scaled)
                let halfHeight = max(0.9, CGFloat(clamped) * maxHalf)
                let width = max(0.8, barWidth - 0.6)
                let x = CGFloat(i) * barWidth

                let voiced: Bool
                if hasSpeechSplit {
                    let mid = (Double(i) + 0.5) * bucketDur
                    voiced = RecordingAudioBoost.isVoiced(at: mid, in: speechRanges)
                } else {
                    voiced = true
                }
                let alpha = baseOpacity * (voiced ? 1.0 : 0.22)
                let fill = color.opacity(alpha)

                let top = CGRect(x: x, y: centerY - halfHeight, width: width, height: halfHeight)
                let bottom = CGRect(x: x, y: centerY, width: width, height: halfHeight)
                context.fill(Path(roundedRect: top, cornerRadius: 0.8), with: .color(fill))
                context.fill(Path(roundedRect: bottom, cornerRadius: 0.8), with: .color(fill))

                if !muted && scaled > 1.0 && halfHeight > 2.5 {
                    let tip = min(3.0, halfHeight)
                    let tipColor = softLimiter
                        ? Color.white.opacity(0.88)
                        : Color.themeRed400.opacity(0.95)
                    context.fill(Path(CGRect(x: x, y: centerY - halfHeight, width: width, height: tip)), with: .color(tipColor))
                    context.fill(Path(CGRect(x: x, y: centerY + halfHeight - tip, width: width, height: tip)), with: .color(tipColor))
                }
            }

            context.fill(
                Path(CGRect(x: 0, y: centerY - 0.5, width: size.width, height: 1)),
                with: .color(color.opacity(min(0.85, baseOpacity + 0.1)))
            )
        }
    }
}
