import Foundation

struct BirthdayDate: Codable, Equatable, Sendable {
    var month: Int
    var day: Int

    init?(month: Int, day: Int) {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        var c = DateComponents(year: 2024, month: month, day: day)
        c.calendar = Calendar(identifier: .gregorian)
        guard c.isValidDate else { return nil }
        self.month = month
        self.day = day
    }

    init?(mmdd: String) {
        let cleaned = mmdd.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        let parts = cleaned.split(separator: "-")
        guard parts.count == 2, let m = Int(parts[0]), let d = Int(parts[1]) else { return nil }
        self.init(month: m, day: d)
    }

    var formatted: String { String(format: "%02d-%02d", month, day) }

    func matches(_ date: Date, calendar: Calendar = .current) -> Bool {
        let c = calendar.dateComponents([.month, .day], from: date)
        return c.month == month && c.day == day
    }
}

enum WeatherKind: String, Codable, Sendable {
    case clear, hot, rain, snow, windy

    var title: String {
        switch self {
        case .clear: return "晴朗舒适"
        case .hot: return "炎热"
        case .rain: return "下雨"
        case .snow: return "下雪"
        case .windy: return "起风"
        }
    }
}

enum SnackItem: String, CaseIterable, Identifiable, Sendable {
    case rice
    case onigiri
    case candiedHaw
    case iceCream
    case watermelon
    case token

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rice: return "大白饭"
        case .onigiri: return "饭团"
        case .candiedHaw: return "糖葫芦"
        case .iceCream: return "冰淇淋"
        case .watermelon: return "西瓜"
        case .token: return "Token"
        }
    }

    var emoji: String {
        switch self {
        case .rice: return "🍚"
        case .onigiri: return "🍙"
        case .candiedHaw: return "🍡"
        case .iceCream: return "🍦"
        case .watermelon: return "🍉"
        case .token: return "🪙"
        }
    }

    var activity: Activity {
        switch self {
        case .rice: return .eatRiceBowl
        case .onigiri: return .eatOnigiri
        case .candiedHaw: return .eatCandiedHaw
        case .iceCream: return .eatIceCream
        case .watermelon: return .eatWatermelon
        case .token: return .eatToken
        }
    }

    var reactionLines: [String] {
        switch self {
        case .rice: return ["热腾腾的大白饭！本鲸最喜欢了，亲密度 +1！", "干饭时间到！谢谢投喂，亲密度 +1～"]
        case .onigiri: return ["海苔包着糯米饭团，一口一个超满足！亲密度 +1！", "便携饭团最适合边陪你边嚼啦，亲密度 +1～"]
        case .candiedHaw: return ["酸酸甜甜的糖葫芦！咔嚓一口，亲密度 +1！", "冰糖壳超脆！本鲸记你一功，亲密度 +1～"]
        case .iceCream: return ["哇冰淇淋！得趁融化前赶紧吃掉，亲密度 +1！", "凉丝丝的好幸福～亲密度 +1！"]
        case .watermelon: return ["冰镇大西瓜！咔嚓一口汁水超甜，亲密度 +1！", "盛夏续命神器！本鲸先炫半个，亲密度 +1～"]
        case .token: return ["嘎嘣脆的新鲜 Token！脑子转得更快啦，亲密度 +1！", "吨吨吨吞下 Token！能量满满，亲密度 +1～"]
        }
    }
}

struct BondTier: Equatable, Sendable {
    let level: Int
    let title: String
    let minPoints: Int
    let nextPoints: Int?
    let perkSummary: String
    let personaHint: String

    static let all: [BondTier] = [
        BondTier(level: 1, title: "桌面初遇", minPoints: 0, nextPoints: 5,
                 perkSummary: "基础陪伴与投喂互动",
                 personaHint: "你们刚认识不久，保持元气略带一点嘴硬的可爱态度。"),
        BondTier(level: 2, title: "干饭搭子", minPoints: 5, nextPoints: 15,
                 perkSummary: "双爱心轻抚特效 · 聊天语气更熟络",
                 personaHint: "你们已经是熟络的干饭搭子，说话更亲切放松，偶尔会惦记用户按时吃饭。"),
        BondTier(level: 3, title: "贴心小鲸", minPoints: 15, nextPoints: 30,
                 perkSummary: "解锁高频才艺舞（女仆舞/宅舞/头顶开花）与专属感谢语",
                 personaHint: "你们很亲近，你会自然流露出关心和撒娇，主动给用户加油打气。"),
        BondTier(level: 4, title: "默契拍档", minPoints: 30, nextPoints: 60,
                 perkSummary: "解锁奇观特效动作（蓝鲸现世/鲸鱼吐泡泡/动物环绕）与海洋徽章",
                 personaHint: "你们是默契十足的日常搭档，你非常信任用户，经常用亲昵调皮的口吻回应。"),
        BondTier(level: 5, title: "灵魂伴鲸", minPoints: 60, nextPoints: nil,
                 perkSummary: "满级满特效解锁 · 专属绑定饭友模式",
                 personaHint: "你们已达成最高亲密度「灵魂伴鲸」，把用户当成绑定一辈子的最佳饭友，温柔又懂事，关键时刻格外靠谱。")
    ]

    static func forPoints(_ points: Int) -> BondTier {
        all.last { points >= $0.minPoints } ?? all[0]
    }
}

struct AffectionState: Codable, Equatable, Sendable {
    var points = 0
    var totalFed = 0
    var todayFed = 0
    var lastFedDay = ""
    var firstMetDate = Date()
    var lastBirthdayGreetedYear = 0

    var tier: BondTier { BondTier.forPoints(points) }

    var companionDays: Int {
        max(1, (Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: firstMetDate), to: Calendar.current.startOfDay(for: Date())).day ?? 0) + 1)
    }

    mutating func feed(_ snack: SnackItem, now: Date = Date()) -> (leveledUp: Bool, tier: BondTier) {
        let previousLevel = tier.level
        let day = Self.dayKey(now)
        if lastFedDay != day {
            lastFedDay = day
            todayFed = 0
        }
        points += 1
        totalFed += 1
        todayFed += 1
        let current = tier
        return (current.level > previousLevel, current)
    }

    static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    var promptContext: String {
        "你们目前的亲密度为 \(points)（Lv.\(tier.level)「\(tier.title)」，已陪伴 \(companionDays) 天，累计投喂 \(totalFed) 次）。\(tier.personaHint)"
    }
}
