import AppKit

/// MCP server configs as people paste them: Claude Desktop / Cursor `{"mcpServers": {...}}`, VS Code `{"servers": {...}}`,
/// a bare `{name: entry}` map, or a single entry. Entries are a stdio `command` (+ `args`, `env`) or an HTTP `url`.
enum MCPInstallSpec {
    static func parse(_ text: String) throws -> [MCPServer] {
        guard let (object, _) = jsonObject(in: text) else { throw ExtensionError("没有找到 MCP 配置 JSON。") }
        let named: [String: Any]
        if let map = (object["mcpServers"] ?? object["servers"]) as? [String: Any] {
            named = map
        } else if isEntry(object) {
            named = [(object["name"] as? String) ?? defaultName(for: object): object]
        } else if !object.isEmpty, object.values.allSatisfy({ ($0 as? [String: Any]).map(isEntry) == true }) {
            named = object
        } else {
            throw ExtensionError("配置里没有 mcpServers，也没有 command 或 url。")
        }
        guard !named.isEmpty else { throw ExtensionError("配置里没有任何 MCP 服务。") }
        guard named.count <= 8 else { throw ExtensionError("一次最多安装 8 个 MCP 服务。") }
        return try named.keys.sorted().map { name in
            guard let entry = named[name] as? [String: Any] else { throw ExtensionError("「\(name)」的配置不是对象。") }
            return try server(named: name, entry)
        }
    }

    /// True when the message is essentially an MCP config (optionally with a short "install this" note), so it is
    /// installed directly instead of being sent to the model. Prose questions about a config still go to the model.
    static func isInstallRequest(_ text: String) -> Bool {
        guard let (object, remainder) = jsonObject(in: text),
              object["mcpServers"] != nil || object["servers"] != nil || isEntry(object) else { return false }
        let note = remainder.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return note.count <= 24 || ["安装", "装", "添加", "接入", "install", "add"].contains(where: note.lowercased().contains)
    }

    /// Install confirmation text. Environment values and tokens are never shown.
    static func describe(_ server: MCPServer) -> String {
        var lines = ["名称：" + server.name]
        if server.isStdio {
            lines.append("命令：" + server.summary)
            if let env = server.env, !env.isEmpty { lines.append("环境变量：" + env.keys.sorted().joined(separator: "、") + "（值已隐藏）") }
        } else {
            lines.append("地址：" + server.summary)
            if server.token?.isEmpty == false { lines.append("带 Bearer 令牌（已隐藏）") }
        }
        return lines.joined(separator: "\n")
    }

    private static func isEntry(_ object: [String: Any]) -> Bool {
        object["command"] is String || object["url"] is String || object["serverUrl"] is String || object["httpUrl"] is String
    }

    private static func defaultName(for entry: [String: Any]) -> String {
        if let command = entry["command"] as? String { return URL(fileURLWithPath: command).lastPathComponent }
        let url = (entry["url"] ?? entry["serverUrl"] ?? entry["httpUrl"]) as? String
        return url.flatMap { URL(string: $0)?.host } ?? "MCP"
    }

    private static func server(named rawName: String, _ entry: [String: Any]) throws -> MCPServer {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40 else { throw ExtensionError("MCP 服务名称需为 1 至 40 个字符。") }
        let type = (entry["type"] as? String ?? entry["transport"] as? String)?.lowercased()
        guard type != "sse" else { throw ExtensionError("「\(name)」使用旧版 SSE 传输，暂不支持；请改用 Streamable HTTP 或本地命令。") }
        if let command = entry["command"] as? String {
            let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw ExtensionError("「\(name)」的 command 为空。") }
            let rawArgs = entry["args"] as? [Any] ?? []
            let args = rawArgs.compactMap { $0 as? String }
            guard args.count == rawArgs.count else { throw ExtensionError("「\(name)」的 args 必须全是字符串。") }
            var env: [String: String] = [:]
            for (key, value) in entry["env"] as? [String: Any] ?? [:] {
                switch value {
                case let text as String: env[key] = text
                case let number as NSNumber: env[key] = number.stringValue
                default: throw ExtensionError("「\(name)」的环境变量 \(key) 不是文本。")
                }
            }
            var server = MCPServer(name: name, endpoint: nil, command: trimmed, args: args, env: env.isEmpty ? nil : env)
            server.enabled = entry["disabled"] as? Bool != true
            return server
        }
        guard let raw = (entry["url"] ?? entry["serverUrl"] ?? entry["httpUrl"]) as? String else {
            throw ExtensionError("「\(name)」既没有 command 也没有 url。")
        }
        let endpoint = try MCPServer.url(raw)
        var token: String?
        for (key, value) in entry["headers"] as? [String: Any] ?? [:] {
            guard key.lowercased() == "authorization", let header = value as? String,
                  header.lowercased().hasPrefix("bearer ") else {
                throw ExtensionError("「\(name)」只支持 Authorization: Bearer 请求头。")
            }
            token = String(header.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        try MCPServer.validateToken(token, for: endpoint)
        var server = MCPServer(name: name, endpoint: endpoint, token: token)
        server.enabled = entry["disabled"] as? Bool != true
        return server
    }

    /// The outermost `{…}` in `text` that parses as a JSON object, and the text around it.
    static func jsonObject(in text: String) -> ([String: Any], String)? {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else { return nil }
        let candidate = text[open...close]
        guard let object = (try? JSONSerialization.jsonObject(with: Data(candidate.utf8))) as? [String: Any] else { return nil }
        return (object, String(text[..<open]) + String(text[text.index(after: close)...]))
    }
}

/// Skills live in `~/.agents/skills/<name>/SKILL.md` — the shared skills folder other agents use too.
enum SkillInstaller {
    static let maxBytes = 96 * 1024

    static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".agents/skills", isDirectory: true)
    }

    /// Folder-safe skill name: letters, digits, CJK, `-`, `_`, `.` and spaces; no path tricks.
    static func sanitizedName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_. "))
        guard !name.isEmpty, name.count <= 64, !name.hasPrefix("."),
              name.unicodeScalars.allSatisfy(allowed.contains) else {
            throw ExtensionError("技能名称只能包含字母、数字、中文、空格和 - _ .，且不超过 64 个字符。")
        }
        return name
    }

    /// `name:` from the SKILL.md YAML front matter, if any.
    static func frontMatterName(_ markdown: String) -> String? { frontMatter(markdown, key: "name") }

    /// A single-line `key:` value from the SKILL.md YAML front matter.
    static func frontMatter(_ markdown: String, key: String) -> String? {
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return nil }
        for line in lines[1..<end] where line.hasPrefix(key + ":") {
            let value = line.dropFirst(key.count + 1).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
            return value.isEmpty ? nil : value
        }
        return nil
    }

    static func validate(_ markdown: String) throws {
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, markdown.utf8.count <= maxBytes else {
            throw ExtensionError("SKILL.md 需为非空文本，且不超过 96 KB。")
        }
    }

    /// Writes `<root>/<name>/SKILL.md`, replacing an existing one.
    @discardableResult
    static func write(name: String, markdown: String, root: URL = defaultRoot) throws -> URL {
        try validate(markdown)
        let folder = root.appendingPathComponent(try sanitizedName(name), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("SKILL.md")
        try Data(markdown.utf8).write(to: file, options: .atomic)
        return file
    }

    /// GitHub page links (`/blob/`) are fetched from raw.githubusercontent.com.
    static func rawURL(_ url: URL) -> URL {
        guard url.host == "github.com" else { return url }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count > 4, parts[2] == "blob" else { return url }
        return URL(string: "https://raw.githubusercontent.com/" + ([parts[0], parts[1]] + parts[3...]).joined(separator: "/")) ?? url
    }

    static func download(_ url: URL, session: URLSession) async throws -> String {
        guard url.scheme == "https" else { throw ExtensionError("技能链接需为 HTTPS。") }
        let (data, response) = try await session.data(for: URLRequest(url: rawURL(url), timeoutInterval: 20))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ExtensionError("下载技能失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）。") }
        guard data.count <= maxBytes, let text = String(data: data, encoding: .utf8) else {
            throw ExtensionError("技能文件需为不超过 96 KB 的 UTF-8 文本。")
        }
        if text.range(of: "<html", options: .caseInsensitive) != nil { throw ExtensionError("链接返回的是网页，请给 SKILL.md 的原始文件地址。") }
        return text
    }
}

extension DeskPet {
    /// Asks before each server is installed (it runs a program or connects to a service), checks that it answers,
    /// saves it and makes it the conversation's MCP server.
    func installMCPServers(_ servers: [MCPServer]) async -> String {
        var lines: [String] = []
        var installed: MCPServer?
        for var server in servers {
            let existing = library?.config.servers.first { $0.name == server.name }
            let warning = server.isStdio ? "大肥鱼会在这台 Mac 上运行这个程序，并可以调用它提供的工具。只安装你信任的来源。"
                                         : "大肥鱼会连接这个服务，并可以调用它提供的工具。"
            guard PetDialog.confirm(title: existing == nil ? "安装 MCP 服务？" : "更新 MCP 服务「\(server.name)」？",
                                    message: MCPInstallSpec.describe(server) + "\n\n" + warning,
                                    confirmTitle: existing == nil ? "安装" : "更新", symbol: "puzzlepiece.extension") else {
                lines.append("用户取消了安装「\(server.name)」。")
                continue
            }
            if let existing { server.id = existing.id }
            chat.status.stringValue = "正在连接 " + server.name + "…"
            let client = MCPClient(server, token: server.token, session: requestSession)
            let tools: [MCPToolDescriptor]
            do { tools = try await client.tools() } catch {
                await client.finish()
                lines.append("「\(server.name)」连接失败，没有安装：" + error.localizedDescription)
                continue
            }
            await client.finish()
            do {
                extensionInstallInProgress = true
                defer { extensionInstallInProgress = false }
                try library?.update { config in
                    if let i = config.servers.firstIndex(where: { $0.id == server.id }) { config.servers[i] = server }
                    else { config.servers.append(server) }
                }
            } catch {
                lines.append("「\(server.name)」保存失败：" + error.localizedDescription)
                continue
            }
            if server.enabled { installed = server }
            let names = tools.prefix(8).map(\.name).joined(separator: "、") + (tools.count > 8 ? " 等" : "")
            lines.append("已\(existing == nil ? "安装" : "更新")「\(server.name)」，共 \(tools.count) 个工具" + (tools.isEmpty ? "。" : "：\(names)。"))
        }
        if let installed {
            selectedServer = installed
            updateExtensionButton()
            lines.append("已把「\(installed.name)」设为当前对话的 MCP 服务，从下一句开始就能用它的工具。")
        }
        return lines.joined(separator: "\n")
    }

    /// Installs a skill from SKILL.md text or an HTTPS link into `~/.agents/skills`, or registers an existing folder.
    func installSkill(name: String?, markdown: String?, url: String?, path: String?) async -> String {
        do {
            if let path {
                let folder = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath()
                let directory = SkillDirectory(path: folder.path)
                let skills = try LocalSkill.discover(directory)
                guard !skills.isEmpty else { return "这个目录里没有找到 SKILL.md：\(folder.path)" }
                guard library?.config.folders.contains(where: { $0.path == folder.path }) != true else {
                    return "这个技能目录已经添加过了，里面有：" + skills.map(\.name).joined(separator: "、") + "。"
                }
                guard PetDialog.confirm(title: "添加技能目录？", message: folder.path + "\n\n包含：" + skills.map(\.name).joined(separator: "、"),
                                        confirmTitle: "添加", symbol: "folder.badge.plus") else { return "用户取消了添加技能目录。" }
                try updateSkillFolders { $0.append(directory) }
                return "已添加技能目录，包含 \(skills.count) 个技能：" + skills.map(\.name).joined(separator: "、") + "。可在输入框旁的扩展菜单里选用。"
            }
            let text: String
            if let markdown { text = markdown }
            else if let url, let link = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)) {
                chat.status.stringValue = "正在下载技能…"
                text = try await SkillInstaller.download(link, session: requestSession)
            } else { return "请提供 SKILL.md 内容、HTTPS 链接或本地技能目录。" }
            try SkillInstaller.validate(text)
            guard let rawName = name ?? SkillInstaller.frontMatterName(text) else { return "请告诉我这个技能叫什么名字。" }
            let skillName = try SkillInstaller.sanitizedName(rawName)
            let root = SkillInstaller.defaultRoot
            let target = root.appendingPathComponent(skillName).appendingPathComponent("SKILL.md")
            let exists = FileManager.default.fileExists(atPath: target.path)
            let preview = text.split(separator: "\n").prefix(6).joined(separator: "\n")
            guard PetDialog.confirm(title: exists ? "覆盖技能「\(skillName)」？" : "安装技能「\(skillName)」？",
                                    message: "保存到 " + target.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") + "\n\n" + String(preview.prefix(400)),
                                    confirmTitle: exists ? "覆盖" : "安装", symbol: "sparkles") else { return "用户取消了安装技能。" }
            try SkillInstaller.write(name: skillName, markdown: text, root: root)
            if library?.config.folders.contains(where: { $0.path == root.standardizedFileURL.resolvingSymlinksInPath().path }) != true {
                try updateSkillFolders { $0.append(SkillDirectory(path: root.standardizedFileURL.resolvingSymlinksInPath().path)) }
            }
            return "已\(exists ? "更新" : "安装")技能「\(skillName)」（~/.agents/skills/\(skillName)），可在输入框旁的扩展菜单里选用。"
        } catch {
            return "技能没有安装：" + error.localizedDescription
        }
    }

    /// Installed MCP servers and skills, with what the conversation currently uses.
    func listExtensions() -> String {
        guard let library = try? getLibrary() else { return "扩展配置暂时不可读。" }
        var lines: [String] = []
        let servers = library.config.servers
        lines.append(servers.isEmpty ? "MCP 服务：还没有安装。" : "MCP 服务（\(servers.count) 个）：")
        for server in servers {
            var flags = [server.isStdio ? "本地命令" : "HTTP"]
            if !server.enabled { flags.append("已停用") }
            if selectedServer?.id == server.id { flags.append("当前选用") }
            lines.append("· \(server.name)（\(flags.joined(separator: "，"))）")
        }
        var skills: [(LocalSkill, String?)] = []
        var unreadable: [String] = []
        for folder in library.config.folders where folder.enabled {
            do {
                for skill in try LocalSkill.discover(folder) {
                    let description = (try? skill.instructions()).flatMap { SkillInstaller.frontMatter($0, key: "description") }
                    skills.append((skill, description.map { String($0.prefix(120)) }))
                }
            } catch { unreadable.append(folder.path) }
        }
        lines.append(skills.isEmpty ? "本地技能：没有找到。" : "本地技能（\(skills.count) 个）：")
        for (skill, description) in skills {
            let current = selectedSkill?.file == skill.file ? "（当前选用）" : ""
            lines.append("· \(skill.name)\(current)" + (description.map { "：" + $0 } ?? ""))
        }
        if !unreadable.isEmpty { lines.append("无法读取的技能目录：" + unreadable.joined(separator: "、")) }
        lines.append("技能目录：" + library.config.folders.map { $0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }.joined(separator: "、"))
        return lines.joined(separator: "\n")
    }

    /// Picks (or clears with "none") the conversation's skill or MCP server by name. A skill's instructions come back
    /// right away so this turn can already follow them; an MCP server's tools join from the next message.
    func selectExtension(kind: String, name: String) -> String {
        guard let library = try? getLibrary() else { return "扩展配置暂时不可读。" }
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let clearing = ["none", "无", "不使用", ""].contains(wanted.lowercased())
        if kind == "mcp" {
            if clearing { selectedServer = nil; updateExtensionButton(); return "已取消当前对话的 MCP 服务。" }
            guard let server = library.config.servers.first(where: { $0.enabled && $0.name.caseInsensitiveCompare(wanted) == .orderedSame })
                    ?? library.config.servers.first(where: { $0.enabled && $0.name.localizedCaseInsensitiveContains(wanted) }) else {
                return "没有找到启用中的 MCP 服务「\(wanted)」。"
            }
            selectedServer = server
            updateExtensionButton()
            return "已选用 MCP 服务「\(server.name)」，它的工具从下一句开始可用。"
        }
        if clearing { selectedSkill = nil; updateExtensionButton(); return "已取消当前技能。" }
        let skills = library.config.folders.filter(\.enabled).flatMap { (try? LocalSkill.discover($0)) ?? [] }
        guard let skill = skills.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame })
                ?? skills.first(where: { $0.name.localizedCaseInsensitiveContains(wanted) }) else {
            return "没有找到技能「\(wanted)」。可用技能：" + skills.map(\.name).joined(separator: "、")
        }
        selectedSkill = skill
        updateExtensionButton()
        guard let instructions = try? skill.instructions() else { return "已选用技能「\(skill.name)」，但它的 SKILL.md 读不出来。" }
        return "已选用技能「\(skill.name)」，之后的对话会一直带上它（可在扩展菜单取消）。本轮请按以下说明执行，仅使用本轮实际提供的工具：\n" + instructions
    }

    private func updateSkillFolders(_ modify: (inout [SkillDirectory]) -> Void) throws {
        extensionInstallInProgress = true
        defer { extensionInstallInProgress = false }
        try library?.update { modify(&$0.folders) }
    }
}
