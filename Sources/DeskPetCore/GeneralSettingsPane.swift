import AppKit
import SwiftUI

/// Settings pane 0 「常规与陪伴」: bond, appearance, desktop behavior, attendance and birthday.
struct GeneralSettingsPane: View {
    @ObservedObject var library: ExtensionLibrary

    var body: some View {
        let aff = library.affection
        let tier = aff.tier
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Card 1: Bond & Growth
                DeskPetSettingsCard(
                    title: "亲密度与成长 · Lv.\(tier.level) \(tier.title)",
                    symbol: "heart.circle.fill",
                    badge: "♥ \(aff.points)" + (tier.nextPoints.map { " / \($0)" } ?? " · 已满级")
                ) {
                    VStack(alignment: .leading, spacing: 7) {
                        if let next = tier.nextPoints {
                            ProgressView(value: Double(aff.points - tier.minPoints), total: Double(max(1, next - tier.minPoints)))
                                .tint(Color(nsColor: ChatPalette.ocean))
                        } else {
                            ProgressView(value: 1, total: 1)
                                .tint(Color(nsColor: ChatPalette.ocean))
                        }
                        HStack {
                            Text("已陪伴 \(aff.companionDays) 天 · 累计投喂 \(aff.totalFed) 次 · 今日投喂 \(aff.todayFed) 次")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        if library.focusStats.totalMinutes > 0 || library.miniGameStats.totalWinsAndClears > 0 {
                            Text("今日专注 \(library.focusStats.todayMinutesValue()) 分钟（累计 \(library.focusStats.totalMinutes) 分钟） · 小游戏胜场/通关 \(library.miniGameStats.totalWinsAndClears) 次")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text("解锁权益：\(tier.perkSummary)")
                            .font(.caption)
                            .foregroundStyle(Color(nsColor: ChatPalette.ink).opacity(0.9))
                    }
                }

                // Card 2: Appearance & Desktop Behavior
                DeskPetSettingsCard(title: "外观与桌面行为", symbol: "macwindow", badge: "\(library.sizePercent)%") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Text("桌宠大小")
                                .font(.subheadline)
                            Slider(value: Binding(get: { Double(library.sizePercent) }, set: { value in
                                do { try library.setSize(Int(value)) } catch { library.feedback = error.localizedDescription }
                            }), in: 50...200, step: 5)
                            Text("\(library.sizePercent)%")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("渲染帧率与省电")
                                    .font(.subheadline)
                                Spacer()
                                Picker("", selection: Binding(get: { library.performanceMode }, set: { mode in
                                    do {
                                        try library.setPerformanceMode(mode)
                                        library.feedback = "已切换为「\(mode.title)」。"
                                    } catch { library.feedback = error.localizedDescription }
                                })) {
                                    ForEach(PerformanceMode.allCases, id: \.self) { mode in
                                        Text(mode.title).tag(mode)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(width: 196)
                            }
                            Text(library.performanceMode.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("自主活跃度")
                                    .font(.subheadline)
                                Spacer()
                                Picker("", selection: Binding(get: { library.autonomyLevel }, set: { level in
                                    do {
                                        try library.setAutonomyLevel(level)
                                        library.feedback = "已切换为「\(level.title)」。"
                                    } catch { library.feedback = error.localizedDescription }
                                })) {
                                    ForEach(AutonomyLevel.allCases, id: \.self) { level in
                                        Text(level.title).tag(level)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(width: 196)
                            }
                            Text(library.autonomyLevel.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Divider()
                        Toggle("登录 Mac 时自动启动蓝色大肥鱼", isOn: Binding(get: { library.launchAtLogin }, set: { enabled in
                            do {
                                try LaunchAtLogin.setEnabled(enabled)
                                library.launchAtLogin = enabled
                                library.feedback = enabled ? "已开启开机自启动。" : "已关闭开机自启动。"
                            } catch {
                                library.feedback = error.localizedDescription
                                library.launchAtLogin = LaunchAtLogin.isEnabled
                            }
                        })).toggleStyle(.switch)
                        Toggle("重启时记住上次停靠位置", isOn: Binding(get: { library.rememberPosition }, set: { enabled in
                            do {
                                try library.setRememberPosition(enabled)
                                library.feedback = enabled ? "已开启位置记忆。" : "已关闭位置记忆（重启回到主屏右下角）。"
                            } catch { library.feedback = error.localizedDescription }
                        })).toggleStyle(.switch)
                        Toggle("桌面空白处连点 5 下召唤大肥鱼（待机时生效）", isOn: Binding(get: { library.desktopSummonEnabled }, set: { enabled in
                            do {
                                try library.setDesktopSummonEnabled(enabled)
                                library.feedback = enabled ? "已开启桌面 5 连击召唤。" : "已关闭桌面 5 连击召唤。"
                            } catch { library.feedback = error.localizedDescription }
                        })).toggleStyle(.switch)
                        Toggle("允许甩向任意窗口顶部停靠趴窗", isOn: Binding(get: { library.anyWindowPerch }, set: { enabled in
                            do { try library.setAnyWindowPerch(enabled) } catch { library.feedback = error.localizedDescription }
                        })).toggleStyle(.switch)
                        Toggle(library.weatherSummary.isEmpty ? "天气感知联动动作" : "天气感知联动动作（\(library.weatherSummary)）",
                               isOn: Binding(get: { library.weatherEnabled }, set: { enabled in
                            do { try library.setWeatherEnabled(enabled) } catch { library.feedback = error.localizedDescription }
                        })).toggleStyle(.switch)
                    }
                }

                // Card 3: Attendance & Birthday
                DeskPetSettingsCard(title: "打卡提醒与生日彩蛋", symbol: "gift.fill") {
                    VStack(alignment: .leading, spacing: 10) {
                        AttendanceSettings(reminder: library.attendance)
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("生日彩蛋")
                                    .font(.subheadline)
                                Text("生日当天会端出长寿面和礼物为你庆生")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(library.birthday?.formatted ?? "未设置")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button(library.birthday == nil ? "设置…" : "修改…") {
                                library.birthdayInput = library.birthday?.formatted ?? ""
                                library.isEditingBirthday = true
                            }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            if library.birthday != nil {
                                Button("清除") {
                                    do {
                                        try library.setBirthday(nil)
                                        library.isEditingBirthday = false
                                        library.feedback = "已清除生日彩蛋。"
                                    } catch { library.feedback = error.localizedDescription }
                                }
                                .buttonStyle(.borderless)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }
                        if library.isEditingBirthday {
                            HStack(spacing: 8) {
                                TextField("MM-DD，例如 05-20", text: $library.birthdayInput)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 170)
                                Button("保存") { saveInlineBirthday() }
                                    .buttonStyle(.borderedProminent)
                                    .tint(Color(nsColor: ChatPalette.ocean))
                                Button("取消") { library.isEditingBirthday = false }
                                    .buttonStyle(.borderless)
                            }
                            .controlSize(.small)
                            .padding(8)
                            .background(Color(nsColor: ChatPalette.codePaper).opacity(0.6), in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm))
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func saveInlineBirthday() {
        guard let date = BirthdayDate(mmdd: library.birthdayInput) else {
            library.feedback = "格式无效，请按 MM-DD 填写，例如 05-20。"
            return
        }
        do {
            try library.setBirthday(date)
            library.isEditingBirthday = false
            library.feedback = "已设置生日彩蛋：\(date.formatted)。"
        } catch {
            library.feedback = error.localizedDescription
        }
    }
}
