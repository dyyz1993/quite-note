import Foundation
import CoreGraphics

/// 长图缓冲：一条按需扩容的像素带，只在末尾追加。
///
/// ScrollSnap 的做法是每来一帧就新建一张更高的图把旧的整个重画一遍（O(n²)，10000px 的长图
/// 到后期每帧要拷几十 MB）。这里换成一块连续缓冲：追加只是 memcpy，容量不够时 1.5 倍扩容
/// 拷一次（wayscrollshot 的做法）。
///
/// `channels` 是每像素字节数（RGBA = 4）。不绑定像素格式，由调用方决定怎么往里写。
struct ScrollStitchBuffer {

    let width: Int
    let channels: Int
    /// 已写入的行数
    private(set) var height = 0
    /// 当前容量（行）
    private(set) var capacity: Int
    private var bytes: [UInt8]
    /// 累计扩容次数，诊断用
    private(set) var growthCount = 0

    init(width: Int, channels: Int, initialCapacity: Int) {
        self.width = max(1, width)
        self.channels = max(1, channels)
        self.capacity = max(1, initialCapacity)
        self.bytes = [UInt8](repeating: 0, count: self.width * self.channels * self.capacity)
    }

    var rowStride: Int { width * channels }

    /// 追加一行。`row.count` 必须等于 `width * channels`
    mutating func append(_ row: [UInt8]) {
        precondition(row.count == rowStride, "行长度 \(row.count) 和缓冲 \(rowStride) 不一致")
        ensureCapacity(height + 1)
        let start = height * rowStride
        bytes.replaceSubrange(start..<(start + rowStride), with: row)
        height += 1
    }

    /// 从末尾裁掉 `n` 行（不会缩容量）
    mutating func trimLastRows(_ n: Int) {
        height = max(0, height - n)
    }

    /// 取第 y 行（测试和诊断用）
    func row(_ y: Int) -> [UInt8] {
        Array(rowSlice(y))
    }

    /// 第 y 行的字节（不拷贝）。预览缩略图直接从这里抽行，不必先把整张长图拷一遍
    func rowSlice(_ y: Int) -> ArraySlice<UInt8> {
        let start = y * rowStride
        return bytes[start..<(start + rowStride)]
    }

    /// 已写入部分的字节，row-major，每行 `rowStride` 字节，没有行尾填充
    var usedBytes: [UInt8] {
        Array(bytes[0..<(height * rowStride)])
    }

    /// 变成 CGImage。结束后调一次，中途不调（预览走缩略图，见 ScrollStitcher）。
    /// 数据只拷一次（CFData 构造时）：以前先 `usedBytes` 再 `Array` 再 `Data`，
    /// 接近像素上限的长图（约 512MB）要拷三遍（2026-12-24 发布前审查实锤）
    func makeImage() -> CGImage? {
        let rows = height
        guard rows > 0, width > 0, channels == 4 else { return nil }
        let byteCount = rows * rowStride
        let data = bytes.withUnsafeBufferPointer { buffer in
            CFDataCreate(nil, buffer.baseAddress, byteCount)
        }
        guard let data, let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: width,
            height: rows,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowStride,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    // MARK: - 扩容

    private mutating func ensureCapacity(_ needed: Int) {
        guard needed > capacity else { return }
        var newCapacity = capacity
        while newCapacity < needed {
            newCapacity = max(newCapacity + 1, Int(Double(newCapacity) * 1.5))
        }
        bytes.append(contentsOf: [UInt8](repeating: 0, count: (newCapacity - capacity) * rowStride))
        capacity = newCapacity
        growthCount += 1
    }
}
