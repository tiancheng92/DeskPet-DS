import Foundation

enum AutonomyLevel: String, Codable, CaseIterable, Sendable {
    case quiet
    case standard
    case lively

    var title: String {
        switch self {
        case .quiet: return "安静陪伴"
        case .standard: return "标准（默认）"
        case .lively: return "活泼爱溜达"
        }
    }

    var subtitle: String {
        switch self {
        case .quiet: return "专注办公不乱跑，只在原地呼吸、卖萌与轻互动"
        case .standard: return "每 30–60 秒切换日常动作，偶尔在桌面散步"
        case .lively: return "待机缩至 15–30 秒，自主走动与水波闪现频率提升 3 倍"
        }
    }

    var idleSecondsRange: ClosedRange<Int> {
        switch self {
        case .quiet: return 45...75
        case .standard: return 30...60
        case .lively: return 15...30
        }
    }
}

struct MovieInfo: Decodable, Sendable {
    let id, name, group: String
    let frames, width, height, top: Int
    let fps: Int?
    /// Where the encoded video sits inside the full source frame (source pixels, y down). Movies cropped to the
    /// character's union bounds carry these; full-frame movies omit them.
    let cropX, cropY, sourceWidth, sourceHeight: Int?

    var placement: VideoPlacement {
        VideoPlacement(originX: cropX ?? 0, originY: cropY ?? 0, sourceWidth: sourceWidth, sourceHeight: sourceHeight)
    }

    var effectiveFPS: Int { max(1, fps ?? Clip.movieFPS) }
}

struct Activity: Hashable, CaseIterable, Sendable {
    let file: String
    init(_ id: String) { file = id }

    static let idle = Self("idle"), walk = Self("walk"), rice = Self("rice"), nap = Self("nap")
    static let wave = Self("wave"), cube = Self("cube"), snack = Self("snack"), stretch = Self("stretch")
    static let tidy = Self("tidy"), violin = Self("violin"), mirror = Self("mirror"), cat = Self("cat")
    static let tail = Self("tail"), magic = Self("magic"), car = Self("car"), think = Self("think")
    static let jump = Self("jump"), shy = Self("shy"), pout = Self("pout"), giggle = Self("giggle")
    static let lift = Self("lift"), impact = Self("impact"), turn = Self("turn"), leaves = Self("leaves"), caption = Self("caption")
    static let doze = Self("doze"), sleep = Self("sleep"), wake = Self("wake")

    // Centralized named activities referenced across modules.
    static let crab = Self("螃蟹走路")
    static let floatStep = Self("原地漂浮踏步")
    static let happyTrot = Self("开心小跑")
    static let hurryRun = Self("侧身急躁跑")
    static let spinShow = Self("小幅度原地360度旋转展示")
    static let gravitySquash = Self("原地重力下蹲压缩")
    static let overheadSmash = Self("原地跳跃抓碎头顶物品")
    static let lightRecord = Self("轻快记录")
    static let archiving = Self("工作状态-清点归档")
    static let busyTyping = Self("工作状态-忙碌点按")
    static let paceSearch = Self("工作状态-原地踱步张望")
    static let sighSweat = Self("工作状态-垂头叹气冒汗")
    static let celebrate = Self("工作状态-雀跃庆祝")
    static let writeCode = Self("写代码")

    // 6-tier balance purse animations
    static let brokePurse = Self("余额-分文不剩")
    static let emptyPurse = Self("余额-袋空如洗")
    static let countingGold = Self("余额-数金皱眉")
    static let normalPurse = Self("余额-钱袋如常")
    static let jinglingPurse = Self("余额-金袋叮当")
    static let overflowPurse = Self("余额-钱袋满溢")

    static let screenMumble = Self("碎碎念-对屏碎碎念")
    static let deepMumble = Self("深度思考碎碎念")
    static let idleMumble = Self("碎碎念-发呆碎碎念")
    static let maidBow = Self("女仆屈膝礼仪")
    static let deskTap = Self("原地敲击桌面互动")
    static let startled = Self("被吓一跳")
    static let yawning = Self("哈欠连天")
    static let humming = Self("悠闲哼歌")
    static let deepNap = Self("原地小憩沉眠")

    // Meals, feeding & festive
    static let eatBreakfast = Self("吃早餐")
    static let brushTeeth = Self("晨间刷牙")
    static let eatLunch = Self("吃午餐")
    static let waitForFood = Self("期待开饭")
    static let eatDinner = Self("吃晚餐")
    static let eatRiceBowl = Self("吃饭·碗饭")
    static let eatOnigiri = Self("吃饭团")
    static let bigSnack = Self("大口吃零食")
    static let dumplings = Self("吃饺子")
    static let eatCandiedHaw = Self("吃糖葫芦")
    static let eatIceCream = Self("吃冰淇淋融化")
    static let eatToken = Self("吃Token")
    static let eatWatermelon = Self("吃西瓜")
    static let eatLongevityNoodles = Self("吃长寿面")
    static let openGift = Self("拆礼物")
    static let fireworks = Self("放烟花")
    static let hotpot = Self("涮火锅")
    static let snowman = Self("堆雪人")
    static let kite = Self("放风筝")
    static let fanCool = Self("摇扇纳凉")

    // Mini-games & bond reward showcases
    static let playGomoku = Self("下五子棋")
    static let gameFrustrated = Self("玩游戏气急败坏")
    static let maidDance = Self("优雅女仆舞")
    static let cuteDance = Self("可爱宅舞")
    static let flowerCrown = Self("蝴蝶蜜蜂环绕头顶开花")
    static let blueWhaleAppear = Self("蓝鲸现世")
    static let whaleBubbles = Self("鲸鱼吐泡泡特效")
    static let animalCircle = Self("动物环绕")

    private static let catalog: [MovieInfo] = {
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "Movies"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([MovieInfo].self, from: data)) ?? []
    }()
    private static let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    static let allCases = catalog.map { Self($0.id) }
    static let groups = catalog.reduce(into: [String]()) { if !$0.contains($1.group) { $0.append($1.group) } }
    static let members = Dictionary(grouping: allCases) { $0.info?.group ?? "" }

    var info: MovieInfo? { Self.byID[file] }
    var title: String { info?.name ?? file }
    var isShortWalk: Bool { self == .crab || self == .floatStep || self == .happyTrot }
    var travels: Bool { self == .walk || isShortWalk }
    var isSleeping: Bool { self == .doze || self == .sleep }
    var isEvent: Bool { Self.clicks.contains(self) || isSleeping || [.lift, .impact, .think, .tidy, .wake].contains(self) }
    var hasText: Bool { self == .caption || title.contains("碎碎念") || title.hasPrefix("余额-") }
    static let clicks: [Self] = [.wave, .jump, .shy, .pout, .giggle, .maidBow, .deskTap]

    static func seasonal(on date: Date, birthday: BirthdayDate? = nil, weather: WeatherKind? = nil) -> [Self] {
        if let birthday, birthday.matches(date) {
            return [.eatLongevityNoodles, .openGift, .fireworks]
        }
        let solar = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: date)
        let lunar = Calendar(identifier: .chinese).dateComponents([.month, .day, .isLeapMonth], from: date)
        if lunar.isLeapMonth != true, let m = lunar.month, let d = lunar.day {
            switch (m, d) {
            case (1, 1...7): return ["写福字", "收红包", "舞狮头", "吃年糕", "放烟花", "吃饺子"].map(Self.init)
            case (12, 29...30): return [.dumplings, .fireworks, .hotpot]
            case (1, 15): return ["吃汤圆", "放孔明灯"].map(Self.init)
            case (5, 5): return [Self("吃粽子")]
            case (7, 7): return [Self("穿针乞巧")]
            case (7, 15): return [Self("放河灯")]
            case (8, 15): return [Self("中秋赏月吃月饼")]
            case (9, 9): return ["吃重阳糕", "插茱萸赏菊"].map(Self.init)
            case (12, 8): return [Self("吃腊八粥")]
            default: break
            }
        }
        if let weather {
            switch weather {
            case .snow: return [.snowman, .hotpot, .dumplings]
            case .hot: return [.eatWatermelon, .fanCool, .eatIceCream]
            case .rain: return [.hotpot, .humming, .mirror]
            case .windy: return [.kite, .leaves]
            case .clear: break
            }
        }
        switch (solar.month ?? 0, solar.day ?? 0) {
        case (12, 20...23): return [.dumplings, .hotpot]
        case (12, 24...25): return ["装点圣诞树", "拆礼物"].map(Self.init)
        case (10, 31): return ["讨糖南瓜灯", "萌化小幽灵"].map(Self.init)
        case (3...5, _): return [.kite, Self("吃青团")]
        case (6...8, _): return [Self("玩水枪"), .fanCool, .eatWatermelon]
        case (9...11, _): return [.leaves, Self("吃大闸蟹")]
        default: return [.snowman, .hotpot, .dumplings]
        }
    }

    func nextDaily(
        facingRight: Bool,
        roll: UInt32 = .random(in: .min ... .max),
        now: Date = Date(),
        codingMode: Bool = false,
        focusing: Bool = false,
        bondLevel: Int = 1,
        birthday: BirthdayDate? = nil,
        weather: WeatherKind? = nil,
        autonomy: AutonomyLevel = .standard
    ) -> Self {
        let ticket = Int(roll)
        if focusing {
            let pool: [Self] = [.writeCode, .archiving, .deepMumble, .lightRecord].filter { $0 != self }
            return pool.isEmpty ? .writeCode : pool[ticket % pool.count]
        }
        if codingMode, ticket % 10 < 5 {
            let pool: [Self] = [.writeCode, .eatToken, .deepMumble, .archiving].filter { $0 != self }
            return pool.isEmpty ? .writeCode : pool[ticket / 10 % pool.count]
        }
        let hour = Calendar.current.component(.hour, from: now)
        let bucket = ticket % 90
        if autonomy == .lively, (5..<20).contains(bucket) {
            return [.walk, .crab, .floatStep, .happyTrot][ticket / 90 % 4]
        }
        let candidates: [Self]
        switch bucket {
        case 0..<5: return .turn
        case 5..<10:
            if autonomy == .quiet {
                candidates = [.nap, .stretch, .mirror, .tail, .humming, .idleMumble]
            } else {
                return [.walk, .crab, .floatStep, .happyTrot][ticket / 90 % 4]
            }
        case 10..<24:
            var restPool: [Self] = [.nap, .stretch, .mirror, .tail, .cat, .humming]
            if (12...14).contains(hour) || hour >= 22 || hour < 6 {
                restPool.append(.deepNap)
            }
            candidates = restPool
        case 24..<44: candidates = Self.members["游戏消遣"] ?? [.cube]
        case 44..<57:
            var base = Self.members["才艺与特效"] ?? [.violin]
            if bondLevel >= 3 { base += [.maidDance, .cuteDance, .flowerCrown] }
            if bondLevel >= 4 { base += [.blueWhaleAppear, .whaleBubbles, .animalCircle] }
            candidates = base
        case 57..<71:
            switch hour {
            case 6..<10: candidates = [.rice, .eatBreakfast, .brushTeeth]
            case 11..<14: candidates = [.rice, .eatLunch, .waitForFood]
            case 17..<21: candidates = [.rice, .eatDinner, .eatRiceBowl]
            default: candidates = [.snack, .bigSnack, .rice, .eatOnigiri]
            }
        case 71..<82: candidates = Self.seasonal(on: now, birthday: birthday, weather: weather)
        default: candidates = facingRight ? [.leaves, .stretch] : [.leaves, .caption, .idleMumble]
        }
        let eligible = candidates.filter { $0 != self }
        return eligible.isEmpty ? .turn : eligible[ticket / 90 % eligible.count]
    }
}
