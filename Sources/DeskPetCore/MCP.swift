import Foundation
import AI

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
actor MCPClient {
    let server: MCPServer
    let token: String?
    private let session: URLSession
    private var version = "2025-11-25"
    private var sessionID: String?
    private var nextID = 0
    private let redirect = NoRedirect()

    init(_ server: MCPServer, token: String?, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.server = server
        self.token = token
        self.session = session
    }

    private func request(_ verb: String) throws -> URLRequest {
        try MCPServer.validateToken(token, for: server.endpoint)
        var request = URLRequest(url: server.endpoint)
        request.httpMethod = verb
        request.timeoutInterval = 25
        request.httpShouldHandleCookies = false
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        if let token, !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        return request
    }

    private func rpc(_ method: String, _ params: JSONValue = .object([:]), notification: Bool = false) async throws -> JSONValue {
        try Task.checkCancellation()
        nextID += 1
        let id = nextID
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
        guard let negotiated = initResult.objectValue?["protocolVersion"]?.stringValue,
              ["2025-11-25", "2025-06-18", "2025-03-26"].contains(negotiated) else {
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
        guard sessionID != nil, var req = try? request("DELETE") else { return }
        req.timeoutInterval = 3
        _ = try? await session.data(for: req, delegate: redirect)
    }
}
