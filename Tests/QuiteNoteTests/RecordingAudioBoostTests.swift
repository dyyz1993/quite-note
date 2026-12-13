import AVFoundation
import CoreMedia
import XCTest
@testable import QuiteNote

final class RecordingAudioBoostTests: XCTestCase {

    private var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuiteNote-AudioBoostTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: work)
    }

    func testQuietSpeechYieldsVoiceRangesMarkersAndBoostRecommendation() {
        // 24 秒、240 桶（每桶 0.1s）：两段小声说话（2.0–7.0s、11.0–17.0s，RMS 0.25），其余近静音（0.002）
        var buckets = [Float](repeating: 0.002, count: 240)
        for i in 20..<70 { buckets[i] = 0.25 }
        for i in 110..<170 { buckets[i] = 0.25 }

        let result = RecordingAudioBoost.analyze(bucketRMS: buckets, duration: 24.0)
        XCTAssertEqual(result.speechRanges.count, 2)
        XCTAssertEqual(result.speechRanges[0].lowerBound, 2.0, accuracy: 0.15)
        XCTAssertEqual(result.speechRanges[0].upperBound, 7.0, accuracy: 0.15)
        XCTAssertEqual(result.speechRanges[1].lowerBound, 11.0, accuracy: 0.15)
        XCTAssertEqual(result.speechRanges[1].upperBound, 17.0, accuracy: 0.15)
        XCTAssertEqual(result.voiceMarkers.count, 4, "两段说话应产出 2 个开口 + 2 个停顿刻度")
        XCTAssertEqual(result.voiceMarkers.map(\.kind), [.start, .end, .start, .end])
        // 0.85 / 0.25 = 3.40
        XCTAssertEqual(result.recommendedBoostGain, 3.40, accuracy: 0.05)
    }

    func testNearSilentTrackDoesNotBoostBackgroundNoise() {
        let buckets = [Float](repeating: 0.001, count: 240)
        let result = RecordingAudioBoost.analyze(bucketRMS: buckets, duration: 10.0)
        XCTAssertEqual(result.recommendedBoostGain, 1.0)
        XCTAssertTrue(result.speechRanges.isEmpty)
        XCTAssertTrue(result.voiceMarkers.isEmpty)
    }

    func testContinuousMusicProducesNoFakeVoiceMarkers() {
        // 连续均匀背景声，几乎无静音
        let buckets = (0..<240).map { i in Float(0.35 + 0.05 * sin(Double(i) * 0.2)) }
        let result = RecordingAudioBoost.analyze(bucketRMS: buckets, duration: 12.0)
        XCTAssertTrue(result.voiceMarkers.isEmpty, "持续有声的背景轨不应打满假开口/停顿刻度")
        XCTAssertGreaterThan(result.recommendedBoostGain, 1.8)
    }

    func testShortGapMergedAndBriefClickFiltered() {
        // 10 秒 100 桶（每桶 0.1s）：
        // - 0.5s 处 0.1s 敲键杂音（< 0.15s，应过滤）
        // - 3.0–5.0s + 5.2–7.0s 中间只隔 0.2s 换气（< 0.25s，应合并为一段）
        var buckets = [Float](repeating: 0.002, count: 100)
        buckets[5] = 0.40
        for i in 30..<50 { buckets[i] = 0.30 }
        for i in 52..<70 { buckets[i] = 0.30 }

        let result = RecordingAudioBoost.analyze(bucketRMS: buckets, duration: 10.0)
        XCTAssertEqual(result.speechRanges.count, 1, "短杂音应过滤、短换气间隙应合并")
        XCTAssertEqual(result.speechRanges[0].lowerBound, 3.0, accuracy: 0.15)
        XCTAssertEqual(result.speechRanges[0].upperBound, 7.0, accuracy: 0.15)
    }

    func testSoftLimitPreservesLinearRegionAndCapsPeaksSymmetrically() {
        XCTAssertEqual(RecordingAudioBoost.softLimit(0.5), 0.5, accuracy: 1e-6)
        XCTAssertEqual(RecordingAudioBoost.softLimit(-0.78), -0.78, accuracy: 1e-6)
        let limited = RecordingAudioBoost.softLimit(3.0)
        XCTAssertGreaterThan(limited, 0.88)
        XCTAssertLessThanOrEqual(limited, RecordingAudioBoost.softLimitCeiling)
        XCTAssertEqual(RecordingAudioBoost.softLimit(-3.0), -limited, accuracy: 1e-6)
    }

    func testAudioMixExportAmplifiesQuietAudio4xAndSoftLimitsLoudAudio() async throws {
        let lowURL = work.appendingPathComponent("low.wav")
        let hotURL = work.appendingPathComponent("hot.wav")
        try writeSineWAV(url: lowURL, amplitude: 0.12, seconds: 0.4)
        try writeSineWAV(url: hotURL, amplitude: 0.70, seconds: 0.4)

        // 100% 音量返回 nil（确保主流程走直通不重编码）
        let compCheck = AVMutableComposition()
        let trCheck = try XCTUnwrap(compCheck.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        XCTAssertNil(RecordingAudioBoost.makeAudioMixParameters(track: trCheck, volume: 1.0, softLimiter: true, duration: 0.4))

        // 小声 × 4.0（开软限幅）→ 峰值约 0.48（完整 4 倍线性放大）
        let lowPeak = try await exportPeak(inputURL: lowURL, volume: 4.0, softLimiter: true)
        XCTAssertEqual(lowPeak, 0.48, accuracy: 0.04, "小声信号应线性放大约 4 倍")

        // 响声 × 4.0（开软限幅 vs 关软限幅）→ 开限幅留 AAC 余量压在 0.98 以下，关限幅顶到满幅削波
        let hotLimited = try await exportPeak(inputURL: hotURL, volume: 4.0, softLimiter: true)
        let hotUnclipped = try await exportPeak(inputURL: hotURL, volume: 4.0, softLimiter: false)
        XCTAssertLessThan(hotLimited, 0.98, "开启软限幅应把过载峰值（含 AAC 重建过冲）压在安全范围内")
        XCTAssertGreaterThan(hotLimited, 0.85, "开启软限幅仍应显著高于原声 0.70")
        XCTAssertGreaterThan(hotUnclipped, hotLimited, "关闭软限幅会直接削波顶满")
    }

    // MARK: - 辅助

    private func writeSineWAV(url: URL, amplitude: Double, seconds: Double) throws {
        let sr = 48_000
        let count = Int(Double(sr) * seconds)
        var pcm = Data(capacity: count * 2)
        for i in 0..<count {
            let v = Int16(max(-32767, min(32767, amplitude * 32767.0 * sin(2 * .pi * 440 * Double(i) / Double(sr)))))
            var le = v.littleEndian
            pcm.append(Data(bytes: &le, count: 2))
        }
        var header = Data()
        func appendU32(_ v: UInt32) { var le = v.littleEndian; header.append(Data(bytes: &le, count: 4)) }
        func appendU16(_ v: UInt16) { var le = v.littleEndian; header.append(Data(bytes: &le, count: 2)) }
        header.append("RIFF".data(using: .ascii)!)
        appendU32(UInt32(36 + pcm.count))
        header.append("WAVEfmt ".data(using: .ascii)!)
        appendU32(16); appendU16(1); appendU16(1)
        appendU32(UInt32(sr)); appendU32(UInt32(sr * 2)); appendU16(2); appendU16(16)
        header.append("data".data(using: .ascii)!)
        appendU32(UInt32(pcm.count))
        header.append(pcm)
        try header.write(to: url)
    }

    private func exportPeak(inputURL: URL, volume: Double, softLimiter: Bool) async throws -> Double {
        let asset = AVURLAsset(url: inputURL)
        let duration = try await asset.load(.duration)
        let loadedTracks = try await asset.loadTracks(withMediaType: .audio)
        let src = try XCTUnwrap(loadedTracks.first)
        let comp = AVMutableComposition()
        let tr = try XCTUnwrap(comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        try tr.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: src, at: .zero)

        let mix = AVMutableAudioMix()
        if let p = RecordingAudioBoost.makeAudioMixParameters(
            track: tr, volume: volume, softLimiter: softLimiter, duration: duration.seconds) {
            mix.inputParameters = [p]
        }

        let outURL = work.appendingPathComponent("out-\(UUID().uuidString).m4a")
        let exp = try XCTUnwrap(AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetAppleM4A))
        exp.outputURL = outURL
        exp.outputFileType = .m4a
        exp.audioMix = mix
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            exp.exportAsynchronously { cont.resume() }
        }
        XCTAssertEqual(exp.status, .completed, "导出失败：\(exp.error?.localizedDescription ?? "")")

        let outAsset = AVURLAsset(url: outURL)
        let outTracks = try await outAsset.loadTracks(withMediaType: .audio)
        let outTrack = try XCTUnwrap(outTracks.first)
        let reader = try AVAssetReader(asset: outAsset)
        let output = AVAssetReaderTrackOutput(track: outTrack, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVNumberOfChannelsKey: 1,
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var peak = 0.0
        while let sb = output.copyNextSampleBuffer(), let bb = CMSampleBufferGetDataBuffer(sb) {
            let len = CMBlockBufferGetDataLength(bb)
            var data = Data(count: len)
            data.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress {
                    _ = CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: len, destination: base)
                }
            }
            data.withUnsafeBytes { raw in
                for sample in raw.bindMemory(to: Int16.self) {
                    peak = max(peak, abs(Double(sample)) / 32768.0)
                }
            }
        }
        return peak
    }
}
