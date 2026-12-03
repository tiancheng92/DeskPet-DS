import AppKit
import SwiftUI

// MARK: - Unified DeskPet Settings Design Components

struct DeskPetSettingsCard<Content: View>: View {
    let title: String?
    let symbol: String?
    let badge: String?
    let content: Content

    init(title: String? = nil, symbol: String? = nil, badge: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.badge = badge
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(spacing: 6) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(nsColor: ChatPalette.ink))
                    }
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: ChatPalette.ink))
                    Spacer()
                    if let badge, !badge.isEmpty {
                        Text(badge)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color(nsColor: ChatPalette.ink))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color(nsColor: ChatPalette.sky).opacity(0.75), in: Capsule())
                    }
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: ChatPalette.rice), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color(nsColor: ChatPalette.seam).opacity(0.85), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

struct DeskPetNavItem: Identifiable {
    let id: Int
    let title: String
    let subtitle: String
    let symbol: String
}

struct HotKeyRecorderButton: View {
    @ObservedObject var library: ExtensionLibrary
    let id: String
    let label: String
    let spec: HotKeySpec?
    let onChange: (HotKeySpec?) -> Void

    private var recording: Bool { library.recordingHotKey == id }

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.subheadline)
            Spacer()
            Button(recording ? "请按下组合键（Esc 取消）…" : (spec?.displayTitle ?? "未设置")) {
                if recording {
                    library.stopRecordingHotKey()
                } else {
                    library.beginRecordingHotKey(id: id) { captured in
                        onChange(captured)
                    }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(recording ? .orange : Color(nsColor: ChatPalette.ink))

            if spec != nil {
                Button("清除") {
                    library.stopRecordingHotKey()
                    onChange(nil)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}
