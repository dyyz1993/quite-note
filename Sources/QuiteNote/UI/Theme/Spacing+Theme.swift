import SwiftUI

/// 间距单位为 4pt，数值直接取枚举的 rawValue。
enum ThemeSpacing: CGFloat {
    case px1 = 4
    case px2 = 8
    case px3 = 12
    case px4 = 16
    case h12 = 48

    static let border1 = CGFloat(1)
}

extension View {
    func padding(_ spacing: ThemeSpacing) -> some View {
        padding(spacing.rawValue)
    }
}
