import Foundation
import AI

extension DeepSeek {
    static func isBalanceQuestion(_ text: String) -> Bool {
        let phrase = text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
        let account = "(?:鲸元券(?:余额)?|(?:deepseek|ds)(?:账户)?余额)"
        let amount = "(?:还有多少|还剩多少|剩多少|有多少|多少|还剩几张)"
        let question = "^(?:请问|帮我查一下|查询)?(?:我(?:的)?)?(?:现在)?(?:\(amount)\(account)|\(account)(?:\(amount))?)(?:呢|呀|啊)?$"
        return phrase.range(of: question, options: .regularExpression) != nil
    }

    struct Balance: Decodable, Sendable {
        struct Amount: Decodable, Sendable {
            let currency, total_balance, granted_balance, topped_up_balance: String
        }
        let is_available: Bool
        let balance_infos: [Amount]

        var totalAmount: Double {
            balance_infos.compactMap { Double($0.total_balance) }.reduce(0, +)
        }

        var text: String {
            let rows = balance_infos.map { "\($0.currency) \($0.total_balance)（充值 \($0.topped_up_balance)，赠送 \($0.granted_balance)）" }
            return (["鲸元券（DeepSeek 余额）" + (is_available ? "" : "（当前不可调用）")] + rows).joined(separator: "\n")
        }

        // Maps real balance tiers across all 6 purse animations in catalog.json.
        var action: String {
            if !is_available {
                return totalAmount <= 0 ? Activity.brokePurse.file : Activity.emptyPurse.file
            }
            switch totalAmount {
            case ...0: return Activity.brokePurse.file
            case ..<5: return Activity.emptyPurse.file
            case ..<20: return Activity.countingGold.file
            case ..<100: return Activity.normalPurse.file
            case ..<500: return Activity.jinglingPurse.file
            default: return Activity.overflowPurse.file
            }
        }
    }

    struct SearchHit: Decodable, Sendable {
        let title, url, snippet: String
        let date: String?
    }

    static func balance(key: String, session: URLSession) async throws -> Balance {
        var request = URLRequest(url: DeepSeekConfig.balanceURL)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let result = try await query(request, session: session)
        return try JSONDecoder().decode(Balance.self, from: result)
    }

    static func search(_ args: [String: JSONValue], key: String, session: URLSession) async throws -> [SearchHit] {
        guard args.count == 1, let term = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...128).contains(term.unicodeScalars.count) else {
            throw ExtensionError("搜索关键词需为 1 至 128 个字符。")
        }
        struct SearchBody: Encodable {
            let query: String
            let count: Int
        }
        var request = URLRequest(url: DeepSeekConfig.searchURL)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(SearchBody(query: term, count: 3))
        let result = try await query(request, session: session)
        struct Results: Decodable { let results: [SearchHit] }
        return try JSONDecoder().decode(Results.self, from: result).results.prefix(3).filter {
            guard let url = URL(string: $0.url), url.host != nil else { return false }
            return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        }
    }

    private static func query(_ request: URLRequest, session: URLSession) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        try checkStatus((response as? HTTPURLResponse)?.statusCode ?? 0)
        return data
    }
}
