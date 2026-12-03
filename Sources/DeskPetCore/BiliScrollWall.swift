import AppKit
import ImageIO
import SwiftUI

// MARK: - Asynchronous Bounded Thumbnail Cache (Downsampled + Deterministic LRU)

@MainActor
final class BiliCoverCache: ObservableObject {
    static let shared = BiliCoverCache()

    @Published private(set) var images: [String: NSImage] = [:]
    private var lruOrder: [String] = []
    private var inFlight: Set<String> = []
    private var failedURLs: Set<String> = []
    private var waiters: [String: [@MainActor (NSImage?) -> Void]] = [:]
    private let maxEntries = 72

    func cachedImage(for urlString: String) -> NSImage? {
        guard !urlString.isEmpty else { return nil }
        return images[urlString]
    }

    func fetchThumbnail(for urlString: String, completion: @escaping @MainActor (NSImage?) -> Void) {
        guard !urlString.isEmpty else { completion(nil); return }
        if let existing = images[urlString] {
            completion(existing)
            return
        }
        if failedURLs.contains(urlString) {
            completion(nil)
            return
        }
        waiters[urlString, default: []].append(completion)
        loadIfNeeded(urlString)
    }

    func loadIfNeeded(_ urlString: String) {
        guard !urlString.isEmpty,
              images[urlString] == nil,
              !inFlight.contains(urlString),
              !failedURLs.contains(urlString),
              let url = URL(string: BiliURLHelper.normalizeHTTPS(urlString)) else {
            return
        }
        inFlight.insert(urlString)
        Task.detached(priority: .utility) {
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            req.setValue(BiliScrollClient.userAgent, forHTTPHeaderField: "User-Agent")

            let thumbnail: NSImage? = await {
                guard let (data, resp) = try? await URLSession.shared.data(for: req),
                      let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      data.count <= 8 * 1024 * 1024 else { return nil }
                return Self.decodeThumbnail(from: data, maxPixelSize: 560)
            }()

            await MainActor.run {
                let cache = BiliCoverCache.shared
                cache.inFlight.remove(urlString)
                if let thumbnail {
                    cache.store(thumbnail, for: urlString)
                } else {
                    cache.failedURLs.insert(urlString)
                }
                let callbacks = cache.waiters.removeValue(forKey: urlString) ?? []
                for cb in callbacks { cb(thumbnail) }
            }
        }
    }

    private func store(_ image: NSImage, for key: String) {
        images[key] = image
        lruOrder.removeAll { $0 == key }
        lruOrder.append(key)
        while lruOrder.count > maxEntries {
            let evicted = lruOrder.removeFirst()
            images.removeValue(forKey: evicted)
        }
    }

    func trim(to limit: Int) {
        let keep = max(0, limit)
        while lruOrder.count > keep {
            let evicted = lruOrder.removeFirst()
            images.removeValue(forKey: evicted)
        }
        if keep == 0 {
            failedURLs.removeAll()
        }
    }

    nonisolated private static func decodeThumbnail(from data: Data, maxPixelSize: Int) -> NSImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
            }
        }
        return NSImage(data: data)
    }
}

private struct BiliCoverThumbnailView: View {
    let urlString: String
    @ObservedObject var cache: BiliCoverCache = .shared

    var body: some View {
        Color.clear
            .frame(height: 126)
            .overlay {
                if let cover = cache.cachedImage(for: urlString) {
                    Image(nsImage: cover)
                        .resizable()
                        .scaledToFill()
                } else {
                    LinearGradient(
                        colors: [Color(nsColor: ChatPalette.ink).opacity(0.22), Color.secondary.opacity(0.14)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .overlay(
                        Image(systemName: "play.rectangle.fill")
                            .font(.title2)
                            .foregroundStyle(.secondary.opacity(0.6))
                    )
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm))
            .onAppear { cache.loadIfNeeded(urlString) }
            .onChange(of: urlString) { cache.loadIfNeeded(urlString) }
    }
}

// MARK: - Card Wall View Model (Zero @State)

@MainActor
final class BiliWallState: ObservableObject {
    @Published var tierFilter: Int = 0   // 0=全部 1=值得看 2=可以看 3=不值当
    @Published var statusFilter: Int = 0 // 0=全部 1=挑了 2=评论 3=跳过
    @Published var searchText: String = ""
    @Published var page: Int = 0
    @Published var toastText: String = ""
    @Published var hoveredBVID: String?

    private var cachedFilterKey: (count: Int, firstID: String?, tier: Int, status: Int, query: String)?
    private var cachedFiltered: [BiliSeenVideo] = []

    let pageSize = 12

    var selectedTier: BiliVideoTier? {
        switch tierFilter {
        case 1: return .worthWatching
        case 2: return .okay
        case 3: return .notWorth
        default: return nil
        }
    }

    var selectedStatus: BiliVideoStatus? {
        switch statusFilter {
        case 1: return .picked
        case 2: return .commented
        case 3: return .skipped
        default: return nil
        }
    }

    func filtered(_ all: [BiliSeenVideo]) -> [BiliSeenVideo] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key = (all.count, all.first?.bvid, tierFilter, statusFilter, q)
        if let cached = cachedFilterKey,
           cached.count == key.0, cached.firstID == key.1, cached.tier == key.2, cached.status == key.3, cached.query == key.4 {
            return cachedFiltered
        }
        let result = all.filter { v in
            if let t = selectedTier, v.tier != t { return false }
            if let s = selectedStatus, v.status != s { return false }
            if !q.isEmpty {
                let hay = "\(v.title) \(v.upName) \(v.reason) \(v.oneLiner) \(v.bvid)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
        cachedFilterKey = key
        cachedFiltered = result
        return result
    }

    func showToast(_ msg: String) {
        toastText = msg
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if self?.toastText == msg { self?.toastText = "" }
        }
    }
}

// MARK: - Native Card Wall View

struct BiliScrollWallView: View {
    /// Two 228pt card columns plus the filter bar fit at this size.
    static let minimumWindowSize = NSSize(width: 600, height: 460)

    @ObservedObject var manager: BiliScrollManager
    @ObservedObject var wallState: BiliWallState

    let onRunToggle: () -> Void
    let onOpenSettings: () -> Void
    let onAskPet: (BiliSeenVideo) -> Void

    private let columns = [GridItem(.adaptive(minimum: 228, maximum: 310), spacing: 12)]

    var body: some View {
        let filtered = wallState.filtered(manager.seenVideos)
        let pageCount = max(1, (filtered.count + wallState.pageSize - 1) / wallState.pageSize)
        let safePage = min(wallState.page, pageCount - 1)
        let start = safePage * wallState.pageSize
        let end = min(filtered.count, start + wallState.pageSize)
        let pageItems = start < end ? Array(filtered[start..<end]) : []
        let worthTotal = manager.seenVideos.filter { $0.tier == .worthWatching && $0.status != .skipped }.count

        VStack(alignment: .leading, spacing: 10) {
            headerBar(total: manager.seenVideos.count, worthTotal: worthTotal)

            if manager.isRunning || !manager.progressText.isEmpty {
                progressBanner
            }

            filterBar

            if pageItems.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(pageItems) { video in
                            BiliVideoCard(
                                video: video,
                                isHovered: wallState.hoveredBVID == video.bvid,
                                onHoverChange: { hovering in
                                    wallState.hoveredBVID = hovering ? video.bvid : (wallState.hoveredBVID == video.bvid ? nil : wallState.hoveredBVID)
                                },
                                onOpen: {
                                    if let url = video.webURL { NSWorkspace.shared.open(url) }
                                },
                                onAskPet: { onAskPet(video) },
                                onCopyNote: {
                                    let md = BiliMarkdownExporter.formatVideoNoteMarkdown(video: video)
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(md, forType: .string)
                                    wallState.showToast("已复制「\(String(video.title.prefix(16)))」的 Markdown 笔记")
                                },
                                onDelete: {
                                    manager.deleteVideo(bvid: video.bvid)
                                }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            footerBar(filteredCount: filtered.count, page: safePage, pageCount: pageCount)
        }
        .padding(14)
        .background(Color(nsColor: ChatPalette.paper))
        .onAppear { manager.reloadFromStore() }
    }

    private func headerBar(total: Int, worthTotal: Int) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("大肥鱼刷过的 B 站")
                    .font(Font(DeskPetTheme.Font.title(20)))
                    .foregroundStyle(Color(nsColor: ChatPalette.ink))
                Text("共 \(total) 条记录 · 值得看 \(worthTotal) 条 · \(manager.isLoggedIn ? (manager.credential?.username ?? "已登录") : "未登录")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(manager.isRunning ? "停止本轮" : "现在刷一轮") {
                onRunToggle()
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(nsColor: manager.isRunning ? DeskPetTheme.Palette.warningBadge : ChatPalette.ocean))

            Button("设置…") {
                onOpenSettings()
            }
            .buttonStyle(.bordered)
        }
    }

    private var progressBanner: some View {
        HStack(spacing: 8) {
            if manager.isRunning {
                ProgressView()
                    .controlSize(.small)
            }
            Text(manager.progressText)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color(nsColor: ChatPalette.ink))
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(nsColor: ChatPalette.sky).opacity(0.45), in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm, style: .continuous)
                .strokeBorder(Color(nsColor: ChatPalette.seam).opacity(0.75), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            Picker("档位", selection: $wallState.tierFilter) {
                Text("全部档位").tag(0)
                Text("值得看").tag(1)
                Text("可以看").tag(2)
                Text("不值当").tag(3)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 270)
            .onChange(of: wallState.tierFilter) { wallState.page = 0 }

            Picker("状态", selection: $wallState.statusFilter) {
                Text("全部状态").tag(0)
                Text("挑了").tag(1)
                Text("已评论").tag(2)
                Text("跳过").tag(3)
            }
            .labelsHidden()
            .frame(width: 96)
            .onChange(of: wallState.statusFilter) { wallState.page = 0 }

            TextField("搜索标题 / UP / 理由 / BV 号", text: $wallState.searchText)
                .textFieldStyle(.roundedBorder)
                .onChange(of: wallState.searchText) { wallState.page = 0 }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "play.tv")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text(manager.seenVideos.isEmpty ? "大肥鱼还没有刷过 B 站" : "当前筛选条件下没有匹配的视频")
                .font(.headline)
            Text(manager.seenVideos.isEmpty ? "点击右上角「现在刷一轮」，或先到设置里扫码登录并配置兴趣关键词。" : "可以切换档位、状态或清空搜索关键词。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func footerBar(filteredCount: Int, page: Int, pageCount: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: wallState.toastText.isEmpty ? "sparkles" : "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(Color(nsColor: ChatPalette.ink))
            Text(wallState.toastText.isEmpty ? "点击封面或标题在浏览器打开，或让大肥鱼陪你细聊。" : wallState.toastText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if filteredCount > wallState.pageSize {
                HStack(spacing: 8) {
                    Button("上一页") { wallState.page = max(0, page - 1) }
                        .disabled(page == 0)
                    Text("第 \(page + 1) / \(pageCount) 页")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("下一页") { wallState.page = min(pageCount - 1, page + 1) }
                        .disabled(page >= pageCount - 1)
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(nsColor: ChatPalette.codePaper).opacity(0.75), in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DeskPetTheme.Radius.sm, style: .continuous)
                .strokeBorder(Color(nsColor: ChatPalette.seam).opacity(0.65), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

private struct BiliVideoCard: View {
    let video: BiliSeenVideo
    let isHovered: Bool
    let onHoverChange: (Bool) -> Void
    let onOpen: () -> Void
    let onAskPet: () -> Void
    let onCopyNote: () -> Void
    let onDelete: () -> Void

    private var tierColor: Color {
        Color(nsColor: DeskPetTheme.Palette.tier(video.tier))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                Button(action: onOpen) {
                    BiliCoverThumbnailView(urlString: video.coverURL)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("在浏览器打开「\(video.title)」")

                HStack(spacing: 4) {
                    Text(video.tier.rawValue)
                        .font(Font(DeskPetTheme.Font.badge))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(tierColor, in: Capsule())
                        .accessibilityLabel("档位：\(video.tier.rawValue)")

                    if video.status == .commented {
                        Text("已评")
                            .font(Font(DeskPetTheme.Font.badge))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color(nsColor: DeskPetTheme.Palette.warningBadge), in: Capsule())
                            .accessibilityLabel("已评论")
                    } else if video.status == .skipped {
                        Text("跳过")
                            .font(Font(DeskPetTheme.Font.badge))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color(nsColor: DeskPetTheme.Palette.neutralBadge), in: Capsule())
                            .accessibilityLabel("已跳过")
                    }

                    Spacer()

                    if !video.durationText.isEmpty {
                        Text(video.durationText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.xs))
                    }
                }
                .padding(6)
            }

            Button(action: onOpen) {
                Text(video.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                if !video.upName.isEmpty {
                    Text(video.upName)
                        .lineLimit(1)
                }
                if video.playCount > 0 {
                    Text("· \(BiliMarkdownExporter.formatPlayCount(video.playCount))")
                }
                Spacer()
                Text(video.runDate)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            let snippet = !video.oneLiner.isEmpty ? video.oneLiner : video.reason
            if !snippet.isEmpty {
                Text(snippet)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .topLeading)
            }

            HStack(spacing: 6) {
                Button("细讲", action: onAskPet)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("复制笔记", action: onCopyNote)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Spacer()
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("从本地记录中删除此视频")
                .accessibilityLabel("删除「\(video.title)」")
            }
        }
        .padding(10)
        .background(Color(nsColor: ChatPalette.rice), in: RoundedRectangle(cornerRadius: DeskPetTheme.Radius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DeskPetTheme.Radius.md, style: .continuous)
                .strokeBorder(
                    isHovered ? Color(nsColor: ChatPalette.ocean).opacity(0.85) : Color(nsColor: ChatPalette.seam).opacity(0.85),
                    lineWidth: isHovered ? 1.5 : 1
                )
        )
        .shadow(color: Color.black.opacity(isHovered ? 0.10 : 0.04), radius: isHovered ? 6 : 2, y: isHovered ? 2 : 1)
        .onHover(perform: onHoverChange)
    }
}
