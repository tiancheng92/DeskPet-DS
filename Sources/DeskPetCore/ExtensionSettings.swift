import AppKit
import SwiftUI

struct ExtensionSettings: View {
    /// The 174pt sidebar plus the 196pt pickers inside a padded card need at least this much room.
    static let minimumWindowSize = NSSize(width: 680, height: 460)

    @ObservedObject var library: ExtensionLibrary

    private static let navItems: [DeskPetNavItem] = [
        DeskPetNavItem(id: 0, title: "常规与陪伴", subtitle: "外观尺寸、亲密度、日常联动与打卡提醒", symbol: "sparkles"),
        DeskPetNavItem(id: 1, title: "快捷键与伴侣", subtitle: "全局快捷键、应用趴窗陪伴与本地 Hook 通知", symbol: "command"),
        DeskPetNavItem(id: 6, title: "聊天与提醒", subtitle: "陪看画中画、字幕总结、日程气泡、主动搭话与聊天字号", symbol: "bubble.left.and.text.bubble.right"),
        DeskPetNavItem(id: 5, title: "刷 B 站", subtitle: "原生扫码、选片偏好、多时间定时与视频墙", symbol: "play.tv"),
        DeskPetNavItem(id: 4, title: "长期记忆", subtitle: "大肥鱼会记住并主动参考的个性化事实", symbol: "brain.head.profile"),
        DeskPetNavItem(id: 2, title: "MCP 服务", subtitle: "本地命令或 Streamable HTTP 工具服务", symbol: "network"),
        DeskPetNavItem(id: 3, title: "本地 Skills", subtitle: "加载含 SKILL.md 的本地技能目录", symbol: "folder.badge.gearshape")
    ]

    private var activeNav: DeskPetNavItem {
        Self.navItems.first(where: { $0.id == library.tab }) ?? Self.navItems[0]
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar

            Rectangle()
                .fill(Color(nsColor: ChatPalette.seam).opacity(0.7))
                .frame(width: 1)

            detailCanvas
        }
        .background(Color(nsColor: ChatPalette.paper))
        .onAppear {
            library.launchAtLogin = LaunchAtLogin.isEnabled
            library.refreshMemories()
            library.biliScroll.reloadFromStore()
        }
        .onDisappear {
            library.stopRecordingHotKey()
            library.check?.cancel()
            library.testing = nil
            library.biliScroll.cancelQRLogin()
        }
    }

    // MARK: - Left Sidebar

    private var sidebar: some View {
        let aff = library.affection
        let tier = aff.tier
        return VStack(alignment: .leading, spacing: 6) {
            // Whale bond mini header card
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Lv.\(tier.level)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(nsColor: ChatPalette.ocean), in: Capsule())
                    Text(tier.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(nsColor: ChatPalette.ink))
                        .lineLimit(1)
                }
                HStack(spacing: 4) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Color(nsColor: ChatPalette.ink))
                    Text("\(aff.points) 亲密度 · 陪伴 \(aff.companionDays) 天")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: ChatPalette.rice).opacity(0.9), in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.md, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DeskPetTheme.Radius.md, style: .continuous)
                    .strokeBorder(Color(nsColor: DeskPetTheme.Palette.border), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .accessibilityElement(children: .combine)
            .padding(.bottom, 6)

            ForEach(Self.navItems) { item in
                sidebarRow(item)
            }

            Spacer()

            Text("蓝色大肥鱼 · 原生 Swift")
                .font(.caption2)
                .foregroundStyle(.secondary.opacity(0.8))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.bottom, 2)
        }
        .padding(12)
        .frame(width: 174)
        .background(Color(nsColor: ChatPalette.codePaper).opacity(0.55))
    }

    private func sidebarRow(_ item: DeskPetNavItem) -> some View {
        let selected = library.tab == item.id
        let badgeText = sidebarBadge(for: item.id)
        return Button {
            selectTab(item.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color(nsColor: ChatPalette.ink) : .secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(item.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color(nsColor: ChatPalette.ink) : .primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if item.id == 5 && library.biliScroll.isRunning {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 7, height: 7)
                        .accessibilityLabel("正在刷")
                } else if let badgeText {
                    Text(badgeText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(selected ? Color(nsColor: ChatPalette.ink) : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            (selected ? Color(nsColor: ChatPalette.rice).opacity(0.8) : Color.secondary.opacity(0.12)),
                            in: Capsule()
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? Color(nsColor: ChatPalette.sky).opacity(0.85) : Color.clear,
                in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm, style: .continuous)
            )
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm, style: .continuous)
                        .strokeBorder(Color(nsColor: ChatPalette.ink).opacity(0.22), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint(item.subtitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func sidebarBadge(for tabID: Int) -> String? {
        switch tabID {
        case 2:
            let count = library.config.servers.filter(\.enabled).count
            return count > 0 ? "\(count)" : nil
        case 3:
            let count = library.config.folders.filter(\.enabled).count
            return count > 0 ? "\(count)" : nil
        case 4:
            return library.memories.isEmpty ? nil : "\(library.memories.count)"
        case 5:
            return library.biliScroll.isLoggedIn ? "已连" : nil
        case 6:
            return library.greetingsPaused ? "静音" : nil
        default:
            return nil
        }
    }

    private func selectTab(_ newTab: Int) {
        library.tab = newTab
        library.stopRecordingHotKey()
        library.selected = nil
        library.selectedMemory = nil
        library.feedback = ""
        if newTab == 4 { library.refreshMemories() }
        if newTab == 5 {
            library.biliScroll.reloadFromStore()
            library.biliDraft.sync(from: library.biliScroll.config)
        }
    }

    // MARK: - Right Detail Canvas

    private var detailCanvas: some View {
        let nav = activeNav
        let activeFeedback = library.tab == 5 && !library.biliScroll.feedbackText.isEmpty
            ? library.biliScroll.feedbackText
            : library.feedback
        let statusMessage = activeFeedback.isEmpty ? defaultHint : activeFeedback
        let statusSymbol = activeFeedback.isEmpty ? "info.circle"
            : (activeFeedback.hasPrefix("保存失败") ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")

        return VStack(alignment: .leading, spacing: 12) {
            // Section Title Banner
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(nav.title)
                        .font(Font(DeskPetTheme.Font.title(20)))
                        .foregroundStyle(Color(nsColor: ChatPalette.ink))
                        .accessibilityAddTraits(.isHeader)
                    Text(nav.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            // Tab Content
            Group {
                switch library.tab {
                case 0: GeneralSettingsPane(library: library)
                case 1: ShortcutsSettingsPane(library: library)
                case 4: MemorySettingsPane(library: library)
                case 6: ChatReminderSettingsPane(library: library)
                case 5:
                    BiliScrollSettingsPane(
                        manager: library.biliScroll,
                        draft: library.biliDraft,
                        hasAPIKey: { library.biliHasAPIKey?() ?? false },
                        onRunToggle: { library.biliRunToggle?() },
                        onOpenWall: { library.biliOpenWall?() }
                    )
                default: ExtensionsSettingsPane(library: library)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            // Bottom Unified Status Pill
            HStack(spacing: 7) {
                Image(systemName: statusSymbol)
                    .font(.caption)
                    .foregroundStyle(Color(nsColor: ChatPalette.ink))
                    .accessibilityHidden(true)
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(nsColor: ChatPalette.codePaper).opacity(0.75), in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm, style: .continuous)
                    .strokeBorder(Color(nsColor: DeskPetTheme.Palette.borderSubtle), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .padding(DeskPetTheme.Spacing.lg)
    }

    private var defaultHint: String {
        switch library.tab {
        case 0: return "亲密度通过「投喂大肥鱼」提升，不同等级会解锁专属舞蹈、奇观特效和更亲近的语气。"
        case 1: return "全局快捷键默认禁用；本地通知支持 deskpet://notify?event=success&text=完成。"
        case 2: return "添加 Streamable HTTP 服务后，可在聊天框右下角「扩展」中选择（远程携带令牌须使用 HTTPS）。"
        case 3: return "选择包含多个技能的目录，或直接选择含 SKILL.md 的技能目录。"
        case 5: return "纯原生 Swift 刷 B 站：支持聊天口述刷站、多时间点定时与跨源永久去重，对外私信/评论按需开启。"
        case 6: return "这些开关和菜单栏「更多开关」保持同步，在任一处修改都会立即生效。"
        default: return "共 \(library.memories.count)/\(ChatStore.maxMemories) 条长期记忆；聊天中可用 /记住、/忘掉、/记忆 快速管理。"
        }
    }
}
