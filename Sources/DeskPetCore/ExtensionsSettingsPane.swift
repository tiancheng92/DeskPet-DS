import AppKit
import SwiftUI

/// Settings panes 2 「远程 MCP」 and 3 「本地 Skills」 (which one follows `library.tab`).
struct ExtensionsSettingsPane: View {
    @ObservedObject var library: ExtensionLibrary

    var body: some View {
        let isMCP = library.tab == 2
        let isEmpty = isMCP ? library.config.servers.isEmpty : library.config.folders.isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            Group {
                if isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: isMCP ? "network" : "folder.badge.gearshape")
                            .font(.system(size: 28))
                            .foregroundStyle(Color(nsColor: ChatPalette.ink).opacity(0.6))
                        Text(isMCP ? "还没有配置远程 MCP 服务" : "还没有添加本地技能目录")
                            .font(.subheadline.weight(.medium))
                        Text(isMCP ? "点击下方「添加…」填入 Streamable HTTP 服务地址即可接入外部工具。" : "点击下方「添加…」选择包含 SKILL.md 的本地技能文件夹。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $library.selected) {
                        if isMCP {
                            ForEach(library.config.servers) { server in
                                row(server.name, server.endpoint.absoluteString, enabled: server.enabled) {
                                    change { config in
                                        if let i = config.servers.firstIndex(where: { $0.id == server.id }) { config.servers[i].enabled.toggle() }
                                    }
                                }.tag(server.id)
                            }
                        } else {
                            ForEach(library.config.folders) { folder in
                                row(URL(fileURLWithPath: folder.path).lastPathComponent, folder.path, enabled: folder.enabled) {
                                    change { config in
                                        if let i = config.folders.firstIndex(where: { $0.id == folder.id }) { config.folders[i].enabled.toggle() }
                                    }
                                }.tag(folder.id)
                            }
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

            if isMCP && library.isEditingServer {
                VStack(alignment: .leading, spacing: 8) {
                    Text(library.editingServerID == nil ? "添加远程 MCP 服务" : "编辑远程 MCP 服务")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(nsColor: ChatPalette.ink))
                    TextField("服务名称", text: $library.serverNameInput)
                        .textFieldStyle(.roundedBorder)
                    TextField("https://example.com/mcp", text: $library.serverURLInput)
                        .textFieldStyle(.roundedBorder)
                    SecureField(library.editingServerID == nil ? "Bearer 令牌（可选）" : "新令牌（留空保留同一地址令牌）", text: $library.serverTokenInput)
                        .textFieldStyle(.roundedBorder)
                    if library.editingServerID != nil {
                        Toggle("清除已保存的令牌", isOn: $library.serverClearToken)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                    }
                    HStack(spacing: 8) {
                        Button("保存服务") { saveInlineServer() }
                            .buttonStyle(.borderedProminent)
                            .tint(Color(nsColor: ChatPalette.ocean))
                        Button("取消") { library.isEditingServer = false }
                            .buttonStyle(.borderless)
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color(nsColor: ChatPalette.codePaper).opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(nsColor: ChatPalette.seam).opacity(0.8), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }

            HStack(spacing: 8) {
                Button("添加…") { isMCP ? beginEditServer(nil) : pickFolders(replacing: nil) }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(nsColor: ChatPalette.ocean))
                Button("编辑…") {
                    if isMCP { beginEditServer(library.config.servers.first { $0.id == library.selected }) }
                    else { pickFolders(replacing: library.selected) }
                }
                .buttonStyle(.bordered)
                .disabled(library.selected == nil)
                Button("移除") { remove() }
                    .buttonStyle(.bordered)
                    .disabled(library.selected == nil)
                Spacer()
                Button(isMCP ? "测试连接" : "扫描技能") { inspect() }
                    .buttonStyle(.bordered)
                    .disabled(library.selected == nil || library.testing != nil)
            }
            .controlSize(.small)
        }
    }

    private func row(_ title: String, _ detail: String, enabled: Bool, toggle: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading) { Text(title); Text(detail).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
            Toggle("启用", isOn: Binding(get: { enabled }, set: { _ in toggle() })).toggleStyle(.switch).controlSize(.small)
        }.padding(.vertical, 3)
    }

    private func change(_ modify: (inout ExtensionConfig) -> Void) {
        do { try library.update(modify); library.feedback = "" } catch { library.feedback = error.localizedDescription }
    }

    private func beginEditServer(_ old: MCPServer?) {
        library.editingServerID = old?.id
        library.serverNameInput = old?.name ?? ""
        library.serverURLInput = old?.endpoint.absoluteString ?? ""
        library.serverTokenInput = ""
        library.serverClearToken = false
        library.isEditingServer = true
    }

    private func saveInlineServer() {
        let old = library.editingServerID.flatMap { id in library.config.servers.first(where: { $0.id == id }) }
        do {
            let label = library.serverNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { throw ExtensionError("请输入服务名称。") }
            let endpoint = try MCPServer.url(library.serverURLInput)
            guard !library.config.servers.contains(where: { $0.id != old?.id && $0.name == label }) else {
                throw ExtensionError("服务名称已存在。")
            }
            var server = old ?? MCPServer(name: label, endpoint: endpoint)
            server.name = label
            server.endpoint = endpoint
            let secret = library.serverTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !secret.isEmpty { server.token = secret }
            else if library.serverClearToken || old?.endpoint != endpoint { server.token = nil }
            try MCPServer.validateToken(server.token, for: endpoint)
            try library.update { config in
                if let i = config.servers.firstIndex(where: { $0.id == server.id }) { config.servers[i] = server }
                else { config.servers.append(server) }
            }
            library.selected = server.id
            library.isEditingServer = false
            library.feedback = old == nil ? "已添加远程 MCP 服务「\(label)」。" : "已更新远程 MCP 服务「\(label)」。"
        } catch {
            library.feedback = error.localizedDescription
        }
    }

    private func pickFolders(replacing id: UUID?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = id == nil
        guard panel.runModal() == .OK else { return }
        let paths = panel.urls.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        change { config in
            for path in paths where !config.folders.contains(where: { $0.id != id && $0.path == path }) {
                if let i = config.folders.firstIndex(where: { $0.id == id }) { config.folders[i].path = path }
                else { config.folders.append(SkillDirectory(path: path)) }
            }
        }
    }

    private func remove() {
        do {
            if library.tab == 2, let server = library.config.servers.first(where: { $0.id == library.selected }) {
                try library.update { $0.servers.removeAll { $0.id == server.id } }
            } else if library.tab == 3 { try library.update { $0.folders.removeAll { $0.id == library.selected } } }
            library.selected = nil; library.feedback = ""
        } catch { library.feedback = error.localizedDescription }
    }

    private func inspect() {
        if library.tab == 3, let dir = library.config.folders.first(where: { $0.id == library.selected }) {
            do {
                let skills = try LocalSkill.discover(dir)
                library.feedback = "找到 \(skills.count) 个技能：" + skills.map(\.name).joined(separator: "、")
            } catch { library.feedback = error.localizedDescription }
        } else if let server = library.config.servers.first(where: { $0.id == library.selected }) {
            library.testing = server.id; library.feedback = "正在连接…"
            library.check = Task { @MainActor in
                let client = MCPClient(server, token: server.token)
                do {
                    let tools = try await client.tools()
                    library.feedback = "已连接，\(tools.count) 个工具：" + tools.map(\.name).joined(separator: "、")
                } catch { library.feedback = error.localizedDescription }
                await client.finish()
                library.testing = nil
            }
        }
    }
}
