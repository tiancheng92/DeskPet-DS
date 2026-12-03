import AppKit
import SwiftUI

// MARK: - Settings Tab Draft & Pane (Zero @State)

@MainActor
final class BiliSettingsDraft: ObservableObject {
    @Published var keywordsInput: String = ""
    @Published var personaInput: String = ""
    @Published var dmUIDInput: String = ""
    @Published var mentionInput: String = ""
    @Published var newSlotHour: Int = 8
    @Published var newSlotMinute: Int = 30
    @Published var confirmClearHistory = false
    @Published var loadedOnce = false

    func sync(from config: BiliScrollConfig) {
        keywordsInput = config.keywordsText
        personaInput = config.customPersona
        dmUIDInput = config.dmReceiverUID
        mentionInput = config.commentMentionName
        loadedOnce = true
    }
}

struct BiliScrollSettingsPane: View {
    @ObservedObject var manager: BiliScrollManager
    @ObservedObject var draft: BiliSettingsDraft

    let hasAPIKey: () -> Bool
    let onRunToggle: () -> Void
    let onOpenWall: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                accountAndRunCard
                scheduleCard
                preferenceCard
                interactionAndDiagnosticsCard
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
        }
        .onAppear {
            if !draft.loadedOnce { draft.sync(from: manager.config) }
        }
    }

    // MARK: Card 1 - Account & Quick Actions

    private var accountAndRunCard: some View {
        DeskPetSettingsCard(
            title: "B 站账号与立即执行",
            symbol: "person.crop.circle.badge.checkmark",
            badge: manager.isLoggedIn ? "已登录" : "未登录"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: manager.isLoggedIn ? "checkmark.seal.fill" : "person.crop.circle.badge.questionmark")
                        .foregroundStyle(manager.isLoggedIn ? .green : .secondary)
                    Text(manager.accountDisplayLabel)
                        .font(.subheadline)
                        .lineLimit(1)
                    Spacer()
                }

                HStack(spacing: 8) {
                    Button(manager.isRunning ? "停止本轮" : "现在刷一轮") {
                        onRunToggle()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(nsColor: manager.isRunning ? DeskPetTheme.Palette.warningBadge : ChatPalette.ocean))

                    Button("视频墙") { onOpenWall() }
                        .buttonStyle(.bordered)

                    Button(manager.isPollingQR ? "刷新二维码" : (manager.isLoggedIn ? "重新扫码" : "扫码登录")) {
                        manager.startQRLogin()
                    }
                    .buttonStyle(.bordered)

                    if manager.isLoggedIn {
                        Button("校验") { manager.verifyLogin() }
                            .buttonStyle(.bordered)
                        Button("退出") { manager.logout() }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                    if manager.isPollingQR {
                        Button("取消") { manager.cancelQRLogin() }
                            .buttonStyle(.borderless)
                    }
                }
                .controlSize(.small)

                if manager.qrImage != nil || !manager.qrStatusText.isEmpty {
                    HStack(alignment: .center, spacing: 12) {
                        if let qr = manager.qrImage {
                            Image(nsImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 118, height: 118)
                                .padding(6)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm))
                                .overlay(RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm).stroke(Color(nsColor: ChatPalette.seam), lineWidth: 1))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(manager.qrStatusText)
                                .font(.caption.weight(.medium))
                            Text("打开手机哔哩哔哩 App 扫一扫确认登录；Cookie 仅保存在本机 0600 数据库。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: ChatPalette.codePaper).opacity(0.6), in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm))
                }

                if !manager.progressText.isEmpty || !manager.logLines.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        if !manager.progressText.isEmpty {
                            HStack(spacing: 6) {
                                if manager.isRunning { ProgressView().controlSize(.small) }
                                Text(manager.progressText)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color(nsColor: ChatPalette.ink))
                            }
                        }
                        if !manager.logLines.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(manager.logLines.suffix(4).enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: ChatPalette.codePaper).opacity(0.6), in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm))
                }
            }
        }
    }

    // MARK: Card 2 - Multi-Slot Schedule

    private var scheduleCard: some View {
        DeskPetSettingsCard(
            title: "每日多时间点定时刷站",
            symbol: "clock.badge.checkmark",
            badge: manager.config.scheduleEnabled ? "\(manager.config.scheduleTimes.count) 个时间点" : "已关闭"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("开启每日自动定时刷 B 站（也可直接在聊天里口述修改）", isOn: Binding(
                    get: { manager.config.scheduleEnabled },
                    set: { val in manager.updateConfig { $0.scheduleEnabled = val } }
                ))
                .toggleStyle(.switch)

                if manager.config.scheduleTimes.isEmpty {
                    Text("尚未设置时间点，请从下方添加或点快捷预设。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 82, maximum: 104), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(manager.config.scheduleTimes) { slot in
                            HStack(spacing: 4) {
                                Text(slot.formatted)
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(Color(nsColor: ChatPalette.ink))
                                Button {
                                    manager.updateConfig { $0.removeScheduleSlot(slot) }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .help("删除 \(slot.formatted)")
                                .accessibilityLabel("删除定时 \(slot.formatted)")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(nsColor: ChatPalette.sky).opacity(0.8), in: Capsule())
                        }
                    }
                }

                Divider()

                HStack(spacing: 10) {
                    Text(String(format: "%02d:%02d", draft.newSlotHour, draft.newSlotMinute))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(Color(nsColor: ChatPalette.ink))
                        .frame(width: 46, alignment: .leading)
                    Stepper("时", value: $draft.newSlotHour, in: 0...23)
                    Stepper("分", value: $draft.newSlotMinute, in: 0...59)
                    Spacer()
                    Button("添加时间") {
                        let slot = BiliScheduleSlot(hour: draft.newSlotHour, minute: draft.newSlotMinute)
                        manager.updateConfig {
                            $0.addScheduleSlot(slot)
                            $0.scheduleEnabled = true
                        }
                        manager.feedbackText = "已添加定时刷 B 站时间：\(slot.formatted)"
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(nsColor: ChatPalette.ocean))
                }
                .controlSize(.small)

                HStack(spacing: 6) {
                    Text("快捷：").font(.caption2).foregroundStyle(.secondary)
                    Button("+ 00:35 优惠") {
                        manager.updateConfig { $0.addScheduleSlot(BiliScheduleSlot(hour: 0, minute: 35)); $0.scheduleEnabled = true }
                    }
                    Button("+ 08:30 早报") {
                        manager.updateConfig { $0.addScheduleSlot(BiliScheduleSlot(hour: 8, minute: 30)); $0.scheduleEnabled = true }
                    }
                    Button("+ 12:30 午休") {
                        manager.updateConfig { $0.addScheduleSlot(BiliScheduleSlot(hour: 12, minute: 30)); $0.scheduleEnabled = true }
                    }
                    Button("+ 21:00 晚间") {
                        manager.updateConfig { $0.addScheduleSlot(BiliScheduleSlot(hour: 21, minute: 0)); $0.scheduleEnabled = true }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Text("每个时间点在设定时刻起 20 分钟内自动触发一次，刷完直接写入聊天框与视频墙，并永久跳过看过/推过的视频。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Card 3 - Preferences & Persona

    private var preferenceCard: some View {
        DeskPetSettingsCard(
            title: "选片偏好与人设",
            symbol: "slider.horizontal.3",
            badge: "每轮 \(manager.config.dailyTarget) 条"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("兴趣关键词（逗号分隔；留空则浏览全站热门）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("例如：AI编程，Swift，独立游戏，科普", text: $draft.keywordsInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { savePreferences() }
                        Button("保存") { savePreferences() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }

                HStack(spacing: 18) {
                    Stepper(
                        "每轮目标：\(manager.config.dailyTarget) 条",
                        value: Binding(
                            get: { manager.config.dailyTarget },
                            set: { val in manager.updateConfig { $0.dailyTarget = val } }
                        ),
                        in: 1...10
                    )
                    Stepper(
                        "优先近 \(manager.config.recentDays) 天",
                        value: Binding(
                            get: { manager.config.recentDays },
                            set: { val in manager.updateConfig { $0.recentDays = val } }
                        ),
                        in: 1...30
                    )
                }
                .font(.subheadline)
                .controlSize(.small)

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("自定义刷站人设（留空用大肥鱼默认口吻）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("保存人设") { savePreferences() }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                    TextEditor(text: $draft.personaInput)
                        .font(.caption)
                        .frame(height: 52)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .background(Color(nsColor: ChatPalette.codePaper).opacity(0.6), in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.xs))
                        .overlay(RoundedRectangle(cornerRadius: DeskPetTheme.Radius.xs).stroke(Color(nsColor: ChatPalette.seam).opacity(0.7), lineWidth: 1))
                }
            }
        }
    }

    // MARK: Card 4 - Interaction & Diagnostics

    private var interactionAndDiagnosticsCard: some View {
        DeskPetSettingsCard(
            title: "外部互动与诊断管理",
            symbol: "paperplane.circle",
            badge: manager.config.deliveryMode.title
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("推荐投递方式", selection: Binding(
                    get: { manager.config.deliveryMode },
                    set: { mode in manager.updateConfig { $0.deliveryMode = mode } }
                )) {
                    ForEach(BiliDeliveryMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .font(.subheadline)

                HStack(spacing: 8) {
                    Text("主人 B 站 UID")
                        .font(.caption)
                        .frame(width: 92, alignment: .leading)
                    TextField("用于私信日报与双向回复（选填）", text: $draft.dmUIDInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { saveInteraction() }
                    Button("保存") { saveInteraction() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                Toggle("开启 B 站私信双向对话（仅回复上面填写的主人 UID，绝不回复陌生人）", isOn: Binding(
                    get: { manager.config.dmBidirectionalEnabled },
                    set: { val in
                        saveInteraction()
                        manager.updateConfig { $0.dmBidirectionalEnabled = val }
                    }
                ))
                .toggleStyle(.switch)
                .font(.caption)

                if manager.config.deliveryMode.allowsComment {
                    HStack(spacing: 8) {
                        Text("评论区 @ 昵称")
                            .font(.caption)
                            .frame(width: 92, alignment: .leading)
                        TextField("可选，例如你的主号昵称", text: $draft.mentionInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { saveInteraction() }
                    }
                    Stepper(
                        "每轮最多发评论：\(manager.config.maxCommentsPerRun) 条（带反套话闸门）",
                        value: Binding(
                            get: { manager.config.maxCommentsPerRun },
                            set: { val in manager.updateConfig { $0.maxCommentsPerRun = val } }
                        ),
                        in: 0...3
                    )
                    .font(.caption)
                }

                Divider()

                HStack(spacing: 8) {
                    Button("复制诊断信息") {
                        let report = manager.diagnosticReport(hasAPIKey: hasAPIKey())
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report, forType: .string)
                        manager.feedbackText = "已复制脱敏诊断信息到剪贴板。"
                    }
                    .buttonStyle(.bordered)

                    if draft.confirmClearHistory {
                        Button("确认清空") {
                            draft.confirmClearHistory = false
                            manager.clearHistory()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        Button("取消") {
                            draft.confirmClearHistory = false
                        }
                        .buttonStyle(.borderless)
                    } else {
                        Button("清空已刷记录") {
                            draft.confirmClearHistory = true
                        }
                        .buttonStyle(.bordered)
                        .disabled(manager.seenVideos.isEmpty)
                    }

                    Spacer()
                    Text("本地已记录 \(manager.seenVideos.count) 条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .controlSize(.small)
            }
        }
    }

    private func savePreferences() {
        let parsed = BiliScrollConfig.parseKeywords(draft.keywordsInput)
        let persona = draft.personaInput.trimmingCharacters(in: .whitespacesAndNewlines)
        manager.updateConfig {
            $0.keywords = parsed
            $0.customPersona = persona
        }
        draft.keywordsInput = manager.config.keywordsText
        manager.feedbackText = "已保存选片偏好设置。"
    }

    private func saveInteraction() {
        let uid = draft.dmUIDInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let mention = draft.mentionInput.trimmingCharacters(in: .whitespacesAndNewlines)
        manager.updateConfig {
            $0.dmReceiverUID = uid
            $0.commentMentionName = mention
        }
        manager.feedbackText = "已保存互动配置。"
    }
}
