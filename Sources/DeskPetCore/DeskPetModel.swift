import Foundation
import AI

// DeepSeek's uploaded files use flat file_id parts. Supports both SSE streaming and standard JSON responses.
struct DeskPetModel: LanguageModel {
    let provider = "deepseek"
    let modelID = DeepSeekConfig.model
    let key: String
    let session: URLSession
    let recordUsage: @MainActor @Sendable (Int64, Int64) throws -> Void

    func stream(_ request: LanguageModelRequest) async throws -> AsyncThrowingStream<StreamPart, Error> {
        let messages = try request.messages.flatMap(Self.wireMessages)
        let tools: [DeepSeek.WireToolDefinition] = request.tools.map {
            DeepSeek.WireToolDefinition(function: .init(name: $0.name, description: $0.description, parameters: $0.parameters))
        }
        let required = request.toolChoice == .required && !tools.isEmpty && !request.messages.contains { $0.role == .tool }
        let plainText = request.providerOptions?["plainReply"]?.boolValue == true
        let urlRequest = try DeepSeek.makeChatRequest(
            key: key, messages: messages, tools: tools,
            plainText: plainText, requireTool: required,
            maxTokens: request.maxOutputTokens, stream: true
        )
        let allowedNames = Set(request.tools.map(\.name))
        let (bytes, response) = try await session.bytes(for: urlRequest)
        try Task.checkCancellation()
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        do { try DeepSeek.checkStatus(status) } catch {
            bytes.task.cancel()
            throw error
        }
        let isSSE = http?.mimeType == "text/event-stream"

        return AsyncThrowingStream { continuation in
            let worker = Task {
                defer { bytes.task.cancel() }
                do {
                    if isSSE {
                        try await Self.consumeSSE(
                            bytes: bytes,
                            allowedNames: allowedNames,
                            required: required,
                            recordUsage: recordUsage,
                            continuation: continuation
                        )
                    } else {
                        var data = Data()
                        for try await byte in bytes {
                            try Task.checkCancellation()
                            data.append(byte)
                        }
                        try await Self.consumeJSON(
                            data: data,
                            allowedNames: allowedNames,
                            required: required,
                            recordUsage: recordUsage,
                            continuation: continuation
                        )
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in worker.cancel() }
        }
    }

    private static func validateToolCalls(
        _ calls: [(id: String, name: String, arguments: String)],
        allowedNames: Set<String>,
        required: Bool
    ) throws -> [ToolCall] {
        guard calls.count <= 8, !required || !calls.isEmpty else {
            throw ExtensionError("模型没有返回有效的工具调用。")
        }
        var ids = Set<String>()
        return try calls.map { call in
            guard !call.id.isEmpty, ids.insert(call.id).inserted,
                  allowedNames.contains(call.name),
                  let value = try? JSONDecoder().decode(JSONValue.self, from: Data(call.arguments.utf8)),
                  value.objectValue != nil else {
                throw ExtensionError("模型请求了未提供的工具或无效参数。")
            }
            return ToolCall(id: call.id, name: call.name, arguments: value)
        }
    }

    private static func consumeJSON(
        data: Data,
        allowedNames: Set<String>,
        required: Bool,
        recordUsage: @MainActor @Sendable (Int64, Int64) throws -> Void,
        continuation: AsyncThrowingStream<StreamPart, Error>.Continuation
    ) async throws {
        guard let envelope = try? JSONDecoder().decode(DeepSeek.WireEnvelope.self, from: data) else {
            throw ExtensionError("DeepSeek 返回的数据格式无效。")
        }
        if let usage = envelope.usage, let hit = usage.prompt_cache_hit_tokens, let miss = usage.prompt_cache_miss_tokens, hit >= 0, miss >= 0 {
            do { try await recordUsage(hit, miss) }
            catch { NSLog("缓存用量保存失败：%@", error.localizedDescription) }
        }
        guard let first = envelope.choices?.first, let raw = first.message else {
            throw ExtensionError("DeepSeek 返回的数据里没有聊天消息，请重试。")
        }
        if first.finish_reason == "length" { throw ExtensionError("回复超出模型本次输出长度，可以重试或缩短问题。") }
        let rawCalls = (raw.tool_calls ?? []).map { ($0.id, $0.function.name, $0.function.arguments) }
        let validated = try validateToolCalls(rawCalls, allowedNames: allowedNames, required: required)
        if let text = raw.content { continuation.yield(.textDelta(text)) }
        for call in validated { continuation.yield(.toolCall(call)) }
        continuation.yield(.finish(reason: validated.isEmpty ? .stop : .toolCalls, usage: Usage()))
    }

    private static func consumeSSE(
        bytes: URLSession.AsyncBytes,
        allowedNames: Set<String>,
        required: Bool,
        recordUsage: @MainActor @Sendable (Int64, Int64) throws -> Void,
        continuation: AsyncThrowingStream<StreamPart, Error>.Continuation
    ) async throws {
        var line = Data()
        var eventData = Data()
        var toolBuffers: [Int: (id: String, name: String, arguments: String)] = [:]
        var finishReason: String?
        var usage: DeepSeek.WireUsage?

        func processEvent(_ payload: Data) throws {
            let trimmed = String(decoding: payload, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "[DONE]" else { return }
            let chunk = try JSONDecoder().decode(DeepSeek.WireStreamChunk.self, from: Data(trimmed.utf8))
            if let u = chunk.usage { usage = u }
            if let choice = chunk.choices?.first {
                if let reason = choice.finish_reason { finishReason = reason }
                if let text = choice.delta?.content, !text.isEmpty {
                    continuation.yield(.textDelta(text))
                }
                if let deltas = choice.delta?.tool_calls {
                    for delta in deltas {
                        let idx = delta.index ?? toolBuffers.count
                        var entry = toolBuffers[idx] ?? ("", "", "")
                        if let id = delta.id { entry.id += id }
                        if let name = delta.function?.name { entry.name += name }
                        if let args = delta.function?.arguments { entry.arguments += args }
                        toolBuffers[idx] = entry
                    }
                }
            }
        }

        for try await byte in bytes {
            try Task.checkCancellation()
            if byte != 10 { line.append(byte); continue }
            if line.last == 13 { line.removeLast() }
            if line.isEmpty {
                if !eventData.isEmpty {
                    try processEvent(eventData)
                    eventData.removeAll(keepingCapacity: true)
                }
            } else if line.starts(with: "data:".utf8) {
                eventData.append(contentsOf: line.dropFirst(5))
                eventData.append(10)
            }
            line.removeAll(keepingCapacity: true)
        }
        if !eventData.isEmpty { try processEvent(eventData) }

        if let usage, let hit = usage.prompt_cache_hit_tokens, let miss = usage.prompt_cache_miss_tokens, hit >= 0, miss >= 0 {
            do { try await recordUsage(hit, miss) }
            catch { NSLog("缓存用量保存失败：%@", error.localizedDescription) }
        }
        if finishReason == "length" { throw ExtensionError("回复超出模型本次输出长度，可以重试或缩短问题。") }
        let orderedCalls = toolBuffers.keys.sorted().compactMap { toolBuffers[$0] }
        let validated = try validateToolCalls(orderedCalls, allowedNames: allowedNames, required: required)
        for call in validated { continuation.yield(.toolCall(call)) }
        continuation.yield(.finish(reason: validated.isEmpty ? .stop : .toolCalls, usage: Usage()))
    }

    static func wireMessages(_ message: Message) throws -> [DeepSeek.WireChatMessage] {
        if message.role == .tool {
            return try message.content.map { part in
                guard case let .toolResult(result) = part else { throw ExtensionError("缺少工具结果。") }
                let output = try result.output.stringValue ?? String(decoding: JSONEncoder().encode(result.output), as: UTF8.self)
                return DeepSeek.WireChatMessage(role: "tool", text: output, toolCallID: result.toolCallID)
            }
        }
        var blocks: [DeepSeek.WireChatMessage.WireContentBlock] = []
        var calls: [DeepSeek.WireToolCall] = []
        for part in message.content {
            switch part {
            case .text(let text):
                blocks.append(.init(type: "text", text: text, file_id: nil))
            case .file(let file):
                guard let id = file.fileID(for: "deepseek") else { throw ExtensionError("缺少 DeepSeek 附件编号。") }
                blocks.append(.init(type: "file", text: nil, file_id: id))
            case .toolCall(let call):
                let args = String(decoding: try JSONEncoder().encode(call.arguments), as: UTF8.self)
                calls.append(.init(id: call.id, type: "function", function: .init(name: call.name, arguments: args)))
            default:
                throw ExtensionError("无法读取本轮消息内容。")
            }
        }
        let hasFiles = blocks.contains { $0.type == "file" }
        let toolCalls = calls.isEmpty ? nil : calls
        if hasFiles {
            return [DeepSeek.WireChatMessage(role: message.role.rawValue, blocks: blocks, toolCalls: toolCalls)]
        }
        return [DeepSeek.WireChatMessage(role: message.role.rawValue, text: message.text, toolCalls: toolCalls)]
    }
}
