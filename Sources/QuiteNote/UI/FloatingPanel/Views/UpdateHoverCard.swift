//
//  UpdateHoverCard.swift
//  QuiteNote
//
//  顶栏更新按钮的悬停卡：新版本 + 当前版本 + 变更说明（appcast 条目内嵌的文本）。
//  替代 Sparkle 标准弹窗里那块网页视图——后台发现新版时不弹窗打扰，指针停到
//  顶栏按钮上就能看到全部信息，点击按钮开始更新。
//

import SwiftUI

/// 顶栏更新按钮的悬停卡。发现新版时（后台检查、未下载）显示版本与变更说明。
struct UpdateHoverCard: View {
    let currentVersion: String
    let availableVersion: String
    /// appcast 条目内嵌的变更说明（markdown 纯文本，原样展示）
    let notes: String?
    /// 下载 / 安装进行中时不显示这张卡（顶栏按钮自己会变成进度环）
    let busy: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("新版本 \(availableVersion) 可用")
                    .font(.themeBody.weight(.semibold))
                    .foregroundColor(.themeTextPrimary)
                Spacer()
            }
            Text("当前版本 \(currentVersion)")
                .font(.themeCaption)
                .foregroundColor(.themeTextSecondary)

            Divider().background(Color.themeBorderSubtle)

            if busy {
                Text("更新已开始，进度见顶栏按钮")
                    .font(.themeCaption)
                    .foregroundColor(.themeTextTertiary)
            } else if let notes, !notes.isEmpty {
                ScrollView {
                    Text(notes)
                        .font(.themeCaption)
                        .foregroundColor(.themeTextSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
            } else {
                Text("变更说明见 GitHub Release 页")
                    .font(.themeCaption)
                    .foregroundColor(.themeTextTertiary)
            }

            Divider().background(Color.themeBorderSubtle)

            Text("点击上方图标开始更新")
                .font(.themeCaptionSmall)
                .foregroundColor(.themeTextTertiary)
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .background(Color.themeBackground.opacity(0.98))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.themeBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.35), radius: 10, y: 4)
    }
}
