import AppKit

// Menu-bar menu wiring. The AppKit objects live in `StatusMenuController`; these forwarders keep the
// names other `DeskPet` extensions (and the self-test) already use.
extension DeskPet {
    var menu: NSMenu { statusMenu.menu }
    var statusItem: NSStatusItem! { statusMenu.statusItem }
    var pauseItem: NSMenuItem! {
        get { statusMenu.pauseItem }
        set { statusMenu.pauseItem = newValue }
    }
    var sleepItem: NSMenuItem! {
        get { statusMenu.sleepItem }
        set { statusMenu.sleepItem = newValue }
    }
    var hidePetItem: NSMenuItem! {
        get { statusMenu.hidePetItem }
        set { statusMenu.hidePetItem = newValue }
    }
    var focusMenuItem: NSMenuItem! {
        get { statusMenu.focusMenuItem }
        set { statusMenu.focusMenuItem = newValue }
    }
    var stopFocusItem: NSMenuItem! {
        get { statusMenu.stopFocusItem }
        set { statusMenu.stopFocusItem = newValue }
    }
    var windowPerchItem: NSMenuItem! {
        get { statusMenu.windowPerchItem }
        set { statusMenu.windowPerchItem = newValue }
    }
    var biliRunItem: NSMenuItem! {
        get { statusMenu.biliRunItem }
        set { statusMenu.biliRunItem = newValue }
    }
    var agendaItem: NSMenuItem! {
        get { statusMenu.agendaItem }
        set { statusMenu.agendaItem = newValue }
    }
    var watchItem: NSMenuItem! {
        get { statusMenu.watchItem }
        set { statusMenu.watchItem = newValue }
    }
    var subtitlesItem: NSMenuItem! {
        get { statusMenu.subtitlesItem }
        set { statusMenu.subtitlesItem = newValue }
    }

    func setupMenus() {
        StatusMenuController.installMainMenu()
        statusMenu.build(for: self)
    }

    func updateStatusBarBadge() {
        statusMenu.updateBadge(
            focusRemaining: focusRemainingText,
            isBreak: focusTimer.isBreak,
            biliRunning: library?.biliScroll.isRunning == true,
            petHidden: petHidden
        )
    }

    func updateWindowPerchMenuItem() {
        statusMenu.updateWindowPerch(following: windowPerch.followFrontmostWindow)
    }
}
