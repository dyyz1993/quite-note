import SwiftUI

enum ThemeDuration: Double {
    case _200 = 0.2
    case _300 = 0.3
    case _500 = 0.5
}

extension Animation {
    static let spring = Animation.spring(response: 0.3, dampingFraction: 0.7, blendDuration: 0.0)
    static let spin = Animation.linear(duration: 1.0).repeatForever(autoreverses: false)
}

extension AnyTransition {
    static let slideRight = AnyTransition.move(edge: .trailing).combined(with: .opacity)
}
