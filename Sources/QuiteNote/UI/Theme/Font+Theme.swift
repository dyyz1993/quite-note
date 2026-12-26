import SwiftUI

extension Font {
    static let themeH1 = Font.system(size: 18, weight: .bold)
    static let themeH2 = Font.system(size: 16, weight: .semibold)
    static let themeH3 = Font.system(size: 14, weight: .medium)
    static let themeBody = Font.system(size: 13)
    static let themeCaption = Font.system(size: 11)
    static let themeCaptionSmall = Font.system(size: 10)
    static let themeCaptionTiny = Font.system(size: 8)
    static let themeMono = Font.system(size: 14, design: .monospaced)
    static let themeMono2 = Font.system(size: 12, design: .monospaced)
}

enum TextCase {
    case normal
    case uppercase
    case lowercase
}

extension View {
    // 保留现有重载，避免调用处改用 SwiftUI 自带的 textCase 或 fontWeight。
    func textCase(_ caseType: TextCase) -> some View {
        return self.modifier(TextCaseModifier(caseType: caseType))
    }

    func fontWeight(_ weight: Font.Weight) -> some View {
        return self.font(.system(size: 14, weight: weight))
    }
}

private struct TextCaseModifier: ViewModifier {
    let caseType: TextCase

    func body(content: Content) -> some View {
        // 现有样式保留原文字的大小写。
        content
    }
}
