import SwiftUI

/// 设置页和截图窗口共用控件，文案、尺寸和操作由各自的入口提供。
struct FeedbackKindPicker: View {
    @Binding var selection: FeedbackKind

    var body: some View {
        HStack(spacing: 8) {
            ForEach(FeedbackKind.allCases) { kind in
                Button {
                    selection = kind
                } label: {
                    Text(kind.label)
                        .font(.themeCaption)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selection == kind ? Color.themeBlue600 : Color.themeInput)
                .cornerRadius(8)
                .foregroundColor(selection == kind ? .white : .themeTextSecondary)
                .buttonStyle(.plain)
                .pointingHandCursor()
            }
            Spacer()
        }
    }
}

struct FeedbackTextEditor: View {
    @Binding var text: String
    let placeholder: LocalizedStringKey
    let minHeight: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.themeBody)
                .foregroundColor(.themeTextPrimary)
                .scrollContentBackground(.hidden)
                .background(Color.themeInput)
                .cornerRadius(8)
                .frame(minHeight: minHeight)
            if text.isEmpty {
                Text(placeholder)
                    .font(.themeBody)
                    .foregroundColor(.themeTextTertiary)
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct FeedbackContactField: View {
    @Binding var contact: String
    let placeholder: LocalizedStringKey

    var body: some View {
        TextField(placeholder, text: $contact)
            .font(.themeBody)
            .foregroundColor(.themeTextPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.themeInput)
            .cornerRadius(8)
    }
}

struct FeedbackRemoveAttachmentButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("✕")
                .font(.themeCaption)
                .foregroundColor(.themeTextTertiary)
                .frame(width: 24, height: 24)
                .background(Color.themeHoverLight)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }
}

struct FeedbackSuccessBanner: View {
    let id: Int
    let padding: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            Text("✅")
            Text("已收到，感谢反馈！（编号 #\(id)）")
                .font(.themeBody)
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.themeGreen600.opacity(0.15))
        .cornerRadius(8)
        .foregroundColor(.themeGreen400)
    }
}

struct FeedbackSubmitLabel: View {
    let sending: Bool
    let spacing: CGFloat
    let iconSize: CGFloat

    var body: some View {
        HStack(spacing: spacing) {
            if sending {
                ProgressView()
                    .controlSize(.small)
            } else {
                LucideView(name: .upload, size: iconSize, color: .white)
            }
            Text(sending ? "发送中…" : "发送反馈")
        }
    }
}
