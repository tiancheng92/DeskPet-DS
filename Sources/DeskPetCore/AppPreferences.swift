import AppKit

// Restores persisted settings, chat history and panel preferences at launch.
extension DeskPet {
    func restoreDatabase() {
        do {
            let database = try testing ? ChatStore(path: ":memory:") : ChatStore.openLocal()
            store = database
            agendaItem.state = try database.setting("agenda.enabled") == Data([0]) ? .off : .on
            if let data = try database.setting("agenda.inbox") {
                agendaInbox = try JSONDecoder().decode(AgendaInbox.self, from: data)
            } else if let data = try database.setting("agenda.shown") {
                agendaInbox.seen = try JSONDecoder().decode([String: Date].self, from: data)
            }
            try restorePanelPreferences(from: database)
            if !testing, let saved = try database.setting("deepseek.key"), !saved.isEmpty {
                key = String(data: saved, encoding: .utf8)
                chat.status.stringValue = "DeepSeek 已配置"
            }
            history = try database.page(limit: 12, deliveredOnly: true).map(\.turn)
            // Defer building Markdown rows into the hidden chat panel until it is first shown. Rows appended
            // before then (greetings, B 站 results) are newer than this bound, so the lazy page won't duplicate them.
            transcriptBound = try database.page(limit: 1).first.map { $0.id + 1 }
            transcriptLoaded = transcriptBound == nil
            let library = try getLibrary()
            pet.resize(percent: library.sizePercent)
            pet.performanceMode = library.performanceMode
            pet.autonomyLevel = library.autonomyLevel
            if !testing && library.rememberPosition,
               let data = try database.setting("pet.lastPosition.v1"),
               let saved = try? JSONDecoder().decode(SavedPetPosition.self, from: data) {
                pet.restorePosition(saved)
            }
            library.attendance.check()
            if !testing {
                hotKeys.apply(library.hotKeys)
                windowPerch.anyWindowThrowEnabled = library.anyWindowPerch
            }
            updateBondBadge(library.affection)
            if try database.setting("pet.sleeping") == Data([1]) { pet.play(.sleep) }
        } catch { reportStoreError(error) }
    }

    func updateBondBadge(_ affection: AffectionState) {
        let tier = affection.tier
        if tier.level >= 2 {
            chat.bondBadge.stringValue = "· Lv.\(tier.level) \(tier.title)"
            chat.bondBadge.isHidden = false
        } else {
            chat.bondBadge.isHidden = true
        }
    }

    static let chatFontScaleKey = "chat.fontScale"

    /// Saves the chat font scale (changed with ⌘+ / ⌘− in the chat or in settings) and mirrors it into settings.
    func persistChatFontScale(_ scale: Double) {
        library?.setChatFontScale(scale)
        do { try store?.setValue(scale, for: Self.chatFontScaleKey) }
        catch { reportStoreError(error) }
    }

    func restorePanelPreferences(from database: ChatStore, hasScreenAccess: () -> Bool = CGPreflightScreenCaptureAccess) throws {
        if let scale = try database.value(Double.self, for: Self.chatFontScaleKey), scale.isFinite {
            chat.chatFontScale = CGFloat(scale)
        }
        chat.fontScaleChanged = { [weak self] scale in self?.persistChatFontScale(Double(scale)) }
        chat.sizeChanged = { [weak self] size in
            do { try database.setValue(size, for: "chat.size") }
            catch { self?.reportStoreError(error) }
        }
        if let data = try database.setting("chat.size"),
           let size = try? JSONDecoder().decode(CGSize.self, from: data),
           size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 {
            chat.preferredSize = size
            if let screen = pet.panel.screen ?? NSScreen.screens.first { chat.fit(to: screen.visibleFrame.size) }
        }
        if let data = try database.setting("watch.mode"),
           let value = String(data: data, encoding: .utf8), let mode = ChromeWatch.Mode(rawValue: value) {
            if mode == .off || hasScreenAccess() {
                applyWatchMode(mode)
            } else {
                watchItem.toolTip = "恢复陪看需要屏幕录制权限，点此重新启用。"
            }
        }
    }
}
