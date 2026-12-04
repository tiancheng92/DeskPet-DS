import Foundation
import AI
import os

/// How much conversation the model sees. The window grows to `maxTurns` and is then cut back to `keptTurns` in one
/// step, instead of sliding by one turn per exchange: DeepSeek caches the longest unchanged request prefix, and a
/// sliding window changes the history right after the (static) prompt and memories on every turn, so almost none of
/// it was ever served from cache. Cutting in chunks keeps the prefix stable for several turns and gives the model
/// 12–24 turns of context instead of a fixed 12.
enum ChatContext {
    static let keptTurns = 12
    static let maxTurns = 24

    static func trimmed(_ history: [Turn]) -> [Turn] {
        history.count > maxTurns ? Array(history.suffix(keptTurns)) : history
    }
}

/// Automatic thinking mode: everyday chat and simple lookups answer straight away; analysis, planning, code, maths,
/// attachments, skills and MCP work turn DeepSeek's thinking on. The reasoning itself never reaches the chat — only
/// the status line says the pet is thinking.
enum ThinkingPolicy {
    /// - Returns: `.none` (no thinking), `.low` or `.high`.
    static func effort(input: String?, hasAttachments: Bool, usesSkill: Bool, usesMCP: Bool) -> ReasoningEffort {
        guard let input else { return .none } // Proactive remarks stay quick and cheap.
        if hasAttachments || usesSkill || usesMCP { return .high }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .none }
        let lowered = text.lowercased()
        let lines = text.split(whereSeparator: \.isNewline).count
        if text.count >= 200 || lines >= 4 || deepKeywords.contains(where: lowered.contains) || looksLikeCode(text) {
            return .high
        }
        if text.count >= 60 || lines >= 2 || keywords.contains(where: lowered.contains) || looksLikeMath(text) {
            return .low
        }
        if text.count >= 12, contextualKeywords.contains(where: lowered.contains) { return .low }
        return .none
    }

    /// Reasoning plus answer must fit in `max_tokens`, so thinking turns get a larger budget.
    static func maxOutputTokens(for effort: ReasoningEffort, base: Int) -> Int {
        switch effort {
        case .providerDefault, .none: return base
        case .minimal, .low: return max(base, 6144)
        case .medium, .high, .xhigh: return max(base, 12288)
        }
    }

    private static let deepKeywords = [
        "证明", "推导", "写代码", "写个程序", "写一个程序", "编程", "调试", "debug", "报错", "算法", "架构",
        "设计方案", "技术方案", "论文", "研究报告", "详细分析", "深入分析", "一步步", "逐步", "复杂度"
    ]
    private static let keywords = [
        "分析", "为什么", "为何", "原因", "比较", "对比", "区别", "优缺点", "利弊", "权衡", "规划", "计划",
        "方案", "步骤", "原理", "计算", "算一下", "算算", "评估", "推理", "逻辑", "策略", "总结一下", "梳理",
        "解释一下", "代码", "函数", "sql", "正则", "公式", "数学", "概率"
    ]
    /// Too common in small talk on their own ("你今天如何"); only count in longer questions.
    private static let contextualKeywords = ["怎么办", "如何", "怎么做", "建议", "选哪个", "值不值", "要不要"]

    private static func looksLikeCode(_ text: String) -> Bool {
        text.contains("```") || ["func ", "def ", "class ", "import ", "return ", "=>", "{\n", "();"].contains(where: text.contains)
    }

    private static func looksLikeMath(_ text: String) -> Bool {
        // Two or more arithmetic operators between digits, e.g. "37*48+12" or "3 × 4 ÷ 2".
        let pattern = #"\d\s*[-+*/×÷^%]\s*\d[\d\s]*[-+*/×÷^%]\s*\d"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }
}

/// DeepSeek requires every earlier assistant message's `reasoning_content` to be sent back on thinking requests that
/// carry tools (a missing one is an HTTP 400). The AI SDK's messages have no slot for reasoning, so the model adapter
/// records it here — per tool call within a turn, per reply text for history — and adds it back when encoding.
final class ReasoningLedger: Sendable {
    private struct State: Sendable {
        var byCall: [String: String] = [:]
        var byText: [String: String] = [:]
        var thinkingRejected = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func record(_ reasoning: String, forCalls ids: [String]) {
        guard !reasoning.isEmpty, !ids.isEmpty else { return }
        state.withLock { for id in ids { $0.byCall[id] = reasoning } }
    }

    func record(_ reasoning: String, forReply text: String) {
        guard !reasoning.isEmpty else { return }
        state.withLock { $0.byText[text] = reasoning }
    }

    func reasoning(forCalls ids: [String], text: String) -> String? {
        state.withLock { s in
            for id in ids { if let found = s.byCall[id] { return found } }
            return s.byText[text]
        }
    }

    /// Set after the API turned a thinking request down; the rest of the turn runs without thinking.
    var thinkingRejected: Bool {
        get { state.withLock { $0.thinkingRejected } }
        set { state.withLock { $0.thinkingRejected = newValue } }
    }
}

/// App features the model's built-in tools drive (focus timer, mini games, memory feedback).
@MainActor
protocol DesktopToolHost: AnyObject, Sendable {
    func memoriesChanged(saved: String?, forgot: String?)
    func focusTimerTool(action: String, minutes: Int?) -> String
    func openMiniGameTool(_ mode: MiniGameMode) -> String
    func installMCPServers(_ servers: [MCPServer]) async -> String
    func installSkill(name: String?, markdown: String?, url: String?, path: String?) async -> String
    func listExtensions() -> String
    func selectExtension(kind: String, name: String) -> String
}
