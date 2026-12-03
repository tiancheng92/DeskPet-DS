import AppKit
import SwiftUI

/// Settings pane 6 「聊天与提醒」: the switches that used to live only in the menu-bar 「更多开关」
/// submenu, the DeepSeek key and the chat font size. State is mirrored from the app delegate
/// through `ExtensionLibrary` (see `ChatReminderToggle` and the hooks next to it).
struct ChatReminderSettingsPane: View {
    @ObservedObject var library: ExtensionLibrary

    private static let unavailable = "这个开关暂时只能在菜单栏「更多开关」里修改。"

    var body: some View {
        let hasKey = library.biliHasAPIKey?() ?? false
        let canScaleFont = library.onChatFontScaleChange != nil
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                DeskPetSettingsCard(title: "陪看与提醒", symbol: "bell.and.waves.left.and.right") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(ChatReminderToggle.allCases.enumerated()), id: \.element) { index, toggle in
                            if index > 0 { Divider() }
                            reminderRow(toggle)
                        }
                    }
                }

                DeskPetSettingsCard(title: "聊天字号", symbol: "textformat.size", badge: percent(library.chatFontScale)) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Text("小")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Slider(
                                value: Binding(get: { library.chatFontScale }, set: { scale in
                                    if !library.requestChatFontScale(scale) { library.feedback = "聊天字号暂时无法在这里调整。" }
                                }),
                                in: ExtensionLibrary.chatFontScaleRange,
                                step: 0.05
                            )
                            .accessibilityLabel("聊天字号")
                            .accessibilityValue(percent(library.chatFontScale))
                            .disabled(!canScaleFont)
                            Text("大")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Button("还原") {
                                if library.requestChatFontScale(1) { library.feedback = "聊天字号已还原为 100%。" }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!canScaleFont || library.chatFontScale == 1)
                        }
                        Text("示例：今天也要好好吃饭哦～")
                            .font(.system(size: NSFont.systemFontSize * library.chatFontScale))
                            .foregroundStyle(Color(nsColor: ChatPalette.ink))
                            .accessibilityHidden(true)
                        Text(canScaleFont
                             ? "调整聊天框里消息和输入框的文字大小（\(percent(ExtensionLibrary.chatFontScaleRange.lowerBound)) – \(percent(ExtensionLibrary.chatFontScaleRange.upperBound))）。"
                             : "聊天字号调节暂未开放。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                DeskPetSettingsCard(title: "DeepSeek 密钥", symbol: "key", badge: hasKey ? "已配置" : "未配置") {
                    HStack(spacing: 10) {
                        Text(hasKey ? "聊天、总结与刷 B 站都会使用这把密钥。" : "配置密钥后才能聊天、总结字幕和刷 B 站。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("设置 DeepSeek 密钥…") {
                            if let setKey = library.onSetDeepSeekKey { setKey() }
                            else { library.feedback = "请在菜单栏「更多开关 → 设置 DeepSeek 密钥…」中设置。" }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(nsColor: ChatPalette.ocean))
                        .controlSize(.small)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func reminderRow(_ toggle: ChatReminderToggle) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: toggle.symbol)
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: ChatPalette.ink))
                .frame(width: 18)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(toggle.title)
                    .font(.subheadline)
                Text(toggle.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(toggle.title, isOn: Binding(get: { library.chatReminder(toggle) }, set: { value in
                if library.requestChatReminder(toggle, value) {
                    library.feedback = (value ? "已开启「" : "已关闭「") + toggle.title + "」。"
                } else {
                    library.feedback = Self.unavailable
                }
            }))
            .labelsHidden()
            .toggleStyle(.switch)
            .accessibilityHint(toggle.subtitle)
        }
    }

    private func percent(_ scale: Double) -> String {
        "\(Int((scale * 100).rounded()))%"
    }
}
