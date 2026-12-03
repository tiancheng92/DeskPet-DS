import AppKit
import AI

enum CodexUsage {
    static func isQuestion(_ text: String) -> Bool {
        let phrase = text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
        let subject = "(?:防御龙|codexgpt|codex|chatgpt|gpt)"
        let amount = "(?:还有多少|还剩多少|剩多少|有多少|多少|还剩|剩余)?"
        let resource = "(?:能量|额度|配额|用量)"
        return phrase.range(of: "^(?:请问|帮我查一下|查询|查一下|看看)?(?:我的)?\(subject)(?:的)?(?:现在)?(?:\(amount)\(resource)|\(resource)\(amount))(?:呢|呀|啊)?$", options: .regularExpression) != nil
    }

    struct Snapshot: Decodable, Sendable {
        struct Bucket: Decodable, Sendable {
            struct Window: Decodable, Sendable {
                let usedPercent: Int
                let windowDurationMins: Int?
                let resetsAt: TimeInterval?
            }
            let primary, secondary: Window?
        }
        let rateLimits: Bucket
        let rateLimitsByLimitId: [String: Bucket]?
        let ordinaryUsageAllowed: Bool?

        var text: String {
            let bucket = rateLimitsByLimitId?["codex"] ?? rateLimits
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "M月d日 HH:mm"
            var rows = ["防御龙的能量（Codex 配额）"]
            for (index, window) in [bucket.primary, bucket.secondary].enumerated() {
                guard let window, (0...100).contains(window.usedPercent) else { continue }
                var label = index == 0 ? "主窗口" : "次窗口"
                if let mins = window.windowDurationMins, mins > 0 {
                    if mins.isMultiple(of: 1440) { label = "\(mins / 1440) 天" }
                    else if mins.isMultiple(of: 60) { label = "\(mins / 60) 小时" }
                    else { label = "\(mins) 分钟" }
                }
                var row = "\(label)额度剩余 \(100 - window.usedPercent)%"
                if let reset = window.resetsAt {
                    row += "，\(formatter.string(from: Date(timeIntervalSince1970: reset))) 重置"
                }
                rows.append(row)
            }
            if rows.count == 1 { rows.append("这次没有查到剩余百分比。") }
            if ordinaryUsageAllowed == false { rows.append("当前账号暂时无法使用套餐内额度。") }
            return rows.joined(separator: "\n")
        }
    }

    private struct RPCEnvelope: Decodable {
        let id: Int?
        let result: JSONValue?
    }

    static func read() async throws -> String {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") else {
            throw ExtensionError("找不到带有 Codex 的 ChatGPT App。")
        }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = app.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        do { try process.run() }
        catch { throw ExtensionError("无法启动 ChatGPT App 内置的 Codex。") }
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        @Sendable func stop() { if process.isRunning { process.terminate() } }
        let timeout = Task {
            try await Task.sleep(nanoseconds: 15_000_000_000)
            stop()
        }
        defer { timeout.cancel(); try? writer.close(); stop() }

        func send(_ json: String) throws { try writer.write(contentsOf: Data((json + "\n").utf8)) }
        return try await withTaskCancellationHandler {
            try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"deskpet","version":"1"}}}"#)
            for try await line in output.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                guard let msg = try? JSONDecoder().decode(RPCEnvelope.self, from: Data(line.utf8)),
                      let id = msg.id, id == 1 || id == 2 else { continue }
                guard let result = msg.result else {
                    throw ExtensionError("防御龙的额度查询失败，请检查 ChatGPT App 的 Codex 登录和网络连接。")
                }
                if id == 1 {
                    try send(#"{"method":"initialized"}"#)
                    try send(#"{"id":2,"method":"account/rateLimits/read","params":{}}"#)
                } else {
                    let data = try JSONEncoder().encode(result)
                    return try JSONDecoder().decode(Snapshot.self, from: data).text
                }
            }
            throw ExtensionError("防御龙的额度查询未收到回复，请稍后重试。")
        } onCancel: { stop() }
    }
}
