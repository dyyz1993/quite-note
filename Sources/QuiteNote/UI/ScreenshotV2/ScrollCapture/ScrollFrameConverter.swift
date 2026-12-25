import Foundation
import CoreGraphics

/// CGImage → 拼接器要的两样东西：灰度图（给偏移估计）和 RGBA 字节（往长图里写）。纯函数。
enum ScrollFrameConverter {

    /// 一次转换出灰度和 RGBA。两者尺寸必须一致（都等于 CGImage 的像素尺寸）。
    /// - Returns: nil 表示位图格式不对或画不出来
    static func convert(_ image: CGImage) -> (gray: GrayImage, rgba: [UInt8])? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }

        // 先统一画成 8 位 RGBA（premultipliedLast，不带 alpha 的字节序就是 R G B A）
        let stride = width * 4
        var rgba = [UInt8](repeating: 0, count: stride * height)
        let drew = rgba.withUnsafeMutableBytes { ptr -> Bool in
            guard let context = CGContext(
                data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }

        // 灰度：ITU-R BT.601 的亮度公式，和人眼感受一致。隔一列采样不合适（要逐像素），但可以只算一次
        var gray = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            let r = Int(rgba[i * 4]), g = Int(rgba[i * 4 + 1]), b = Int(rgba[i * 4 + 2])
            gray[i] = UInt8(clamping: (r * 299 + g * 587 + b * 114) / 1000)
        }
        return (GrayImage(width: width, height: height, pixels: gray), rgba)
    }
}
