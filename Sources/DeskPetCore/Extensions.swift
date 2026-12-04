import Foundation

struct ExtensionError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension URLRequest {
    /// A JSON API request. `Authorization: Bearer <bearer>` is sent whenever `bearer` is non-nil (callers decide
    /// whether an empty token is meaningful), and `Content-Type: application/json` on every method except GET.
    static func json(url: URL, method: String = "POST", bearer: String? = nil, body: Data? = nil,
                     timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        if let bearer { request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        if method != "GET" { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.httpBody = body
        return request
    }

    /// Same as `json(url:method:bearer:body:timeout:)` with `payload` JSON-encoded as the body.
    static func json<Payload: Encodable>(url: URL, method: String = "POST", bearer: String? = nil, payload: Payload,
                                         timeout: TimeInterval) throws -> URLRequest {
        json(url: url, method: method, bearer: bearer, body: try JSONEncoder().encode(payload), timeout: timeout)
    }
}

struct MCPServer: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    /// Streamable HTTP endpoint; nil for a local stdio server.
    var endpoint: URL?
    var enabled = true
    var token: String?
    /// Local stdio server: executable (absolute path or a name looked up on the login shell's PATH) and its arguments.
    var command: String?
    var args: [String]?
    var env: [String: String]?

    var isStdio: Bool { command != nil }

    /// One line for lists: the URL, or the command line.
    var summary: String {
        if let command { return ([command] + (args ?? [])).map(Self.shellQuoted).joined(separator: " ") }
        return endpoint?.absoluteString ?? ""
    }

    static func shellQuoted(_ word: String) -> String {
        word.isEmpty || word.contains(where: { $0.isWhitespace || "\"'$`\\".contains($0) }) ? "\"" + word + "\"" : word
    }

    static func isLocalHost(_ host: String) -> Bool {
        let lower = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return lower == "localhost" || lower == "127.0.0.1" || lower == "::1" || lower.hasSuffix(".localhost")
    }

    static func allowsToken(for url: URL) -> Bool {
        if url.scheme?.lowercased() == "https" { return true }
        guard let host = url.host else { return false }
        return isLocalHost(host)
    }

    static func validateToken(_ token: String?, for url: URL) throws {
        guard let token, !token.isEmpty else { return }
        guard allowsToken(for: url) else {
            throw ExtensionError("远程 MCP 携带 Bearer 令牌时必须使用 HTTPS（仅本机地址允许 HTTP）。")
        }
    }

    static func url(_ text: String) throws -> URL {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.fragment == nil, url.query == nil else {
            throw ExtensionError("请输入 HTTP(S) 服务地址，凭据请填入令牌栏。")
        }
        return url
    }
}

struct SkillDirectory: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var path: String
    var enabled = true
}

struct ExtensionConfig: Codable, Sendable {
    var servers: [MCPServer] = []
    var folders: [SkillDirectory] = []
}

struct LocalSkill: Sendable {
    let file: URL
    let folder: SkillDirectory
    var name: String { file.deletingLastPathComponent().lastPathComponent }
    var label: String { name + " · " + URL(fileURLWithPath: folder.path).lastPathComponent }

    static func discover(_ folder: SkillDirectory) throws -> [Self] {
        let root = URL(fileURLWithPath: folder.path).standardizedFileURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        var dirs = [root]
        if !fm.fileExists(atPath: root.appendingPathComponent("SKILL.md").path) {
            dirs = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                              options: [.skipsHiddenFiles]).sorted { $0.path < $1.path }
        }
        return dirs.compactMap { dir in
            let file = dir.appendingPathComponent("SKILL.md")
            guard file.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return Self(file: file, folder: folder)
        }
    }

    func instructions() throws -> String {
        let root = URL(fileURLWithPath: folder.path).standardizedFileURL.resolvingSymlinksInPath()
        let resolved = file.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(root.path + "/"),
              try resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ExtensionError("技能文件已移动，请重新选择目录。")
        }
        let handle = try FileHandle(forReadingFrom: resolved)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 96 * 1024 + 1) ?? Data()
        guard data.count <= 96 * 1024, let text = String(data: data, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExtensionError("SKILL.md 需为非空 UTF-8 文本，且不超过 96 KB。")
        }
        return text
    }
}
