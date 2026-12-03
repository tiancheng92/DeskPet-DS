import AppKit

struct CompanionApp: Codable, Identifiable, Equatable, Hashable, Sendable {
    var bundleID: String
    var name: String
    var id: String { bundleID.lowercased() }
}

struct CompanionConfig: Codable, Equatable, Sendable {
    var enabled = false
    var selectedBundleIDs: Set<String> = []
    var customApps: [CompanionApp] = []

    /// Deduplicated user-added apps in insertion order, never including DeskPet itself.
    func deduplicatedApps(excludingBundleID: String? = Bundle.main.bundleIdentifier) -> [CompanionApp] {
        var seen = Set<String>()
        if let selfID = excludingBundleID?.lowercased(), !selfID.isEmpty {
            seen.insert(selfID)
        }
        seen.insert("lab.deskpet.whale")
        seen.insert("lab.deskpet.whale.selftest")
        var result: [CompanionApp] = []
        for app in customApps {
            let key = app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(app)
        }
        return result
    }

    /// Adds an app with strict case-insensitive bundle ID deduplication.
    /// Returns `true` if newly added, `false` if duplicate or rejected (self).
    @discardableResult
    mutating func addApp(_ app: CompanionApp, excludingBundleID: String? = Bundle.main.bundleIdentifier) -> Bool {
        let trimmedID = app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = trimmedID.lowercased()
        guard !key.isEmpty else { return false }
        if let selfID = excludingBundleID?.lowercased(), key == selfID { return false }
        if key == "lab.deskpet.whale" || key == "lab.deskpet.whale.selftest" { return false }

        if let index = customApps.firstIndex(where: { $0.bundleID.lowercased() == key }) {
            let existingID = customApps[index].bundleID
            if !app.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                customApps[index].name = app.name
            }
            selectedBundleIDs.insert(existingID)
            return false
        }
        let cleaned = CompanionApp(bundleID: trimmedID, name: app.name.trimmingCharacters(in: .whitespacesAndNewlines))
        customApps.append(cleaned)
        selectedBundleIDs.insert(cleaned.bundleID)
        return true
    }

    mutating func setSelected(_ selected: Bool, for bundleID: String) {
        let key = bundleID.lowercased()
        selectedBundleIDs = Set(selectedBundleIDs.filter { $0.lowercased() != key })
        if selected, let match = customApps.first(where: { $0.bundleID.lowercased() == key }) {
            selectedBundleIDs.insert(match.bundleID)
        }
    }

    mutating func removeApp(bundleID: String) {
        let key = bundleID.lowercased()
        customApps.removeAll { $0.bundleID.lowercased() == key }
        selectedBundleIDs = Set(selectedBundleIDs.filter { $0.lowercased() != key })
    }

    mutating func prune(excludingBundleID: String? = Bundle.main.bundleIdentifier) {
        customApps = deduplicatedApps(excludingBundleID: excludingBundleID)
        let validKeys = Set(customApps.map { $0.bundleID.lowercased() })
        selectedBundleIDs = Set(selectedBundleIDs.filter { validKeys.contains($0.lowercased()) })
    }

    func isSelected(_ bundleID: String) -> Bool {
        let key = bundleID.lowercased()
        return selectedBundleIDs.contains { $0.lowercased() == key }
    }

    func matches(bundleID: String?) -> Bool {
        guard enabled, let bundleID, !bundleID.isEmpty else { return false }
        let key = bundleID.lowercased()
        return customApps.contains { $0.bundleID.lowercased() == key }
            && selectedBundleIDs.contains { $0.lowercased() == key }
    }
}

struct CompanionHookEvent: Equatable, Sendable {
    let activity: Activity
    let message: String?

    static func parse(url: URL) -> CompanionHookEvent? {
        guard url.scheme?.lowercased() == "deskpet",
              (url.host?.lowercased() == "notify" || url.path.lowercased() == "/notify"),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") })
        return make(event: items["event"], text: items["text"])
    }

    static func parse(userInfo: [AnyHashable: Any]?) -> CompanionHookEvent? {
        guard let userInfo else { return nil }
        let event = userInfo["event"] as? String
        let text = userInfo["text"] as? String
        return make(event: event, text: text)
    }

    static func make(event: String?, text: String?) -> CompanionHookEvent? {
        let kind = (event ?? "info").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanedText = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = cleanedText?.isEmpty == false ? String(cleanedText!.prefix(200)) : nil
        let activity: Activity
        switch kind {
        case "success", "pass", "done", "ok": activity = .celebrate
        case "fail", "error", "failed": activity = .sighSweat
        case "attention", "input", "wait", "ask": activity = .deskTap
        case "code", "coding", "build": activity = .writeCode
        case "token", "ai": activity = .eatToken
        case "info", "notify": activity = .wave
        default:
            let candidate = Activity(kind)
            activity = candidate.info != nil ? candidate : .wave
        }
        return CompanionHookEvent(activity: activity, message: message)
    }
}
