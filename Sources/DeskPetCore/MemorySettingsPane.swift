import AppKit
import SwiftUI

/// Settings pane 4 「长期记忆」.
struct MemorySettingsPane: View {
    @ObservedObject var library: ExtensionLibrary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if library.memories.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 28))
                            .foregroundStyle(Color(nsColor: ChatPalette.ink).opacity(0.6))
                        Text("还没有保存长期记忆")
                            .font(.subheadline.weight(.medium))
                        Text("点击下方「添加记忆…」，或在聊天里发送「/记住 内容」让大肥鱼记住你的偏好。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $library.selectedMemory) {
                        ForEach(library.memories, id: \.self) { fact in
                            HStack(spacing: 8) {
                                Image(systemName: "sparkle")
                                    .font(.caption2)
                                    .foregroundStyle(Color(nsColor: ChatPalette.ink))
                                Text(fact)
                                    .padding(.vertical, 3)
                            }
                            .tag(fact)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Color(nsColor: ChatPalette.rice), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color(nsColor: ChatPalette.seam).opacity(0.85), lineWidth: 1)
                    .allowsHitTesting(false)
            }

            if library.isAddingMemory {
                HStack(spacing: 8) {
                    TextField("例如：我管下班叫退朝（最多 \(ChatStore.maxMemoryLength) 字）", text: $library.memoryInput)
                        .textFieldStyle(.roundedBorder)
                    Button("保存") { saveInlineMemory() }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(nsColor: ChatPalette.ocean))
                    Button("取消") {
                        library.isAddingMemory = false
                        library.memoryInput = ""
                    }
                    .buttonStyle(.borderless)
                }
                .controlSize(.small)
                .padding(8)
                .background(Color(nsColor: ChatPalette.codePaper).opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 8) {
                Button("添加记忆…") {
                    library.memoryInput = ""
                    library.isAddingMemory = true
                }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(nsColor: ChatPalette.ocean))
                Button("删除选中") {
                    guard let fact = library.selectedMemory else { return }
                    do { try library.removeMemory(fact); library.feedback = "" }
                    catch { library.feedback = error.localizedDescription }
                }
                .buttonStyle(.bordered)
                .disabled(library.selectedMemory == nil)
                Spacer()
                if library.confirmClearMemories {
                    Button("确认清空(\(library.memories.count))") {
                        library.confirmClearMemories = false
                        do { try library.clearMemories(); library.feedback = "已清空全部长期记忆。" }
                        catch { library.feedback = error.localizedDescription }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    Button("取消") { library.confirmClearMemories = false }
                        .buttonStyle(.borderless)
                } else {
                    Button("清空全部") { library.confirmClearMemories = true }
                        .buttonStyle(.bordered)
                        .disabled(library.memories.isEmpty)
                }
            }
            .controlSize(.small)
        }
    }

    private func saveInlineMemory() {
        do {
            try library.addMemory(library.memoryInput)
            library.memoryInput = ""
            library.isAddingMemory = false
            library.feedback = "已保存一条长期记忆。"
        } catch {
            library.feedback = error.localizedDescription
        }
    }
}
