import AppKit
import CoreImage
import CryptoKit
import Foundation

// MARK: - Models

struct BiliCredential: Codable, Equatable, Sendable {
    var sessdata: String
    var biliJct: String
    var dedeUserID: String
    var buvid3: String
    var username: String?
    var uid: Int64?

    var isValid: Bool { !sessdata.isEmpty }

    var cookieHeader: String {
        var parts: [String] = ["SESSDATA=\(sessdata)"]
        if !biliJct.isEmpty { parts.append("bili_jct=\(biliJct)") }
        if !dedeUserID.isEmpty { parts.append("DedeUserID=\(dedeUserID)") }
        if !buvid3.isEmpty { parts.append("buvid3=\(buvid3)") }
        return parts.joined(separator: "; ")
    }

    var resolvedUID: Int64? {
        uid ?? Int64(dedeUserID)
    }
}

struct BiliQRSession: Sendable {
    let qrcodeKey: String
    let url: String
}

enum BiliQRPollState: Equatable, Sendable {
    case waiting
    case scanned
    case expired
    case succeeded(BiliCredential)
    case unknown(Int, String)
}

struct BiliVideoSummary: Codable, Equatable, Sendable {
    let bvid: String
    let aid: Int64
    let cid: Int64
    let title: String
    let upName: String
    let upMid: Int64
    let coverURL: String
    let durationText: String
    let playCount: Int64
    let pubDate: TimeInterval
    let description: String
}

struct BiliSubtitleResult: Equatable, Sendable {
    let text: String
    let sampled: Bool
    let trackLang: String

    var isEmpty: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        // Single-line attribution only (e.g., "字幕byXX") counts as no speech content
        let lines = trimmed.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.count == 1 && lines[0].count <= 24 && lines[0].lowercased().contains("字幕") { return true }
        return false
    }
}

struct BiliComment: Equatable, Sendable {
    let rpid: Int64
    let author: String
    let message: String
    let likes: Int64
}

struct BiliDMSession: Equatable, Sendable {
    let talkerID: Int64
    let unreadCount: Int
    let lastTimestamp: Int64
    let preview: String
}

struct BiliDMMessage: Equatable, Sendable {
    let key: String
    let timestamp: Int64
    let senderUID: Int64
    let text: String
    let sharedBVID: String?
    let isCard: Bool
}

// MARK: - WBI Request Signing (Pure CryptoKit MD5)

enum BiliWBISigner {
    private static let mixinKeyEncTab: [Int] = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
        37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
        22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52
    ]

    private static let unreservedAllowed: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return set
    }()

    static func extractKeyStem(from urlString: String) -> String {
        let last = urlString.split(separator: "/").last.map(String.init) ?? urlString
        if let dot = last.firstIndex(of: ".") {
            return String(last[..<dot])
        }
        return last
    }

    static func mixinKey(imgURL: String, subURL: String) -> String {
        let raw = Array(extractKeyStem(from: imgURL) + extractKeyStem(from: subURL))
        guard !raw.isEmpty else { return "" }
        var out = ""
        out.reserveCapacity(32)
        for idx in mixinKeyEncTab {
            if idx < raw.count {
                out.append(raw[idx])
                if out.count == 32 { break }
            }
        }
        return out
    }

    static func percentEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreservedAllowed) ?? value
    }

    static func signedQuery(params: [String: String], mixinKey: String, timestamp: Int = Int(Date().timeIntervalSince1970)) -> String {
        var filtered = params
        filtered["wts"] = String(timestamp)
        let banned = CharacterSet(charactersIn: "!'()*")
        let sortedPairs = filtered.keys.sorted().map { key -> String in
            let rawVal = filtered[key] ?? ""
            let cleaned = String(rawVal.unicodeScalars.filter { !banned.contains($0) })
            return "\(percentEncode(key))=\(percentEncode(cleaned))"
        }
        let query = sortedPairs.joined(separator: "&")
        let digest = Insecure.MD5.hash(data: Data((query + mixinKey).utf8))
        let wRid = digest.map { String(format: "%02x", $0) }.joined()
        return "\(query)&w_rid=\(wRid)"
    }
}

// MARK: - Native QR Code Rendering (CoreImage)

enum BiliQRImage {
    static func generate(from text: String, size: CGFloat = 200) -> NSImage? {
        guard let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }

        let target = Int(max(64, size.rounded()))
        if let cg = CIContext().createCGImage(output, from: extent),
           let ctx = CGContext(
               data: nil,
               width: target,
               height: target,
               bitsPerComponent: 8,
               bytesPerRow: 0,
               space: CGColorSpaceCreateDeviceRGB(),
               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
           ) {
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: target, height: target))
            let pad = CGFloat(target) * 0.06
            ctx.interpolationQuality = .none
            ctx.draw(cg, in: CGRect(x: pad, y: pad, width: CGFloat(target) - pad * 2, height: CGFloat(target) - pad * 2))
            if let finalCG = ctx.makeImage() {
                return NSImage(cgImage: finalCG, size: NSSize(width: size, height: size))
            }
        }

        // Fallback via NSCIImageRep (works even without Metal CIContext shader cache)
        let scale = max(1, (size / max(extent.width, extent.height)).rounded(.down))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let img = NSImage(size: NSSize(width: size, height: size))
        img.addRepresentation(rep)
        return img
    }
}

// MARK: - Anti-Cliché & Deduplication Style Gate for Optional Comments

enum BiliStyleGate {
    private static let clichéPrefixes = [
        "这条我认", "太强了", "收藏了", "先马后看", "干货满满", "码住了", "太实用了",
        "讲得真好", "学到了", "感谢分享", "太棒了", "很赞"
    ]

    static func bigrams(_ text: String) -> Set<String> {
        let chars = Array(text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation })
        guard chars.count >= 2 else { return Set(chars.map(String.init)) }
        var out = Set<String>()
        for i in 0..<(chars.count - 1) {
            out.insert(String([chars[i], chars[i + 1]]))
        }
        return out
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        let sa = bigrams(a), sb = bigrams(b)
        guard !sa.isEmpty, !sb.isEmpty else { return 0 }
        let inter = sa.intersection(sb).count
        let union = sa.union(sb).count
        return union > 0 ? Double(inter) / Double(union) : 0
    }

    /// Returns a rejection reason if `text` is cliché, too short, or collides with recent/existing comments; otherwise `nil`.
    static func rejectionReason(text: String, recentLedger: [String], existingComments: [String]) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 8 {
            return "评论内容太短，请结合视频具体细节再写一句。"
        }
        for prefix in clichéPrefixes where trimmed.hasPrefix(prefix) {
            return "开头「\(prefix)」属于套话，请直接说这条视频里的具体内容。"
        }
        for past in recentLedger.suffix(25) where similarity(trimmed, past) >= 0.55 {
            return "与近期发过的评论过于相似，请换个切入点。"
        }
        for existing in existingComments.prefix(30) where similarity(trimmed, existing) >= 0.55 {
            return "该视频评论区已有非常相似的留言，请换个角度或跳过。"
        }
        return nil
    }
}

// MARK: - URL & Cookie Helpers

enum BiliURLHelper {
    static func normalizeHTTPS(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("//") { return "https:" + s }
        if s.hasPrefix("http://") { return "https://" + s.dropFirst(7) }
        return s
    }

    static func isAllowedSubtitleHost(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == "hdslb.com" || host.hasSuffix(".hdslb.com") || host == "bilibili.com" || host.hasSuffix(".bilibili.com")
    }

    static func stripHTMLTags(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count)
        var inTag = false
        for ch in input {
            if ch == "<" { inTag = true; continue }
            if ch == ">" { inTag = false; continue }
            if !inTag { out.append(ch) }
        }
        return out
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    static func extractBVID(from text: String) -> String? {
        extractAllBVIDs(from: text).first
    }

    static func extractAllBVIDs(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "BV[0-9A-Za-z]{10}") else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var result: [String] = []
        var seen = Set<String>()
        for match in regex.matches(in: text, range: range) {
            if let r = Range(match.range, in: text) {
                let bv = String(text[r])
                if seen.insert(bv).inserted {
                    result.append(bv)
                }
            }
        }
        return result
    }

    static func parseCookies(from response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        // Use HTTPCookie.cookies(withResponseHeaderFields:for:) which handles multi-value Set-Cookie cleanly
        if let headers = response.allHeaderFields as? [String: String], let url = response.url {
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: url) {
                result[cookie.name] = cookie.value
            }
        }
        // Fallback manual scan for raw Set-Cookie headers when mocked in URLProtocol
        for (k, v) in response.allHeaderFields {
            guard String(describing: k).lowercased() == "set-cookie" else { continue }
            let raw = String(describing: v)
            for piece in raw.components(separatedBy: ",") {
                let first = piece.split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
                if let eq = first.firstIndex(of: "=") {
                    let name = first[..<eq].trimmingCharacters(in: .whitespaces)
                    let val = first[first.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                    if ["SESSDATA", "bili_jct", "DedeUserID", "buvid3"].contains(name) && !val.isEmpty {
                        result[name] = val
                    }
                }
            }
        }
        return result
    }

    static func formatDuration(_ seconds: Int) -> String {
        guard seconds > 0 else { return "00:00" }
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

// MARK: - Pure Swift Bilibili API Client

actor BiliScrollClient {
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    private let session: URLSession
    private let minInterval: TimeInterval
    private var lastRequestAt: Date = .distantPast
    private var cachedMixinKey: (key: String, fetchedAt: Date)?

    init(session: URLSession = .shared, minInterval: TimeInterval = 0.65) {
        self.session = session
        self.minInterval = minInterval
    }

    private func throttle() async throws {
        guard minInterval > 0 else { return }
        let elapsed = Date().timeIntervalSince(lastRequestAt)
        if elapsed < minInterval {
            let ns = UInt64((minInterval - elapsed) * 1_000_000_000)
            try await Task.sleep(nanoseconds: ns)
        }
        lastRequestAt = Date()
    }

    private func makeRequest(url: URL, method: String = "GET", credential: BiliCredential? = nil, referer: String = "https://www.bilibili.com/") -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 15
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        if let cred = credential, cred.isValid {
            req.setValue(cred.cookieHeader, forHTTPHeaderField: "Cookie")
        }
        return req
    }

    private func fetchJSON(url: URL, credential: BiliCredential? = nil, referer: String = "https://www.bilibili.com/") async throws -> [String: Any] {
        try await throttle()
        let req = makeRequest(url: url, credential: credential, referer: referer)
        let (data, response) = try await session.data(for: req)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw ExtensionError("B 站接口请求失败（HTTP \(code)）。")
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ExtensionError("B 站返回了无效的 JSON 响应。")
        }
        return obj
    }

    private func requireBiliData(_ obj: [String: Any]) throws -> [String: Any] {
        let code = obj["code"] as? Int ?? -1
        guard code == 0 else {
            let msg = obj["message"] as? String ?? "code=\(code)"
            throw ExtensionError("B 站接口报错：\(msg)（code=\(code)）")
        }
        return obj["data"] as? [String: Any] ?? [:]
    }

    // MARK: - QR Login

    func startQRLogin() async throws -> BiliQRSession {
        let url = URL(string: "https://passport.bilibili.com/x/passport-login/web/qrcode/generate?source=main-fe-header")!
        let obj = try await fetchJSON(url: url)
        let data = try requireBiliData(obj)
        guard let key = data["qrcode_key"] as? String, let qrURL = data["url"] as? String, !key.isEmpty else {
            throw ExtensionError("生成 B 站登录二维码失败。")
        }
        return BiliQRSession(qrcodeKey: key, url: qrURL)
    }

    func pollQRLogin(key: String) async throws -> BiliQRPollState {
        let encoded = BiliWBISigner.percentEncode(key)
        let url = URL(string: "https://passport.bilibili.com/x/passport-login/web/qrcode/poll?qrcode_key=\(encoded)&source=main-fe-header")!
        let req = makeRequest(url: url)
        let (data, response) = try await session.data(for: req)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw ExtensionError("无法读取二维码登录状态。")
        }
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let inner = obj["data"] as? [String: Any] ?? [:]
        let code = inner["code"] as? Int ?? -1
        switch code {
        case 86101: return .waiting
        case 86090: return .scanned
        case 86038: return .expired
        case 0:
            let cookies = BiliURLHelper.parseCookies(from: http)
            guard let sessdata = cookies["SESSDATA"], !sessdata.isEmpty else {
                return .unknown(0, "登录成功但响应未包含 SESSDATA")
            }
            var buvid3 = cookies["buvid3"] ?? ""
            if buvid3.isEmpty {
                buvid3 = (try? await fetchBuvid3()) ?? ""
            }
            var cred = BiliCredential(
                sessdata: sessdata,
                biliJct: cookies["bili_jct"] ?? "",
                dedeUserID: cookies["DedeUserID"] ?? "",
                buvid3: buvid3,
                username: nil,
                uid: Int64(cookies["DedeUserID"] ?? "")
            )
            if let verified = try? await verifyCredential(cred) {
                cred = verified
            }
            return .succeeded(cred)
        default:
            return .unknown(code, inner["message"] as? String ?? "")
        }
    }

    private func fetchBuvid3() async throws -> String {
        let url = URL(string: "https://api.bilibili.com/x/frontend/finger/spi")!
        let obj = try await fetchJSON(url: url)
        let data = obj["data"] as? [String: Any]
        return data?["b_3"] as? String ?? ""
    }

    func verifyCredential(_ credential: BiliCredential) async throws -> BiliCredential {
        let url = URL(string: "https://api.bilibili.com/x/web-interface/nav")!
        let obj = try await fetchJSON(url: url, credential: credential)
        let data = try requireBiliData(obj)
        guard data["isLogin"] as? Bool == true else {
            throw ExtensionError("B 站登录已失效，请重新扫码登录。")
        }
        var updated = credential
        updated.username = data["uname"] as? String
        if let mid = data["mid"] as? Int64 { updated.uid = mid }
        else if let mid = data["mid"] as? Int { updated.uid = Int64(mid) }
        if let wbi = data["wbi_img"] as? [String: Any],
           let img = wbi["img_url"] as? String,
           let sub = wbi["sub_url"] as? String {
            let mk = BiliWBISigner.mixinKey(imgURL: img, subURL: sub)
            if !mk.isEmpty { cachedMixinKey = (mk, Date()) }
        }
        return updated
    }

    // MARK: - WBI Key Cache

    func currentMixinKey(credential: BiliCredential?) async throws -> String {
        if let cached = cachedMixinKey, Date().timeIntervalSince(cached.fetchedAt) < 7200 {
            return cached.key
        }
        let url = URL(string: "https://api.bilibili.com/x/web-interface/nav")!
        let obj = try await fetchJSON(url: url, credential: credential)
        let data = obj["data"] as? [String: Any] ?? [:]
        guard let wbi = data["wbi_img"] as? [String: Any],
              let img = wbi["img_url"] as? String,
              let sub = wbi["sub_url"] as? String else {
            throw ExtensionError("无法获取 B 站 WBI 签名密钥。")
        }
        let key = BiliWBISigner.mixinKey(imgURL: img, subURL: sub)
        guard !key.isEmpty else { throw ExtensionError("B 站 WBI 签名密钥无效。") }
        cachedMixinKey = (key, Date())
        return key
    }

    // MARK: - Search, Popular, View, Subtitle, Comments

    func searchVideos(keyword: String, page: Int = 1, order: String = "pubdate", credential: BiliCredential?) async throws -> [BiliVideoSummary] {
        let mk = try await currentMixinKey(credential: credential)
        let query = BiliWBISigner.signedQuery(params: [
            "search_type": "video",
            "keyword": keyword,
            "order": order,
            "page": String(max(1, page)),
            "page_size": "15"
        ], mixinKey: mk)
        let url = URL(string: "https://api.bilibili.com/x/web-interface/wbi/search/type?\(query)")!
        let obj = try await fetchJSON(url: url, credential: credential)
        let data = try requireBiliData(obj)
        let rows = data["result"] as? [[String: Any]] ?? []
        return rows.compactMap { row -> BiliVideoSummary? in
            guard let bvid = row["bvid"] as? String, !bvid.isEmpty else { return nil }
            let aid = (row["aid"] as? Int64) ?? Int64(row["aid"] as? Int ?? 0)
            let rawTitle = row["title"] as? String ?? ""
            let title = BiliURLHelper.stripHTMLTags(rawTitle)
            let upName = row["author"] as? String ?? ""
            let upMid = (row["mid"] as? Int64) ?? Int64(row["mid"] as? Int ?? 0)
            let cover = BiliURLHelper.normalizeHTTPS(row["pic"] as? String ?? "")
            let dur = row["duration"] as? String ?? ""
            let play = (row["play"] as? Int64) ?? Int64(row["play"] as? Int ?? 0)
            let pub = TimeInterval((row["pubdate"] as? Int64) ?? Int64(row["pubdate"] as? Int ?? 0))
            let desc = row["description"] as? String ?? ""
            return BiliVideoSummary(
                bvid: bvid, aid: aid, cid: 0, title: title, upName: upName, upMid: upMid,
                coverURL: cover, durationText: dur, playCount: play, pubDate: pub, description: desc
            )
        }
    }

    func hotVideos(page: Int = 1, credential: BiliCredential?) async throws -> [BiliVideoSummary] {
        let url = URL(string: "https://api.bilibili.com/x/web-interface/popular?pn=\(max(1, page))&ps=20")!
        let obj = try await fetchJSON(url: url, credential: credential)
        let data = try requireBiliData(obj)
        let list = data["list"] as? [[String: Any]] ?? []
        return list.compactMap(Self.parseViewDict)
    }

    /// Best-effort fetch of recently watched video BVIDs from the logged-in Bilibili account so we never re-recommend watched videos.
    func watchHistoryBVIDs(limit: Int = 30, credential: BiliCredential?) async -> Set<String> {
        guard let credential, credential.isValid else { return [] }
        let ps = max(1, min(30, limit))
        let url = URL(string: "https://api.bilibili.com/x/web-interface/history/cursor?ps=\(ps)&type=archive")!
        guard let obj = try? await fetchJSON(url: url, credential: credential),
              let data = try? requireBiliData(obj),
              let list = data["list"] as? [[String: Any]] else {
            return []
        }
        var out = Set<String>()
        for item in list {
            if let history = item["history"] as? [String: Any],
               let bvid = history["bvid"] as? String, !bvid.isEmpty {
                out.insert(bvid)
            } else if let bvid = item["bvid"] as? String, !bvid.isEmpty {
                out.insert(bvid)
            }
        }
        return out
    }

    func videoInfo(bvid: String, credential: BiliCredential?) async throws -> BiliVideoSummary {
        let encoded = BiliWBISigner.percentEncode(bvid)
        let url = URL(string: "https://api.bilibili.com/x/web-interface/view?bvid=\(encoded)")!
        let obj = try await fetchJSON(url: url, credential: credential)
        let data = try requireBiliData(obj)
        guard let summary = Self.parseViewDict(data) else {
            throw ExtensionError("无法解析视频信息：\(bvid)")
        }
        return summary
    }

    private static func parseViewDict(_ dict: [String: Any]) -> BiliVideoSummary? {
        guard let bvid = dict["bvid"] as? String, !bvid.isEmpty else { return nil }
        let aid = (dict["aid"] as? Int64) ?? Int64(dict["aid"] as? Int ?? 0)
        var cid = (dict["cid"] as? Int64) ?? Int64(dict["cid"] as? Int ?? 0)
        if cid == 0, let pages = dict["pages"] as? [[String: Any]], let first = pages.first {
            cid = (first["cid"] as? Int64) ?? Int64(first["cid"] as? Int ?? 0)
        }
        let title = dict["title"] as? String ?? ""
        let owner = dict["owner"] as? [String: Any]
        let upName = owner?["name"] as? String ?? ""
        let upMid = (owner?["mid"] as? Int64) ?? Int64(owner?["mid"] as? Int ?? 0)
        let cover = BiliURLHelper.normalizeHTTPS(dict["pic"] as? String ?? "")
        let durSec = dict["duration"] as? Int ?? 0
        let stat = dict["stat"] as? [String: Any]
        let play = (stat?["view"] as? Int64) ?? Int64(stat?["view"] as? Int ?? 0)
        let pub = TimeInterval((dict["pubdate"] as? Int64) ?? Int64(dict["pubdate"] as? Int ?? 0))
        let desc = dict["desc"] as? String ?? ""
        return BiliVideoSummary(
            bvid: bvid, aid: aid, cid: cid, title: title, upName: upName, upMid: upMid,
            coverURL: cover, durationText: BiliURLHelper.formatDuration(durSec),
            playCount: play, pubDate: pub, description: desc
        )
    }

    func videoSubtitle(bvid: String, cid knownCID: Int64? = nil, credential: BiliCredential?) async throws -> BiliSubtitleResult {
        let cid: Int64
        if let knownCID, knownCID > 0 {
            cid = knownCID
        } else {
            cid = try await videoInfo(bvid: bvid, credential: credential).cid
        }
        guard cid > 0 else { return BiliSubtitleResult(text: "", sampled: false, trackLang: "") }
        let mk = try await currentMixinKey(credential: credential)
        let query = BiliWBISigner.signedQuery(params: ["bvid": bvid, "cid": String(cid)], mixinKey: mk)
        let url = URL(string: "https://api.bilibili.com/x/player/wbi/v2?\(query)")!
        let obj = try await fetchJSON(url: url, credential: credential)
        let data = try requireBiliData(obj)
        let subtitle = data["subtitle"] as? [String: Any]
        let tracks = (subtitle?["subtitles"] as? [[String: Any]] ?? []).filter {
            guard let u = $0["subtitle_url"] as? String else { return false }
            return !u.isEmpty
        }
        let chosen = tracks.first(where: { ($0["lan"] as? String ?? "").lowercased().hasPrefix("zh") })
            ?? tracks.first(where: { ($0["lan"] as? String ?? "").lowercased().contains("zh") })
            ?? tracks.first
        guard let chosen, let rawSubURL = chosen["subtitle_url"] as? String else {
            return BiliSubtitleResult(text: "", sampled: false, trackLang: "")
        }
        let normalized = BiliURLHelper.normalizeHTTPS(rawSubURL)
        guard let subURL = URL(string: normalized), BiliURLHelper.isAllowedSubtitleHost(subURL) else {
            return BiliSubtitleResult(text: "", sampled: false, trackLang: "")
        }
        // Fetch subtitle JSON without credentials (matching ChromeWatch security rule)
        let subObj = try await fetchJSON(url: subURL, credential: nil)
        let body = subObj["body"] as? [[String: Any]] ?? []
        let lines = body.compactMap { cue -> String? in
            guard let content = cue["content"] as? String else { return nil }
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let lang = chosen["lan"] as? String ?? ""
        guard !lines.isEmpty else { return BiliSubtitleResult(text: "", sampled: false, trackLang: lang) }
        let full = lines.joined(separator: "\n")
        if full.count <= 18_000 {
            return BiliSubtitleResult(text: full, sampled: false, trackLang: lang)
        }
        let count = min(140, lines.count)
        let sampled = (0..<count).map { i -> String in
            let idx = i * (lines.count - 1) / max(1, count - 1)
            return String(lines[idx].prefix(140))
        }.joined(separator: "\n")
        return BiliSubtitleResult(text: sampled, sampled: true, trackLang: lang)
    }

    func topComments(bvid: String, aid knownAID: Int64? = nil, limit: Int = 15, credential: BiliCredential?) async throws -> [BiliComment] {
        let aid: Int64
        if let knownAID, knownAID > 0 { aid = knownAID }
        else { aid = try await videoInfo(bvid: bvid, credential: credential).aid }
        guard aid > 0 else { return [] }
        let mk = try await currentMixinKey(credential: credential)
        let query = BiliWBISigner.signedQuery(params: [
            "oid": String(aid),
            "type": "1",
            "mode": "3", // hot comments
            "ps": String(min(20, max(1, limit)))
        ], mixinKey: mk)
        let url = URL(string: "https://api.bilibili.com/x/v2/reply/wbi/main?\(query)")!
        let obj = try await fetchJSON(url: url, credential: credential)
        let data = try requireBiliData(obj)
        let replies = data["replies"] as? [[String: Any]] ?? []
        return replies.prefix(limit).compactMap { r -> BiliComment? in
            let rpid = (r["rpid"] as? Int64) ?? Int64(r["rpid"] as? Int ?? 0)
            let member = r["member"] as? [String: Any]
            let author = member?["uname"] as? String ?? ""
            let content = r["content"] as? [String: Any]
            let msg = content?["message"] as? String ?? ""
            let likes = (r["like"] as? Int64) ?? Int64(r["like"] as? Int ?? 0)
            return msg.isEmpty ? nil : BiliComment(rpid: rpid, author: author, message: msg, likes: likes)
        }
    }

    // MARK: - Optional Bilibili DM & Comment Posting (Opt-In Only)

    func listDMSessions(credential: BiliCredential) async throws -> [BiliDMSession] {
        let url = URL(string: "https://api.vc.bilibili.com/session_svr/v1/session_svr/get_sessions?session_type=1&group_id=0&Build=0&mobi_app=web")!
        let obj = try await fetchJSON(url: url, credential: credential, referer: "https://message.bilibili.com/")
        let data = try requireBiliData(obj)
        let list = data["session_list"] as? [[String: Any]] ?? []
        return list.compactMap { s -> BiliDMSession? in
            let uid = (s["talker_id"] as? Int64) ?? Int64(s["talker_id"] as? Int ?? 0)
            guard uid > 0 else { return nil }
            let unread = s["unread_count"] as? Int ?? 0
            let lastMsg = s["last_msg"] as? [String: Any]
            let ts = (lastMsg?["timestamp"] as? Int64) ?? Int64(lastMsg?["timestamp"] as? Int ?? 0)
            var preview = ""
            if let raw = lastMsg?["content"] as? String,
               let d = raw.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                preview = String((parsed["content"] as? String ?? parsed["text"] as? String ?? parsed["title"] as? String ?? "").prefix(80))
            }
            return BiliDMSession(talkerID: uid, unreadCount: unread, lastTimestamp: ts, preview: preview)
        }
    }

    func fetchDMMessages(talkerID: Int64, size: Int = 10, credential: BiliCredential) async throws -> [BiliDMMessage] {
        let count = max(1, min(50, size))
        let url = URL(string: "https://api.vc.bilibili.com/svr_sync/v1/svr_sync/fetch_session_msgs?talker_id=\(talkerID)&session_type=1&size=\(count)&build=0&mobi_app=web")!
        let obj = try await fetchJSON(url: url, credential: credential, referer: "https://message.bilibili.com/")
        let data = try requireBiliData(obj)
        let list = (data["messages"] as? [[String: Any]] ?? []).reversed()
        return list.map { m in
            let mt = m["msg_type"] as? Int ?? 1
            let sender = (m["sender_uid"] as? Int64) ?? Int64(m["sender_uid"] as? Int ?? 0)
            let ts = (m["timestamp"] as? Int64) ?? Int64(m["timestamp"] as? Int ?? 0)
            let key = (m["msg_key"] as? Int64).map(String.init)
                ?? (m["msg_key"] as? String)
                ?? (m["msg_seqno"] as? Int64).map(String.init)
                ?? String(ts)
            let raw = m["content"] as? String ?? "{}"
            var text = ""
            var sharedBV: String?
            var isCard = false
            if let d = raw.data(using: .utf8),
               let c = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                if (mt == 7 || mt == 8) && (c["jump_url"] != nil || c["bvid"] != nil || c["title"] != nil) {
                    isCard = true
                    let rawBV = c["bvid"] as? String ?? ""
                    let jump = c["jump_url"] as? String ?? ""
                    sharedBV = !rawBV.isEmpty ? rawBV : BiliURLHelper.extractBVID(from: jump)
                    let title = String((c["title"] as? String ?? c["headline"] as? String ?? c["desc"] as? String ?? "无标题").prefix(80))
                    let author = String((c["author"] as? String ?? "").prefix(30))
                    text = "[分享视频] \(title)" + (author.isEmpty ? "" : " / \(author)") + (sharedBV.map { " \($0)" } ?? "")
                } else {
                    text = c["content"] as? String ?? c["text"] as? String ?? ""
                    sharedBV = BiliURLHelper.extractBVID(from: text)
                }
            }
            if text.isEmpty { text = "[非文字消息]" }
            return BiliDMMessage(key: key, timestamp: ts, senderUID: sender, text: text, sharedBVID: sharedBV, isCard: isCard)
        }
    }

    func sendDM(to receiverUID: Int64, text: String, credential: BiliCredential) async throws {
        guard let senderUID = credential.resolvedUID, !credential.biliJct.isEmpty else {
            throw ExtensionError("发送私信需要完整的 B 站登录凭证（含 UID 与 bili_jct）。")
        }
        try await throttle()
        let url = URL(string: "https://api.vc.bilibili.com/web_im/v1/web_im/send_msg")!
        var req = makeRequest(url: url, method: "POST", credential: credential, referer: "https://message.bilibili.com/")
        req.setValue("https://message.bilibili.com", forHTTPHeaderField: "Origin")
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        let contentJSON = String(data: try JSONSerialization.data(withJSONObject: ["content": text]), encoding: .utf8) ?? "{\"content\":\"\"}"
        let devID = UUID().uuidString.uppercased()
        let ts = Int(Date().timeIntervalSince1970)
        let fields: [(String, String)] = [
            ("msg[sender_uid]", String(senderUID)),
            ("msg[receiver_id]", String(receiverUID)),
            ("msg[receiver_type]", "1"),
            ("msg[msg_type]", "1"),
            ("msg[msg_status]", "0"),
            ("msg[content]", contentJSON),
            ("msg[timestamp]", String(ts)),
            ("msg[new_face_version]", "0"),
            ("msg[dev_id]", devID),
            ("from_firework", "0"),
            ("build", "0"),
            ("mobi_app", "web"),
            ("csrf_token", credential.biliJct),
            ("csrf", credential.biliJct)
        ]
        let form = fields.map { "\(BiliWBISigner.percentEncode($0.0))=\(BiliWBISigner.percentEncode($0.1))" }.joined(separator: "&")
        req.httpBody = Data(form.utf8)
        let (data, response) = try await session.data(for: req)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ExtensionError("发送 B 站私信失败。")
        }
        _ = try requireBiliData(obj)
    }

    func postComment(bvid: String, aid knownAID: Int64? = nil, text: String, credential: BiliCredential) async throws {
        guard !credential.biliJct.isEmpty else {
            throw ExtensionError("发表评论需要完整的 B 站登录凭证（缺少 bili_jct）。")
        }
        let aid: Int64
        if let knownAID, knownAID > 0 { aid = knownAID }
        else { aid = try await videoInfo(bvid: bvid, credential: credential).aid }
        guard aid > 0 else { throw ExtensionError("无法获取视频 aid：\(bvid)") }
        try await throttle()
        let url = URL(string: "https://api.bilibili.com/x/v2/reply/add")!
        var req = makeRequest(url: url, method: "POST", credential: credential, referer: "https://www.bilibili.com/video/\(bvid)/")
        req.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        let fields: [(String, String)] = [
            ("oid", String(aid)),
            ("type", "1"),
            ("message", text),
            ("plat", "1"),
            ("csrf", credential.biliJct)
        ]
        let form = fields.map { "\(BiliWBISigner.percentEncode($0.0))=\(BiliWBISigner.percentEncode($0.1))" }.joined(separator: "&")
        req.httpBody = Data(form.utf8)
        let (data, response) = try await session.data(for: req)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ExtensionError("发送 B 站评论失败。")
        }
        _ = try requireBiliData(obj)
    }
}
