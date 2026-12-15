import SwiftUI

// MARK: - Tailwind Color Mapping (Exact RGBA values from note.jsx)
//
// This file provides a complete mapping from Tailwind CSS color names to
// exact RGBA values used in the note.jsx React component, converted for SwiftUI.
//
// Usage:
//   Color.themeGray900    // Background color (bg-gray-900/90)
//   Color.themeBlue500    // Primary accent (blue-500)
//   Color.themePurple500  // AI summary color (purple-500)
//   Color.themeGreen500   // Success state (green-500)
//   Color.themeRed500     // Error state (red-500)
//   Color.themeYellow500  // Warning/hardware (yellow-500)

extension Color {
    // Gray Scale (Tailwind 900-100)
    static let themeDeepBlue = Color(red: 13/255, green: 17/255, blue: 28/255)    // #0D111C (深色背景)
    static let themeGray900 = Color(red: 17/255, green: 24/255, blue: 39/255)     // #111827 (bg-gray-900)
    static let themeGray800 = Color(red: 31/255, green: 41/255, blue: 55/255)     // #1F2937 (bg-gray-800)
    static let themeGray700 = Color(red: 55/255, green: 65/255, blue: 81/255)     // #374151 (bg-gray-700)
    static let themeGray600 = Color(red: 75/255, green: 85/255, blue: 99/255)     // #4B5563 (bg-gray-600)
    static let themeGray500 = Color(red: 107/255, green: 114/255, blue: 128/255)  // #6B7280 (text-gray-500)
    static let themeGray400 = Color(red: 156/255, green: 163/255, blue: 175/255)  // #9CA3AF (text-gray-400)
    static let themeGray300 = Color(red: 209/255, green: 213/255, blue: 221/255)  // #D1D5DB (text-gray-300)
    static let themeGray200 = Color(red: 229/255, green: 231/255, blue: 235/255)  // #E5E7EB (text-gray-200)
    static let themeGray100 = Color(red: 243/255, green: 244/255, blue: 246/255)  // #F3F4F6 (bg-gray-100)

    // Blue Scale (AI/交互色)
    static let themeBlue600 = Color(red: 37/255, green: 99/255, blue: 235/255)    // #2563EB (bg-blue-600)
    static let themeBlue500 = Color(red: 59/255, green: 130/255, blue: 246/255)   // #3B82F6 (blue-500)
    static let themeBlue400 = Color(red: 96/255, green: 165/255, blue: 250/255)   // #60A5FA (blue-400)
    static let themeBlue300 = Color(red: 147/255, green: 197/255, blue: 253/255)  // #93C5FD (blue-300)

    // Purple Scale (AI 总结)
    static let themePurple600 = Color(red: 147/255, green: 51/255, blue: 234/255) // #9333EA (purple-600)
    static let themePurple500 = Color(red: 168/255, green: 85/255, blue: 247/255) // #A855F7 (purple-500)
    static let themePurple400 = Color(red: 192/255, green: 132/255, blue: 252/255) // #C084FC (purple-400)
    static let themePurple300 = Color(red: 216/255, green: 180/255, blue: 254/255) // #D8B4FE (purple-300)

    // Green Scale (成功/确认)
    static let themeGreen900 = Color(red: 2/255, green: 44/255, blue: 22/255)     // #022C16 (自定义深绿)
    static let themeGreen600 = Color(red: 22/255, green: 163/255, blue: 74/255)   // #16A34A (green-600)
    static let themeGreen500 = Color(red: 34/255, green: 197/255, blue: 94/255)   // #22C55E (green-500)
    static let themeGreen400 = Color(red: 74/255, green: 222/255, blue: 128/255)  // #4ADE80 (green-400)
    static let themeGreen300 = Color(red: 132/255, green: 255/255, blue: 173/255) // #84FFAD (green-300)

    // Red Scale (错误/删除)
    static let themeRed600 = Color(red: 185/255, green: 28/255, blue: 28/255)     // #B91C1C (red-600)
    static let themeRed500 = Color(red: 239/255, green: 68/255, blue: 68/255)     // #EF4444 (red-500)
    static let themeRed400 = Color(red: 248/255, green: 113/255, blue: 113/255)   // #F87171 (red-400)
    static let themeRed300 = Color(red: 254/255, green: 172/255, blue: 172/255)   // #FEACAC (red-300)

    // Yellow Scale (警告/硬件)
    static let themeYellow600 = Color(red: 180/255, green: 83/255, blue: 9/255)   // #B45309 (yellow-600)
    static let themeYellow500 = Color(red: 234/255, green: 179/255, blue: 8/255)  // #EAB308 (yellow-500)
    static let themeYellow400 = Color(red: 250/255, green: 204/255, blue: 21/255) // #FACC15 (yellow-400)
    static let themeYellow300 = Color(red: 253/255, green: 230/255, blue: 138/255) // #FDE68A (yellow-300)

    // Orange Scale (便签专用)
    static let themeOrange600 = Color(red: 234/255, green: 88/255, blue: 12/255)   // #EA580C (orange-600)
    static let themeOrange500 = Color(red: 249/255, green: 115/255, blue: 22/255)  // #F97316 (orange-500)
    static let themeOrange400 = Color(red: 251/255, green: 146/255, blue: 60/255)  // #FB923C (orange-400)
    static let themeOrange300 = Color(red: 253/255, green: 186/255, blue: 116/255) // #FDBA74 (orange-300)

    // Transparent variants (Tailwind bg-white/5, border-white/10, etc.)
    static let themeWhite5  = Color.white.opacity(0.02)   // bg-white/5
    static let themeWhite10 = Color.white.opacity(0.04)   // bg-white/10
    static let themeWhite20 = Color.white.opacity(0.08)   // bg-white/20
    static let themeWhite30 = Color.white.opacity(0.12)   // bg-white/30
    static let themeWhite50 = Color.white.opacity(0.20)   // bg-white/50
    static let themeWhite80 = Color.white.opacity(0.32)   // bg-white/80
    static let themeWhite90 = Color.white.opacity(0.36)   // bg-white/90

    // Black transparent
    static let themeBlack20 = Color.black.opacity(0.20)   // bg-black/20
    static let themeBlack30 = Color.black.opacity(0.30)   // bg-black/30
    static let themeBlack40 = Color.black.opacity(0.40)   // bg-black/40
    static let themeBlack50 = Color.black.opacity(0.50)   // bg-black/50

    // Semantic colors (从 note.jsx 映射)
    static let themeBackground   = themeGray900          // bg-gray-900/90
    static let themeCard         = themeWhite5           // bg-white/5
    static let themeBorder       = themeWhite10          // border-white/10
    static let themeBorderSubtle = themeWhite5           // border-white/5 (subtle borders)
    static let themeItem         = themeWhite5           // bg-white/5 (items)
    static let themeHover        = themeWhite20          // hover:bg-white/10
    static let themeInput        = themeBlack40          // bg-black/40 (inputs)
    static let themePanel        = themeBlack20          // bg-black/20 (sidebars/panels)
    static let themeTextPrimary  = themeGray200          // text-gray-200
    static let themeTextSecondary = themeGray300         // text-gray-300 (提升对比度)
    static let themeTextTertiary  = themeGray400         // text-gray-400 (提升对比度)

    // MARK: - Shadow Colors

    /// 阴影颜色 - 轻阴影（卡片悬停）
    static let themeShadowLight = Color.black.opacity(0.1)

    /// 阴影颜色 - 中等阴影（卡片展开）
    static let themeShadowMedium = Color.black.opacity(0.2)

    /// 阴影颜色 - 重阴影（悬浮面板）
    static let themeShadowHeavy = Color.black.opacity(0.3)

    /// 阴影颜色 - 浮球阴影
    static let themeShadowBall = Color.black.opacity(0.4)

    /// 彩色阴影 - 蓝色发光（AI 处理中）
    static let themeShadowBlue = Color.themeBlue600.opacity(0.3)

    /// 彩色阴影 - 紫色发光（AI 总结）
    static let themeShadowPurple = Color.themePurple500.opacity(0.3)

    /// 彩色阴影 - 绿色发光（成功状态）
    static let themeShadowGreen = Color.themeGreen500.opacity(0.3)

    // MARK: - Interaction States

    /// 悬停状态 - 轻微高亮
    static let themeHoverLight = Color.white.opacity(0.05)

    /// 悬停状态 - 中等高亮
    static let themeHoverMedium = Color.white.opacity(0.1)

    /// 悬停状态 - 强烈高亮
    static let themeHoverStrong = Color.white.opacity(0.15)

    /// 选中状态 - 蓝色高亮
    static let themeSelected = Color.themeBlue600

    /// 激活状态 - 蓝色半透明
    static let themeActive = Color.themeBlue500.opacity(0.2)

    /// 禁用状态 - 低对比度
    static let themeDisabled = Color.themeGray500.opacity(0.5)

    /// 聚焦状态 - 边框高亮
    static let themeFocused = Color.themeBlue500.opacity(0.3)

    // MARK: - Overlay Toolbar（悬浮在截图/录屏内容上的工具条专用，2026-10-23 立）
    //
    // 截图工具栏/二级栏/录制控制条悬浮在任意壁纸上，可读性靠"双层玻璃底"保证：
    // 外层深色压暗 + 内层黑色提对比（两层叠加约等于 62% 黑，壁纸上白色图标可读）。
    // 此前各文件现场拼 Color.black.opacity(...) / themeShadowHeavy.opacity(...)，
    // 同一语义出现 3+ 种写法（2026-10-23 审计），一律收敛到这里的 token。

    /// Overlay 玻璃底 - 外层（压暗层，铺在内容之上）
    static let themeOverlayGlassOuter = Color.themeShadowHeavy.opacity(0.7)
    /// Overlay 玻璃底 - 内层（对比层，叠在压暗层之下）
    static let themeOverlayGlassInner = Color.black.opacity(0.4)
    /// Overlay 选中态底色（工具栏按钮选中时的蓝底，替代散落的 Color.blue / themeBlue500/600）
    static let themeOverlaySelected = Color.themeBlue600.opacity(0.8)
    /// Overlay 未选中图标色（50% 白）
    static let themeOverlayIconMuted = Color.white.opacity(0.5)
    /// Overlay 分隔线色（工具栏竖线/横线）
    static let themeOverlayDivider = Color.white.opacity(0.2)
    /// Overlay 主要文字色（带文字的按钮、状态行；压暗底上要全白才读得清。2026-12-10 录屏结果条起用）
    static let themeOverlayText = Color.white
    /// Overlay 次要文字色（文件名这类不抢眼的说明）
    static let themeOverlayTextMuted = Color.white.opacity(0.72)
    /// Overlay 未选中的文字按钮底色（比玻璃底再亮一层的 chip）
    static let themeOverlayChip = Color.white.opacity(0.10)

    // MARK: - Status Indicators

    /// 状态 - 空闲
    static let themeStatusIdle = Color.themeBlue400.opacity(0.7)

    /// 状态 - 加载中
    static let themeStatusLoading = Color.themePurple500

    /// 状态 - 成功
    static let themeStatusSuccess = Color.themeGreen500

    /// 状态 - 警告
    static let themeStatusWarning = Color.themeYellow500

    /// 状态 - 错误
    static let themeStatusError = Color.themeRed500

    /// 状态 - 处理中（半透明）
    static let themeStatusPending = Color.themePurple500.opacity(0.7)
}

// MARK: - AppKit Extension
extension NSColor {
    static var themeGray800: NSColor {
        return NSColor(red: 31/255, green: 41/255, blue: 55/255, alpha: 1.0)
    }

    static var themeGray400: NSColor {
        return NSColor(red: 156/255, green: 163/255, blue: 175/255, alpha: 1.0)
    }

    static var themeGray300: NSColor {
        return NSColor(red: 209/255, green: 213/255, blue: 221/255, alpha: 1.0)
    }

    static var themeTextPrimary: NSColor {
        // text-gray-200，与 SwiftUI 的 themeTextPrimary 同色
        return NSColor(red: 229/255, green: 231/255, blue: 235/255, alpha: 1.0)
    }

    static var themeTextSecondary: NSColor {
        return NSColor(red: 209/255, green: 213/255, blue: 221/255, alpha: 1.0)
    }

    static var themePurple400: NSColor {
        return NSColor(red: 192/255, green: 132/255, blue: 252/255, alpha: 1.0)
    }

    static var themeGreen400: NSColor {
        return NSColor(red: 74/255, green: 222/255, blue: 128/255, alpha: 1.0)
    }

    static var themeGreen600: NSColor {
        return NSColor(red: 22/255, green: 163/255, blue: 74/255, alpha: 1.0)
    }

    static var themeBlue500: NSColor {
        return NSColor(red: 59/255, green: 130/255, blue: 246/255, alpha: 1.0)
    }

    static var themeBackground: NSColor {
        return NSColor(red: 17/255, green: 24/255, blue: 39/255, alpha: 1.0)
    }

    /// 从十六进制字符串创建 NSColor
    convenience init?(hex: String) {
        var hexSanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        hexSanitized = hexSanitized.replacingOccurrences(of: "#", with: "")

        var rgb: UInt64 = 0
        let scanner = Scanner(string: hexSanitized)
        
        guard scanner.scanHexInt64(&rgb) else { return nil }

        let r, g, b, a: CGFloat
        let length = hexSanitized.count

        if length == 6 {
            r = CGFloat((rgb & 0xFF0000) >> 16) / 255.0
            g = CGFloat((rgb & 0x00FF00) >> 8) / 255.0
            b = CGFloat(rgb & 0x0000FF) / 255.0
            a = 1.0
        } else if length == 8 {
            r = CGFloat((rgb & 0xFF000000) >> 24) / 255.0
            g = CGFloat((rgb & 0x00FF0000) >> 16) / 255.0
            b = CGFloat((rgb & 0x0000FF00) >> 8) / 255.0
            a = CGFloat(rgb & 0x000000FF) / 255.0
        } else {
            return nil
        }

        self.init(red: r, green: g, blue: b, alpha: a)
    }
    
    /// 转换为十六进制字符串
    var hexString: String {
        guard let rgbColor = usingColorSpace(.sRGB) else {
            return "FFFFFF"
        }
        let r = Int(round(rgbColor.redComponent * 255))
        let g = Int(round(rgbColor.greenComponent * 255))
        let b = Int(round(rgbColor.blueComponent * 255))
        return String(format: "%02X%02X%02X", r, g, b)
    }
}