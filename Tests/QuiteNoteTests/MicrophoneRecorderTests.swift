import AVFoundation
import XCTest
@testable import QuiteNote

/// 麦克风采集器的格式转换（#227：设备的采样率 / 声道数 ≠ 成片要的 48k 单声道）：设备的采样率 / 声道数和成片要的 48k 单声道不一样时，转出来的包要对。
/// 不碰麦克风：输入是自己造的 PCM 包。
final class MicrophoneRecorderTests: XCTestCase {

    private let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!

    /// 硬件那种格式的包：交错 / 非交错都能造，填一路正弦波
    private func stereoBuffer(sampleRate: Double, frames: UInt32, phase: inout Double) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let left = buffer.floatChannelData![0]
        let right = buffer.floatChannelData![1]
        for i in 0..<Int(frames) {
            left[i] = Float(sin(phase) * 0.25)
            right[i] = Float(sin(phase) * 0.25)
            phase += 2 * Double.pi * 440 / sampleRate
        }
        return buffer
    }

    /// 设备是 44.1k 双声道（测试机的内置麦克风）：转出来是 48k 单声道，总帧数对得上，声音还在
    func testConvertsHardwareFormatTo48kMono() throws {
        let hardware = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: false)!
        let converter = try XCTUnwrap(AVAudioConverter(from: hardware, to: target))

        var phase = 0.0
        var outputFrames = 0
        var last: AVAudioPCMBuffer?
        for _ in 0..<20 {                       // 20 包 × 4410 帧 = 2 秒
            let buffer = stereoBuffer(sampleRate: 44_100, frames: 4410, phase: &phase)
            let converted = try XCTUnwrap(V2MicrophoneRecorder.convert(buffer, using: converter))
            XCTAssertEqual(converted.format.sampleRate, 48_000)
            XCTAssertEqual(converted.format.channelCount, 1)
            outputFrames += Int(converted.frameLength)
            last = converted
        }
        // 2 秒 @48k = 96000 帧；转换器手里可能还攒着不到一包的尾巴
        XCTAssertEqual(Double(outputFrames), 96_000, accuracy: 4_810)
        let channel = try XCTUnwrap(last?.floatChannelData?[0])
        let rms = sqrt((0..<Int(last!.frameLength)).map { channel[$0] * channel[$0] }.reduce(0, +) / Float(last!.frameLength))
        XCTAssertEqual(rms, 0.25 / 2 * sqrt(2), accuracy: 0.05, "双声道各 0.25 的正弦波混成单声道以后的有效值")
    }

    /// 格式本来就一样：原样返回，不拷贝
    func testSameFormatIsReturnedAsIs() throws {
        let converter = try XCTUnwrap(AVAudioConverter(from: target, to: target))
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        buffer.frameLength = 1024
        buffer.floatChannelData![0][0] = 0.5
        let converted = try XCTUnwrap(V2MicrophoneRecorder.convert(buffer, using: converter))
        XCTAssertTrue(converted === buffer)
        XCTAssertEqual(converted.frameLength, 1024)
    }

    /// 空包丢掉，不喂给转换器
    func testEmptyBufferIsDropped() throws {
        let converter = try XCTUnwrap(AVAudioConverter(from: target, to: target))
        let buffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 1024)!
        buffer.frameLength = 0
        XCTAssertNil(V2MicrophoneRecorder.convert(buffer, using: converter))
    }
}
