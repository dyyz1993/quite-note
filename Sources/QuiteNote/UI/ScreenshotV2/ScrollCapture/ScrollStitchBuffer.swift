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

    /// 追加一块 RGBA 像素（`source` 是 `sourceStride` 字节一行、`rows` 行的连续内存）的前 `rows` 行。
    /// 用来把一帧 CGImage 的新增部分整块拷进来。
    mutating func appendRows(from source: UnsafeRawBufferPointer, sourceStride: Int, rows: Int) {
        guard rows > 0 else { return }
        ensureCapacity(height + rows)
        for r in 0..<rows {
            let dstStart = (height + r) * rowStride
            let srcStart = r * sourceStride
            guard srcStart + rowStride <= source.count, dstStart + rowStride <= bytes.count else { break }
            bytes.withUnsafeMutableBytes { dst in
                source.baseAddress!.advanced(by: srcStart).copyMemory(
                    to: dst.baseAddress!.advanced(by: dstStart), byteCount: rowStride)
            }
        }
        height += rows
    }

    /// 从末尾裁掉 `n` 行（不会缩容量）
    mutating func trimLastRows(_ n: Int) {
        height = max(0, height - n)
    }

    /// 取第 y 行（测试和诊断用）
    func row(_ y: Int) -> [UInt8] {
        let start = y * rowStride
        return Array(bytes[start..<(start + rowStride)])
    }

    /// 已写入部分的字节，row-major，每行 `rowStride` 字节，没有行尾填充
    var usedBytes: [UInt8] {
        Array(bytes[0..<(height * rowStride)])
    }

    /// 变成 CGImage。结束后调一次，中途不调（预览走缩略图，见 ScrollStitcher）
    func makeImage() -> CGImage? {
        guard height > 0, width > 0, channels == 4 else { return nil }
        let data = usedBytes
        let dataProvider = CGDataProvider(data: Data(data) as CFData)
        guard let provider = dataProvider else { return nil }
        return CGImage(
            width: width,
            height: height,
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
