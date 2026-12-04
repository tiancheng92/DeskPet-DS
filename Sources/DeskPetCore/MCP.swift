import Foundation
import AI
import os

typealias JSONObject = [String: Any]

struct MCPToolDescriptor: Sendable {
    let name: String
    let description: String
    let inputSchema: JSONValue
    let readOnly: Bool
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct JSONRPCRequest: Encodable {
    let jsonrpc = "2.0"
    let id: Int?
    let method: String
    let params: JSONValue
}

private struct JSONRPCResponse: Decodable {
    struct RPCError: Decodable {
        let message: String?
    }
    let jsonrpc: String?
    let id: Int?
    let result: JSONValue?
    let error: RPCError?
}

// One negotiated session per conversation turn. Tool calls are never replayed after a transport error.
// HTTP servers use Streamable HTTP; stdio servers are a child process speaking newline-delimited JSON-RPC.
actor MCPClient {
    let server: MCPServer
    let token: String?
    private let session: URLSession
    private var version = "2025-11-25"
    private var sessionID: String?
    private var nextID = 0
    private let redirect = NoRedirect()
    private var stdio: MCPStdioConnection?

    init(_ server: MCPServer, token: String?, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.server = server
        self.token = token
        self.session = session
    }

    private func request(_ verb: String) throws -> URLRequest {
        guard let endpoint = server.endpoint else { throw ExtensionError("\(server.name) 没有服务地址。") }
        try MCPServer.validateToken(token, for: endpoint)
        // MCP always declares a JSON body type, including on DELETE, which `URLRequest.json` does for non-GET verbs.
        var request = URLRequest.json(url: endpoint, method: verb, bearer: token?.isEmpty == false ? token : nil, timeout: 25)
        request.httpShouldHandleCookies = false
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        return request
    }

    private func rpc(_ method: String, _ params: JSONValue = .object([:]), notification: Bool = false) async throws -> JSONValue {
        try Task.checkCancellation()
        nextID += 1
        let id = nextID
        if server.isStdio {
            if stdio == nil { stdio = try MCPStdioConnection(server) }
            guard let stdio else { throw ExtensionError("\(server.name) 未能启动。") }
            let timeout: TimeInterval = method == "tools/call" ? 120 : 60
            return try await stdio.send(id: notification ? nil : id, method: method, params: params, timeout: timeout)
        }
        var req = try request("POST")
        req.httpBody = try JSONEncoder().encode(JSONRPCRequest(id: notification ? nil : id, method: method, params: params))
        let (bytes, response) = try await session.bytes(for: req, delegate: redirect)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ExtensionError("\(server.name)：\(method) 失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）。")
        }
        if method == "initialize" { sessionID = http.value(forHTTPHeaderField: "Mcp-Session-Id") }
        if notification { return .object([:]) }

        func parseResult(_ data: Data) throws -> JSONValue? {
            let msg = try JSONDecoder().decode(JSONRPCResponse.self, from: data)
            guard msg.jsonrpc == "2.0", msg.id == id else { return nil }
            if let err = msg.error {
                throw ExtensionError(server.name + "：" + (err.message ?? "MCP 调用失败"))
            }
            guard let result = msg.result, result.objectValue != nil else {
                throw ExtensionError("MCP 响应缺少 result。")
            }
            return result
        }

        var data = Data(), line = Data(), count = 0
        let streaming = http.mimeType == "text/event-stream"
        for try await byte in bytes {
            count += 1
            guard count <= 4 * 1024 * 1024 else { throw ExtensionError("MCP 响应超过 4 MB。") }
            if !streaming { data.append(byte); continue }
            if byte != 10 { line.append(byte); continue }
            if line.last == 13 { line.removeLast() }
            if line.isEmpty && !data.isEmpty {
                if let matched = try parseResult(data) { return matched }
                data.removeAll(keepingCapacity: true)
            } else if line.starts(with: "data:".utf8) {
                data.append(contentsOf: line.dropFirst(5))
                data.append(10)
            }
            line.removeAll(keepingCapacity: true)
        }
        if !data.isEmpty, let matched = try parseResult(data) { return matched }
        throw ExtensionError("MCP 服务未返回对应请求的结果。")
    }

    func tools() async throws -> [MCPToolDescriptor] {
        let initResult = try await rpc("initialize", .object([
            "protocolVersion": .string(version),
            "capabilities": .object([:]),
            "clientInfo": .object(["name": .string("DeskPet"), "version": .string("1")])
        ]))
        // Stdio has no transport changes across versions, so older local servers (2024-11-05) are fine there.
        let supported = ["2025-11-25", "2025-06-18", "2025-03-26"] + (server.isStdio ? ["2024-11-05"] : [])
        guard let negotiated = initResult.objectValue?["protocolVersion"]?.stringValue, supported.contains(negotiated) else {
            throw ExtensionError("服务返回了不支持的 MCP 协议版本。")
        }
        version = negotiated
        _ = try await rpc("notifications/initialized", notification: true)

        var tools: [MCPToolDescriptor] = []
        var cursor: String?
        var cursors = Set<String>()
        repeat {
            let params: JSONValue = cursor.map { .object(["cursor": .string($0)]) } ?? .object([:])
            let page = try await rpc("tools/list", params)
            guard let entries = page.objectValue?["tools"]?.arrayValue else {
                throw ExtensionError("服务未返回工具列表。")
            }
            for entry in entries {
                guard let obj = entry.objectValue,
                      let name = obj["name"]?.stringValue,
                      let schema = obj["inputSchema"], schema.objectValue != nil else {
                    throw ExtensionError("MCP 工具缺少名称或参数定义。")
                }
                let desc = obj["description"]?.stringValue ?? ""
                let readOnly = obj["annotations"]?.objectValue?["readOnlyHint"]?.boolValue == true
                tools.append(MCPToolDescriptor(name: name, description: desc, inputSchema: schema, readOnly: readOnly))
            }
            cursor = page.objectValue?["nextCursor"]?.stringValue
            if let cursor, !cursors.insert(cursor).inserted { throw ExtensionError("MCP 工具分页游标重复。") }
            guard tools.count <= 512, cursors.count <= 64 else { throw ExtensionError("服务返回的工具目录过大。") }
        } while cursor != nil
        return tools
    }

    func call(_ name: String, arguments: JSONValue) async throws -> String {
        let result = try await rpc("tools/call", .object([
            "name": .string(name),
            "arguments": arguments
        ]))
        let obj = result.objectValue ?? [:]
        let content = obj["content"]?.arrayValue ?? []
        var pieces = content.compactMap { item -> String? in
            guard let map = item.objectValue, map["type"]?.stringValue == "text" else { return nil }
            return map["text"]?.stringValue
        }
        if let structured = obj["structuredContent"], structured.objectValue != nil {
            pieces.append(String(decoding: try JSONEncoder().encode(structured), as: UTF8.self))
        }
        let prefix = obj["isError"]?.boolValue == true ? "工具返回错误：" : ""
        return prefix + String((pieces.isEmpty ? "工具没有返回文本内容。" : pieces.joined(separator: "\n")).prefix(24000))
    }

    func finish() async {
        if let stdio {
            self.stdio = nil
            await stdio.close()
            return
        }
        guard sessionID != nil, var req = try? request("DELETE") else { return }
        req.timeoutInterval = 3
        _ = try? await session.data(for: req, delegate: redirect)
    }
}

/// A local MCP server process. Requests are written as one JSON line each on stdin; a reader task matches response
/// lines on stdout to waiting requests by id, answers the server's own `ping`, and declines other server requests.
actor MCPStdioConnection {
    private let name: String
    private let process = Process()
    private let input: FileHandle
    private let output: FileHandle
    private var reader: Task<Void, Never>?
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var exited = false
    /// Last stderr output, for error messages when the server dies.
    private let stderrTail = OSAllocatedUnfairLock(initialState: "")

    init(_ server: MCPServer) throws {
        guard let command = server.command else { throw ExtensionError("\(server.name) 不是本地命令服务。") }
        name = server.name
        let environment = MCPCommandEnvironment.environment(adding: server.env ?? [:])
        process.executableURL = try MCPCommandEnvironment.resolve(command, path: environment["PATH"] ?? "")
        process.arguments = server.args ?? []
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        let tail = stderrTail
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            tail.withLock { $0 = String(($0 + String(decoding: chunk, as: UTF8.self)).suffix(600)) }
        }
        do { try process.run() } catch {
            throw ExtensionError("无法启动「\(server.name)」：" + error.localizedDescription)
        }
    }

    func send(id: Int?, method: String, params: JSONValue, timeout: TimeInterval) async throws -> JSONValue {
        if reader == nil {
            let lines = output.bytes.lines
            reader = Task { [weak self] in
                do {
                    for try await line in lines { await self?.received(line) }
                } catch {}
                await self?.ended()
            }
        }
        guard !exited else { throw exitError() }
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method), "params": params]
        if let id { message["id"] = .number(Double(id)) }
        let line = try JSONEncoder().encode(JSONValue.object(message)) + Data([10])
        guard let id else {
            try write(line)
            return .object([:])
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                do { try write(line) } catch {
                    pending[id] = nil
                    continuation.resume(throwing: error)
                    return
                }
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    await self?.fail(id, ExtensionError("\(self?.name ?? "MCP")：\(method) 超时。"))
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.fail(id, CancellationError()) }
        }
    }

    func close() {
        reader?.cancel()
        try? input.close()
        if process.isRunning {
            process.terminate()
            let pid = process.processIdentifier
            // Servers that ignore SIGTERM get SIGKILL shortly after; the reply for this turn is already in.
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if kill(pid, 0) == 0 { kill(pid, SIGKILL) } }
        }
        for continuation in pending.values { continuation.resume(throwing: CancellationError()) }
        pending.removeAll()
    }

    private func write(_ data: Data) throws {
        do { try input.write(contentsOf: data) } catch { throw exitError() }
    }

    private func fail(_ id: Int, _ error: Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func received(_ line: String) {
        guard line.utf8.count <= 4 * 1024 * 1024,
              let message = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)).objectValue else { return }
        if let method = message["method"]?.stringValue {
            // A request from the server (it has an id): answer ping, decline the rest. Notifications are ignored.
            guard let requestID = message["id"] else { return }
            var reply: [String: JSONValue] = ["jsonrpc": "2.0", "id": requestID]
            if method == "ping" { reply["result"] = .object([:]) }
            else { reply["error"] = .object(["code": -32601, "message": .string("DeskPet 不支持 \(method)")]) }
            if let data = try? JSONEncoder().encode(JSONValue.object(reply)) { try? write(data + Data([10])) }
            return
        }
        guard let id = message["id"]?.intValue, let continuation = pending.removeValue(forKey: id) else { return }
        if let error = message["error"]?.objectValue {
            continuation.resume(throwing: ExtensionError(name + "：" + (error["message"]?.stringValue ?? "MCP 调用失败")))
        } else if let result = message["result"], result.objectValue != nil {
            continuation.resume(returning: result)
        } else {
            continuation.resume(throwing: ExtensionError("MCP 响应缺少 result。"))
        }
    }

    private func ended() {
        exited = true
        let error = exitError()
        for continuation in pending.values { continuation.resume(throwing: error) }
        pending.removeAll()
    }

    private func exitError() -> ExtensionError {
        let detail = stderrTail.withLock { $0 }.trimmingCharacters(in: .whitespacesAndNewlines)
        return ExtensionError("「\(name)」已退出" + (detail.isEmpty ? "。" : "：" + String(detail.suffix(300))))
    }
}

/// GUI apps start with a minimal PATH, so `npx`, `uvx`, `node` and Homebrew tools would not be found; commands run
/// with the user's login-shell PATH instead.
enum MCPCommandEnvironment {
    static let fallbackPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    static let loginPath: String = {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-c", "printf %s \"$PATH\""]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        guard (try? process.run()) != nil else { return fallbackPath }
        if done.wait(timeout: .now() + 3) == .timedOut { process.terminate(); return fallbackPath }
        let path = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? fallbackPath : path + ":" + fallbackPath
    }()

    static func environment(adding extra: [String: String]) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = loginPath
        for (key, value) in extra { environment[key] = value }
        return environment
    }

    /// Absolute (or `~/`) paths must be executable files; bare names are looked up on `path`.
    static func resolve(_ command: String, path: String) throws -> URL {
        let fm = FileManager.default
        let expanded = (command as NSString).expandingTildeInPath
        if expanded.contains("/") {
            guard fm.isExecutableFile(atPath: expanded) else { throw ExtensionError("找不到可执行文件：\(command)") }
            return URL(fileURLWithPath: expanded)
        }
        for dir in path.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent(expanded)
            if fm.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        throw ExtensionError("找不到命令「\(command)」，请确认已安装，或在配置里写完整路径。")
    }
}
