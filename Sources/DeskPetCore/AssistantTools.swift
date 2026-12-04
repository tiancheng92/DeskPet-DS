import Foundation
import AI
import CoreLocation

// Built-in tools that act on the pet's own features: long-term memory, the local transcript, the focus timer,
// mini games and the weather.
extension DesktopTool {
    func assistantCall(_ args: [String: JSONValue], session: URLSession, store: ChatStore?,
                       host: (any DesktopToolHost)?) async throws -> String {
        switch self {
        case .saveMemory:
            guard let store else { throw ExtensionError("本机数据库不可用，无法保存记忆。") }
            guard let fact = args["fact"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !fact.isEmpty else {
                return "请提供要记住的内容。"
            }
            return await Self.saveMemory(fact, store: store, host: host)
        case .forgetMemory:
            guard let store else { throw ExtensionError("本机数据库不可用，无法修改记忆。") }
            guard let keyword = args["keyword"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !keyword.isEmpty else {
                return "请提供要忘掉的记忆关键词。"
            }
            return try await Self.forgetMemory(keyword, store: store, host: host)
        case .searchHistory:
            guard let store else { throw ExtensionError("本机聊天记录不可用。") }
            guard let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
                return "请提供要检索的关键词。"
            }
            return try await ChatHistorySearch.run(query, store: store)
        case .focusTimer:
            guard let host else { return "专注计时暂时不可用。" }
            guard let action = args["action"]?.stringValue, ["start", "break", "stop", "status"].contains(action) else {
                return "action 必须是 start、break、stop 或 status。"
            }
            if let raw = args["minutes"], raw.intValue.map({ (1...240).contains($0) }) != true {
                return "minutes 必须是 1 至 240 之间的整数。"
            }
            return await host.focusTimerTool(action: action, minutes: args["minutes"]?.intValue)
        case .miniGame:
            guard let host else { return "小游戏暂时不可用。" }
            guard let name = args["game"]?.stringValue, let mode = MiniGameMode(rawValue: name) else {
                return "没有这个小游戏，可选：" + MiniGameMode.allCases.map(\.title).joined(separator: "、") + "。"
            }
            return await host.openMiniGameTool(mode)
        case .weather:
            let city = args["city"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let days = args["days"]?.intValue ?? 3
            guard (1...7).contains(days) else { return "days 必须是 1 至 7 之间的整数。" }
            return try await WeatherLookup.read(city: city?.isEmpty == true ? nil : city, days: days, session: session)
        case .installMCP:
            guard let host else { return "暂时无法安装 MCP 服务。" }
            let servers: [MCPServer]
            do {
                if let config = args["config"]?.stringValue, !config.isEmpty {
                    servers = try MCPInstallSpec.parse(config)
                } else {
                    var entry: [String: JSONValue] = [:]
                    for key in ["command", "args", "env", "url"] { entry[key] = args[key] }
                    let name = args["name"]?.stringValue.map { JSONValue.string($0) }
                    let wrapped: JSONValue = name.flatMap(\.stringValue).map { .object(["mcpServers": .object([$0: .object(entry)])]) } ?? .object(entry)
                    servers = try MCPInstallSpec.parse(String(decoding: try JSONEncoder().encode(wrapped), as: UTF8.self))
                }
            } catch { return "无法安装：" + error.localizedDescription }
            return await host.installMCPServers(servers)
        case .installSkill:
            guard let host else { return "暂时无法安装技能。" }
            return await host.installSkill(name: args["name"]?.stringValue, markdown: args["content"]?.stringValue,
                                           url: args["url"]?.stringValue, path: args["path"]?.stringValue)
        case .listExtensions:
            guard let host else { return "暂时无法读取扩展。" }
            return await host.listExtensions()
        case .selectExtension:
            guard let host else { return "暂时无法切换扩展。" }
            guard let kind = args["kind"]?.stringValue, ["skill", "mcp"].contains(kind), let name = args["name"]?.stringValue else {
                return "kind 必须是 skill 或 mcp，并提供 name。"
            }
            return await host.selectExtension(kind: kind, name: name)
        default:
            throw ExtensionError("未知的内置工具。")
        }
    }

    @MainActor private static func saveMemory(_ fact: String, store: ChatStore, host: (any DesktopToolHost)?) -> String {
        do { try store.addMemory(fact) } catch { return "没有保存：" + error.localizedDescription }
        host?.memoriesChanged(saved: fact, forgot: nil)
        return "已保存为长期记忆：「\(fact)」。用户说“忘掉…”或在桌宠设置的记忆页里都能删除。"
    }

    @MainActor private static func forgetMemory(_ keyword: String, store: ChatStore, host: (any DesktopToolHost)?) throws -> String {
        let facts = try store.memories()
        let matches = facts.contains(keyword) ? [keyword] : facts.filter { $0.contains(keyword) }
        switch matches.count {
        case 0: return "长期记忆里没有包含「\(keyword)」的条目。"
        case 1:
            try store.removeMemory(matches[0])
            host?.memoriesChanged(saved: nil, forgot: matches[0])
            return "已从长期记忆中删除：「\(matches[0])」。"
        default:
            return "有 \(matches.count) 条记忆都包含「\(keyword)」，请让用户说得更具体：" + matches.map { "「\($0)」" }.joined(separator: "、")
        }
    }
}

/// Keyword search over the local transcript, returning each hit with the message it answered or that answered it.
enum ChatHistorySearch {
    static let maxHits = 6
    static let snippetLength = 240

    @MainActor static func run(_ query: String, store: ChatStore) throws -> String {
        let terms = query.split(whereSeparator: { $0.isWhitespace || "，,、;；".contains($0) }).map(String.init)
        var hits: [Int64: SavedMessage] = [:]
        for term in [query] + (terms.count > 1 ? terms : []) where hits.count < maxHits {
            for row in try store.searchMessages(query: term, limit: maxHits) where row.delivered { hits[row.id] = row }
        }
        guard !hits.isEmpty else { return "本机聊天记录里没有找到与「\(query)」相关的内容。" }
        var rows: [Int64: SavedMessage] = [:]
        for hit in hits.values.sorted(by: { $0.id > $1.id }).prefix(maxHits) {
            // The question a reply answered, or the reply to a question.
            let around = try store.page(before: hit.id + (hit.turn.role == "user" ? 2 : 1), limit: 2)
            for row in around where row.delivered { rows[row.id] = row }
            rows[hit.id] = hit
        }
        let lines = rows.values.sorted { $0.id < $1.id }.map { row in
            let speaker = row.turn.role == "user" ? "用户" : "大肥鱼"
            let text = row.turn.content.count > snippetLength ? String(row.turn.content.prefix(snippetLength)) + "…" : row.turn.content
            return "· \(speaker)：\(text.replacingOccurrences(of: "\n", with: " "))"
        }
        return "本机聊天记录中与「\(query)」相关的片段（按时间先后，仅供回忆参考）：\n" + lines.joined(separator: "\n")
    }
}

/// Weather from Open-Meteo (free, no key). Only a city name or coordinates rounded to ~1 km leave the Mac.
enum WeatherLookup {
    static let timeout: TimeInterval = 15

    private struct GeocodingResponse: Decodable {
        struct Place: Decodable {
            let name: String
            let latitude: Double
            let longitude: Double
            let country: String?
            let admin1: String?
        }
        let results: [Place]?
    }

    struct Forecast: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double?
            let apparent_temperature: Double?
            let relative_humidity_2m: Double?
            let precipitation: Double?
            let weather_code: Int?
            let wind_speed_10m: Double?
        }
        struct Daily: Decodable {
            let time: [String]
            let weather_code: [Int?]?
            let temperature_2m_max: [Double?]?
            let temperature_2m_min: [Double?]?
            let precipitation_probability_max: [Double?]?
        }
        let current: Current?
        let daily: Daily?
    }

    static func read(city: String?, days: Int, session: URLSession) async throws -> String {
        let label: String
        let latitude: Double, longitude: Double
        if let city {
            var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
            components.queryItems = [.init(name: "name", value: city), .init(name: "count", value: "1"),
                                     .init(name: "language", value: "zh"), .init(name: "format", value: "json")]
            let places: GeocodingResponse = try await fetch(components.url!, session: session)
            guard let place = places.results?.first else { return "没有找到「\(city)」这个地点。" }
            label = [place.country, place.admin1, place.name].compactMap { $0 }.reduce(into: [String]()) { names, name in
                if !names.contains(name) { names.append(name) }
            }.joined(separator: " ")
            latitude = place.latitude
            longitude = place.longitude
        } else {
            let fix: CLLocation
            do { fix = try await LocationLookup().coordinate() } catch { return error.localizedDescription }
            label = "当前位置"
            latitude = fix.coordinate.latitude
            longitude = fix.coordinate.longitude
        }
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            .init(name: "latitude", value: String(format: "%.2f", latitude)),
            .init(name: "longitude", value: String(format: "%.2f", longitude)),
            .init(name: "current", value: "temperature_2m,apparent_temperature,relative_humidity_2m,precipitation,weather_code,wind_speed_10m"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max"),
            .init(name: "timezone", value: "auto"),
            .init(name: "forecast_days", value: String(days))
        ]
        let forecast: Forecast = try await fetch(components.url!, session: session)
        return describe(forecast, label: label)
    }

    static func describe(_ forecast: Forecast, label: String) -> String {
        func number(_ value: Double?, _ unit: String, digits: Int = 0) -> String? {
            value.map { String(format: "%.\(digits)f", $0) + unit }
        }
        var lines = ["\(label)天气（Open-Meteo）："]
        if let now = forecast.current {
            let parts = [
                now.weather_code.map(condition),
                number(now.temperature_2m, "°C", digits: 1),
                number(now.apparent_temperature, "°C", digits: 1).map { "体感 " + $0 },
                number(now.relative_humidity_2m, "%").map { "湿度 " + $0 },
                number(now.wind_speed_10m, " km/h").map { "风速 " + $0 },
                number(now.precipitation, " mm", digits: 1).map { "降水 " + $0 }
            ].compactMap { $0 }
            if !parts.isEmpty { lines.append("现在：" + parts.joined(separator: "，")) }
        }
        if let daily = forecast.daily {
            let parser = DateFormatter()
            parser.calendar = Calendar(identifier: .gregorian)
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.dateFormat = "yyyy-MM-dd"
            let output = DateFormatter()
            output.locale = Locale(identifier: "zh_CN")
            output.dateFormat = "M月d日 EEE"
            for (i, day) in daily.time.enumerated() {
                let date = parser.date(from: day).map(output.string(from:)) ?? day
                var parts = [date]
                if let code = daily.weather_code?[safe: i] ?? nil { parts.append(condition(code)) }
                if let low = daily.temperature_2m_min?[safe: i] ?? nil, let high = daily.temperature_2m_max?[safe: i] ?? nil {
                    parts.append(String(format: "%.0f～%.0f°C", low, high))
                }
                if let rain = daily.precipitation_probability_max?[safe: i] ?? nil { parts.append(String(format: "降水概率 %.0f%%", rain)) }
                lines.append(parts.joined(separator: " "))
            }
        }
        return lines.count > 1 ? lines.joined(separator: "\n") : "天气服务没有返回数据。"
    }

    /// WMO weather interpretation codes used by Open-Meteo.
    static func condition(_ code: Int) -> String {
        switch code {
        case 0: return "晴"
        case 1: return "晴间多云"
        case 2: return "多云"
        case 3: return "阴"
        case 45, 48: return "雾"
        case 51, 53, 55: return "毛毛雨"
        case 56, 57: return "冻毛毛雨"
        case 61: return "小雨"
        case 63: return "中雨"
        case 65: return "大雨"
        case 66, 67: return "冻雨"
        case 71: return "小雪"
        case 73: return "中雪"
        case 75: return "大雪"
        case 77: return "雪粒"
        case 80: return "小阵雨"
        case 81: return "阵雨"
        case 82: return "强阵雨"
        case 85: return "小阵雪"
        case 86: return "阵雪"
        case 95: return "雷阵雨"
        case 96, 99: return "雷阵雨伴冰雹"
        default: return "天气代码 \(code)"
        }
    }

    private static func fetch<T: Decodable>(_ url: URL, session: URLSession) async throws -> T {
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: timeout))
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200, let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            throw ExtensionError("天气服务暂时不可用，请稍后再试。")
        }
        return decoded
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
