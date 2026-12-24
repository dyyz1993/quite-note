import Foundation
import CoreGraphics

/// 8 位灰度位图：滚动拼接所有比对的输入。
///
/// 截帧进来是 BGRA，先降成灰度再比对——彩色信息对「滚了多少」没有帮助，
/// 灰度让每帧的数据量和逐像素比对的成本都降到 1/4。
struct GrayImage {
    let width: Int
    let height: Int
    /// row-major，`pixels[y * width + x]`
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// 均匀空白图
    static func blank(width: Int, height: Int, value: UInt8 = 0) -> GrayImage {
        GrayImage(width: width, height: height, pixels: [UInt8](repeating: value, count: width * height))
    }
}
