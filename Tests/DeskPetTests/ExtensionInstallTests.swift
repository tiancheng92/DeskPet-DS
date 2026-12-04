import Foundation
import Testing
import AI
@testable import DeskPetCore

@Suite("MCP stdio and chat installs")
struct ExtensionInstallTests {
    static let vitals = """
    {
      "mcpServers" : {
        "vitals" : {
          "args" : [
            "mcp"
          ],
          "command" : "/Users/someone/Library/Application Support/Vitals/vitals"
        }
      }
    }
    """

    @Test func parsesClaudeDesktopConfig() throws {
        let servers = try MCPInstallSpec.parse(Self.vitals)
        #expect(servers.count == 1)
        #expect(servers[0].name == "vitals")
        #expect(servers[0].command == "/Users/someone/Library/Application Support/Vitals/vitals")
        #expect(servers[0].args == ["mcp"])
        #expect(servers[0].endpoint == nil)
        #expect(servers[0].isStdio)
        #expect(servers[0].summary == "\"/Users/someone/Library/Application Support/Vitals/vitals\" mcp")
    }

    @Test func parsesOtherShapes() throws {
        let vscode = try MCPInstallSpec.parse(#"{"servers":{"fs":{"type":"stdio","command":"npx","args":["-y","@modelcontextprotocol/server-filesystem","~/Desktop"],"env":{"TOKEN":"s3cret","PORT":8080}}}}"#)
        #expect(vscode[0].name == "fs")
        #expect(vscode[0].env == ["TOKEN": "s3cret", "PORT": "8080"])
        let described = MCPInstallSpec.describe(vscode[0])
        #expect(described.contains("PORT、TOKEN"))
        #expect(!described.contains("s3cret"), "environment values are never shown")

        let single = try MCPInstallSpec.parse(#"{"command":"/usr/local/bin/tool","args":["serve"]}"#)
        #expect(single[0].name == "tool")

        let http = try MCPInstallSpec.parse(#"{"mcpServers":{"remote":{"url":"https://tools.example.com/mcp","headers":{"Authorization":"Bearer abc"}}}}"#)
        #expect(http[0].endpoint?.absoluteString == "https://tools.example.com/mcp")
        #expect(http[0].token == "abc")
        #expect(!http[0].isStdio)

        let bare = try MCPInstallSpec.parse(#"{"a":{"command":"x"},"b":{"url":"https://b.example.com/mcp"}}"#)
        #expect(bare.map(\.name) == ["a", "b"])

        #expect(throws: ExtensionError.self) { try MCPInstallSpec.parse(#"{"mcpServers":{"old":{"type":"sse","url":"https://x.example.com/sse"}}}"#) }
        #expect(throws: ExtensionError.self) { try MCPInstallSpec.parse(#"{"mcpServers":{"bad":{"command":"x","args":[1]}}}"#) }
        #expect(throws: ExtensionError.self) { try MCPInstallSpec.parse(#"{"mcpServers":{"h":{"url":"https://x.example.com/mcp","headers":{"X-Key":"1"}}}}"#) }
        #expect(throws: ExtensionError.self) { try MCPInstallSpec.parse("没有 JSON") }
    }

    @Test func pastedConfigsInstallDirectlyButQuestionsGoToTheModel() {
        #expect(MCPInstallSpec.isInstallRequest(Self.vitals))
        #expect(MCPInstallSpec.isInstallRequest("帮我装一下这个\n```json\n" + Self.vitals + "\n```"))
        #expect(!MCPInstallSpec.isInstallRequest("这个配置里的 args 是什么意思？为什么要写 mcp 这个参数，有什么讲究吗 " + Self.vitals))
        #expect(!MCPInstallSpec.isInstallRequest(#"{"text":"hi"}"#))
        #expect(ChatRoute.classify(input: Self.vitals, hasAttachments: false) == .installMCP)
        #expect(ChatRoute.classify(input: Self.vitals, hasAttachments: true) == .conversation)
    }

    @Test func oldHTTPServersStillDecode() throws {
        let json = #"[{"id":"6F1B4E1C-2B4F-4A64-9A0B-111111111111","name":"旧服务","endpoint":"https://tools.example.com/mcp","enabled":true}]"#
        let servers = try JSONDecoder().decode([MCPServer].self, from: Data(json.utf8))
        #expect(servers[0].endpoint?.host == "tools.example.com")
        #expect(!servers[0].isStdio)
        let roundTrip = try JSONDecoder().decode([MCPServer].self, from: JSONEncoder().encode(try MCPInstallSpec.parse(Self.vitals)))
        #expect(roundTrip[0].args == ["mcp"])
    }

    @Test func commandsResolveOnTheLoginPath() throws {
        #expect(try MCPCommandEnvironment.resolve("/bin/sh", path: "").path == "/bin/sh")
        #expect(try MCPCommandEnvironment.resolve("sh", path: "/nonexistent:/bin").path == "/bin/sh")
        #expect(throws: ExtensionError.self) { try MCPCommandEnvironment.resolve("definitely-not-a-command-xyz", path: "/bin:/usr/bin") }
        #expect(throws: ExtensionError.self) { try MCPCommandEnvironment.resolve("/etc/hosts", path: "") }
        #expect(MCPCommandEnvironment.environment(adding: ["A": "1"])["A"] == "1")
        #expect(MCPCommandEnvironment.loginPath.contains("/usr/bin"))
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")))
    func stdioClientTalksToALocalServer() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("deskpet-fake-mcp-\(UUID().uuidString).py")
        try Self.fakeServer.write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: script) }
        let server = MCPServer(name: "fake", endpoint: nil, command: "/usr/bin/python3", args: ["-I", script.path], env: ["FAKE_GREETING": "你好"])
        let client = MCPClient(server, token: nil)
        let tools = try await client.tools()
        #expect(tools.map(\.name) == ["greet", "quit"])
        #expect(tools.map(\.readOnly) == [true, false])
        let answer = try await client.call("greet", arguments: ["who": "大肥鱼"])
        #expect(answer == "你好，大肥鱼")
        do {
            _ = try await client.call("boom", arguments: [:])
            Issue.record("expected an MCP error")
        } catch {
            #expect(error.localizedDescription.contains("unknown tool"))
        }
        await client.finish()
    }

    @Test func stdioServerThatExitsReportsItsError() async throws {
        let server = MCPServer(name: "broken", endpoint: nil, command: "/bin/sh", args: ["-c", "echo 'missing dependency' >&2; exit 3"])
        let client = MCPClient(server, token: nil)
        do {
            _ = try await client.tools()
            Issue.record("expected the exit to surface")
        } catch {
            #expect(error.localizedDescription.contains("已退出"))
        }
        await client.finish()
    }

    @Test func skillNamesAndSources() throws {
        #expect(try SkillInstaller.sanitizedName(" 周报助手 ") == "周报助手")
        #expect(try SkillInstaller.sanitizedName("pdf-tools_v2") == "pdf-tools_v2")
        for bad in ["../evil", "a/b", ".hidden", ""] {
            #expect(throws: ExtensionError.self) { try SkillInstaller.sanitizedName(bad) }
        }
        #expect(SkillInstaller.frontMatterName("---\nname: \"weekly-report\"\ndescription: x\n---\n# Hi") == "weekly-report")
        #expect(SkillInstaller.frontMatterName("# 没有头部") == nil)
        let blob = URL(string: "https://github.com/acme/skills/blob/main/report/SKILL.md")!
        #expect(SkillInstaller.rawURL(blob).absoluteString == "https://raw.githubusercontent.com/acme/skills/main/report/SKILL.md")
        #expect(SkillInstaller.defaultRoot.path.hasSuffix("/.agents/skills"))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("deskpet-skills-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try SkillInstaller.write(name: "周报助手", markdown: "# 周报\n按模板写周报。", root: root)
        #expect(file.lastPathComponent == "SKILL.md")
        let skills = try LocalSkill.discover(SkillDirectory(path: root.resolvingSymlinksInPath().path))
        #expect(skills.map(\.name) == ["周报助手"])
        #expect(try skills[0].instructions().contains("按模板写周报"))
        #expect(throws: ExtensionError.self) { try SkillInstaller.write(name: "空", markdown: "  ", root: root) }
    }

    @Test func installToolsAreRegistered() {
        #expect(SkillInstaller.frontMatter("---\nname: x\ndescription: 写周报用的技能\n---\n", key: "description") == "写周报用的技能")
        let select = DesktopTool.selectExtension.definition.parameters.objectValue
        #expect(select?["required"]?.arrayValue?.compactMap(\.stringValue) == ["kind", "name"])
        for tool in [DesktopTool.installMCP, .installSkill, .listExtensions, .selectExtension] {
            #expect(tool.definition.parameters.objectValue?["type"]?.stringValue == "object")
            #expect(DesktopTool.running(statusText: tool.statusText) == tool)
        }
    }

    /// Minimal stdio MCP server: old protocol version, pings the client before answering a call, errors on unknown tools.
    static let fakeServer = #"""
    import json, os, sys
    def send(m):
        sys.stdout.write(json.dumps(m, ensure_ascii=False) + "\n"); sys.stdout.flush()
    for line in sys.stdin:
        m = json.loads(line)
        if "id" not in m:
            continue
        if m.get("method") is None:
            continue  # the client's answer to our ping
        method, i = m["method"], m["id"]
        if method == "initialize":
            send({"jsonrpc": "2.0", "id": i, "result": {"protocolVersion": "2024-11-05", "capabilities": {"tools": {}}, "serverInfo": {"name": "fake", "version": "1"}}})
        elif method == "tools/list":
            send({"jsonrpc": "2.0", "id": i, "result": {"tools": [
                {"name": "greet", "description": "greet", "inputSchema": {"type": "object"}, "annotations": {"readOnlyHint": True}},
                {"name": "quit", "description": "quit", "inputSchema": {"type": "object"}}]}})
        elif method == "tools/call":
            send({"jsonrpc": "2.0", "id": "srv-1", "method": "ping"})
            name = m["params"]["name"]
            if name == "greet":
                who = m["params"]["arguments"].get("who", "")
                send({"jsonrpc": "2.0", "id": i, "result": {"content": [{"type": "text", "text": os.environ["FAKE_GREETING"] + "，" + who}]}})
            else:
                send({"jsonrpc": "2.0", "id": i, "error": {"code": -32602, "message": "unknown tool " + name}})
    """#
}
