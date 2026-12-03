import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings pane 1 「快捷键与伴侣」: global hot keys, companion apps and the local hook notice.
struct ShortcutsSettingsPane: View {
    @ObservedObject var library: ExtensionLibrary

    var body: some View {
        let apps = library.companion.deduplicatedApps()
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                DeskPetSettingsCard(title: "全局快捷键", symbol: "keyboard", badge: "点击按键即可录制") {
                    VStack(alignment: .leading, spacing: 10) {
                        HotKeyRecorderButton(library: library, id: "toggleChat", label: "开关大肥鱼聊天框", spec: library.hotKeys.toggleChat) { spec in
                            var next = library.hotKeys
                            next.toggleChat = spec
                            do {
                                try library.setHotKeys(next)
                                library.feedback = spec == nil ? "已禁用「开关聊天框」快捷键。" : "已设置「开关聊天框」快捷键：\(spec!.displayTitle)"
                            } catch { library.feedback = error.localizedDescription }
                        }
                        Divider()
                        HotKeyRecorderButton(library: library, id: "screenshotAsk", label: "框选截屏并提问", spec: library.hotKeys.screenshotAsk) { spec in
                            var next = library.hotKeys
                            next.screenshotAsk = spec
                            do {
                                try library.setHotKeys(next)
                                library.feedback = spec == nil ? "已禁用「框选截屏并提问」快捷键。" : "已设置「框选截屏并提问」快捷键：\(spec!.displayTitle)"
                            } catch { library.feedback = error.localizedDescription }
                        }
                        Divider()
                        HotKeyRecorderButton(library: library, id: "toggleVisibility", label: "隐藏 / 显示大肥鱼（老板键）", spec: library.hotKeys.toggleVisibility) { spec in
                            var next = library.hotKeys
                            next.toggleVisibility = spec
                            do {
                                try library.setHotKeys(next)
                                library.feedback = spec == nil ? "已禁用「老板键」快捷键。" : "已设置「老板键」快捷键：\(spec!.displayTitle)"
                            } catch { library.feedback = error.localizedDescription }
                        }
                        Divider()
                        HotKeyRecorderButton(library: library, id: "toggleFeeding", label: "快捷打开投喂托盘", spec: library.hotKeys.toggleFeeding) { spec in
                            var next = library.hotKeys
                            next.toggleFeeding = spec
                            do {
                                try library.setHotKeys(next)
                                library.feedback = spec == nil ? "已禁用「快捷投喂」快捷键。" : "已设置「快捷投喂」快捷键：\(spec!.displayTitle)"
                            } catch { library.feedback = error.localizedDescription }
                        }
                    }
                }

                DeskPetSettingsCard(
                    title: "编程 / AI Agent 伴侣模式",
                    symbol: "laptopcomputer",
                    badge: library.companion.enabled ? "已开启" : "已关闭"
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Toggle("自动蹦哒到已勾选应用窗口顶部陪伴", isOn: Binding(get: { library.companion.enabled }, set: { enabled in
                                do { try library.updateCompanion { $0.enabled = enabled } }
                                catch { library.feedback = error.localizedDescription }
                            })).toggleStyle(.switch)
                            Spacer()
                            Button("添加 App…") { pickCompanionApp() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .tint(Color(nsColor: ChatPalette.ocean))
                        }
                        Text("窗口最大化或顶部空间不足时自动贴在右下角；取消勾选或关闭开关即刻离窗。")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if apps.isEmpty {
                            HStack {
                                Image(systemName: "plus.app")
                                    .foregroundStyle(.secondary)
                                Text("尚未添加伴侣应用，点击右上角「添加 App…」选择你要陪伴的 .app。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: ChatPalette.codePaper).opacity(0.6), in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm))
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(apps) { app in
                                    HStack(spacing: 8) {
                                        Toggle(app.name, isOn: Binding(
                                            get: { library.companion.isSelected(app.bundleID) },
                                            set: { selected in
                                                do {
                                                    try library.updateCompanion { $0.setSelected(selected, for: app.bundleID) }
                                                } catch { library.feedback = error.localizedDescription }
                                            }
                                        )).toggleStyle(.checkbox)
                                        Spacer()
                                        Text(app.bundleID)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Button {
                                            do {
                                                try library.updateCompanion { $0.removeApp(bundleID: app.bundleID) }
                                                library.feedback = "已移除「\(app.name)」。"
                                            } catch { library.feedback = error.localizedDescription }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.borderless)
                                        .help("移除 \(app.name)")
                                        .accessibilityLabel("移除 \(app.name)")
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Color(nsColor: ChatPalette.codePaper).opacity(0.5), in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.xs))
                                }
                            }
                        }
                    }
                }

                DeskPetSettingsCard(title: "本地 Hook 通知", symbol: "bell.badge") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("支持外部脚本或 AI Agent 通过 URL Scheme 触发大肥鱼气泡与动作：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("open 'deskpet://notify?event=success&text=构建通过'")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(Color(nsColor: ChatPalette.ink))
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: ChatPalette.codePaper).opacity(0.7), in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.xs))
                            .textSelection(.enabled)
                        Text("可用 event：success / fail / attention / code / token")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func pickCompanionApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        var added: [String] = []
        var duplicates: [String] = []
        var rejectedSelf = false
        do {
            try library.updateCompanion { cfg in
                for url in panel.urls {
                    guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { continue }
                    let lower = id.lowercased()
                    if lower == Bundle.main.bundleIdentifier?.lowercased() || lower == "lab.deskpet.whale" || lower == "lab.deskpet.whale.selftest" {
                        rejectedSelf = true
                        continue
                    }
                    let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                        ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                        ?? url.deletingPathExtension().lastPathComponent
                    if cfg.addApp(CompanionApp(bundleID: id, name: name)) {
                        added.append(name)
                    } else {
                        duplicates.append(name)
                    }
                }
                if !added.isEmpty { cfg.enabled = true }
            }
            var parts: [String] = []
            if !added.isEmpty { parts.append("已添加：" + added.joined(separator: "、")) }
            if !duplicates.isEmpty { parts.append("已去重跳过：" + duplicates.joined(separator: "、")) }
            if rejectedSelf { parts.append("不能添加蓝色大肥鱼自身") }
            library.feedback = parts.isEmpty ? "未能读取所选应用的 Bundle ID。" : parts.joined(separator: "；") + "。"
        } catch {
            library.feedback = error.localizedDescription
        }
    }
}
