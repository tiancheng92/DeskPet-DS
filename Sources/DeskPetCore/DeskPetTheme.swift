import AppKit
import SwiftUI

/// Shared design tokens for every DeskPet surface (chat, bubbles, toasts, tray, settings, mini games).
/// Colors live in `ChatPalette`; this file adds the semantic layer on top of it.
enum DeskPetTheme {
    // MARK: Corner radii
    enum Radius {
        /// Small chips, pills, inline code.
        static let xs: CGFloat = 6
        /// Buttons, cards inside a list, attachment chips.
        static let sm: CGFloat = 9
        /// Composer, grouped cards, mini-game boards.
        static let md: CGFloat = 12
        /// Floating surfaces: toast, tray, speech bubble.
        static let lg: CGFloat = 14
        /// Top-level windows: chat, settings, dialogs, info panels.
        static let window: CGFloat = 16
    }

    // MARK: Spacing
    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 7
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
    }

    // MARK: Typography
    enum Font {
        /// Window / panel heading in the pet's hand-written face.
        @MainActor static var windowTitle: NSFont { title(16) }
        /// Dialog / onboarding heading.
        @MainActor static var dialogTitle: NSFont { title(18) }
        /// Section heading inside a panel.
        @MainActor static var sectionTitle: NSFont { title(15) }
        @MainActor static var body: NSFont { .deskPetUI }
        @MainActor static let caption = NSFont.systemFont(ofSize: 11, weight: .medium)
        @MainActor static let badge = NSFont.systemFont(ofSize: 10, weight: .semibold)

        @MainActor static func title(_ size: CGFloat) -> NSFont {
            NSFontManager.shared.convert(.speechBubbleText, toSize: size)
        }
    }

    // MARK: Semantic colors (all appearance-aware, including Increase Contrast)
    enum Palette {
        static let border = adaptive(ChatPalette.seam, alpha: 0.9, highContrast: .labelColor)
        static let borderSubtle = adaptive(ChatPalette.seam, alpha: 0.45, highContrast: .secondaryLabelColor)
        static let fillSubtle = adaptive(ChatPalette.sky, alpha: 0.55, highContrast: ChatPalette.sky)
        static let bannerForeground = NSColor(white: 1, alpha: 0.9)
        static let bannerButtonFill = NSColor(white: 1, alpha: 0.16)

        /// `base` at `alpha`, or a solid stronger color when the user enabled Increase Contrast.
        static func adaptive(_ base: NSColor, alpha: CGFloat, highContrast: NSColor) -> NSColor {
            NSColor(name: nil) { appearance in
                isHighContrast(appearance) ? highContrast : base.withAlphaComponent(alpha)
            }
        }

        static func isHighContrast(_ appearance: NSAppearance) -> Bool {
            let match = appearance.bestMatch(from: [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua, .aqua, .darkAqua])
            return match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
        }

        /// Solid, readable pill colors for Bilibili verdicts (white text on top passes 4.5:1 in both appearances).
        static func tier(_ tier: BiliVideoTier) -> NSColor {
            switch tier {
            case .worthWatching: return pair(light: 0x1A7F4B, dark: 0x1F8A52)
            case .okay: return pair(light: 0x2463A6, dark: 0x2D6DB5)
            case .notWorth: return pair(light: 0x5F6B78, dark: 0x5A6673)
            }
        }

        /// Badge for "already commented" etc. (white text, ≥4.5:1).
        static let warningBadge = pair(light: 0xA14C00, dark: 0xB35A0A)
        /// Neutral badge such as "skipped" (white text, ≥4.5:1).
        static let neutralBadge = pair(light: 0x4A4F57, dark: 0x505662)

        static func pair(light: Int, dark: Int) -> NSColor {
            NSColor(name: nil) { appearance in
                let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                               blue: CGFloat(rgb & 255) / 255, alpha: 1)
            }
        }
    }

    // MARK: Motion
    enum Motion {
        static let fadeIn: TimeInterval = 0.16
        static let fadeOut: TimeInterval = 0.14

        @MainActor static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    }
}

@MainActor
extension NSWindow {
    /// Orders the window front with a short fade (instant when Reduce Motion is on).
    func deskPetFadeIn(makeKey: Bool = false) {
        let animate = !DeskPetTheme.Motion.reduceMotion && !isVisible
        if animate { alphaValue = 0 }
        if makeKey { makeKeyAndOrderFront(nil) } else { orderFrontRegardless() }
        guard animate else { alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DeskPetTheme.Motion.fadeIn
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    /// Fades the window out then orders it out (instant when Reduce Motion is on).
    func deskPetFadeOut(completion: (@MainActor () -> Void)? = nil) {
        guard isVisible, !DeskPetTheme.Motion.reduceMotion else {
            orderOut(nil)
            alphaValue = 1
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = DeskPetTheme.Motion.fadeOut
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // A fade-in may have started meanwhile; only hide if still transparent.
                if let self, self.alphaValue == 0 {
                    self.orderOut(nil)
                    self.alphaValue = 1
                }
                completion?()
            }
        })
    }
}

/// The one close button used by every DeskPet surface.
@MainActor
final class PetCloseButton: NSButton {
    enum Style {
        /// On the blue tide banner (chat header, settings / info panels).
        case banner
        /// On a light/dark paper surface (feeding tray, cards).
        case surface
    }

    static let size: CGFloat = 22

    private let style: Style

    init(style: Style, label: String, target: AnyObject?, action: Selector) {
        self.style = style
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        image = NSImage(systemSymbolName: "xmark", accessibilityDescription: label)
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .bold)
        isBordered = false
        self.target = target
        self.action = action
        setAccessibilityLabel(label)
        wantsLayer = true
        layer?.cornerRadius = Self.size / 2
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.size).isActive = true
        heightAnchor.constraint(equalToConstant: Self.size).isActive = true
        refreshColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { refreshColors() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            switch style {
            case .banner:
                contentTintColor = DeskPetTheme.Palette.bannerForeground
                layer?.backgroundColor = DeskPetTheme.Palette.bannerButtonFill.cgColor
            case .surface:
                contentTintColor = .secondaryLabelColor
                layer?.backgroundColor = DeskPetTheme.Palette.fillSubtle.cgColor
            }
        }
    }
}

/// SwiftUI twin of `PetCloseButton` for SwiftUI-hosted panels.
struct PetCloseButtonView: View {
    enum Style { case banner, surface }
    let style: Style
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(style == .banner ? Color(nsColor: DeskPetTheme.Palette.bannerForeground) : Color.secondary)
                .frame(width: PetCloseButton.size, height: PetCloseButton.size)
                .background(style == .banner ? Color(nsColor: DeskPetTheme.Palette.bannerButtonFill)
                                             : Color(nsColor: DeskPetTheme.Palette.fillSubtle), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

// MARK: - Fades for windows whose `isVisible` must flip synchronously

@MainActor
private enum DeskPetFadeGhosts {
    static var live: [ObjectIdentifier: NSWindow] = [:]
}

@MainActor
extension NSWindow {
    /// `deskPetFadeIn` for windows that override their own ordering method (e.g. `makeKeyAndOrderFront`),
    /// so the override can run `super` inside `orderFront` without recursing.
    func deskPetFadeIn(ordering orderFront: () -> Void) {
        deskPetDropFadeGhost()
        let animate = !DeskPetTheme.Motion.reduceMotion && !isVisible
        if animate { alphaValue = 0 }
        orderFront()
        guard animate else { alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DeskPetTheme.Motion.fadeIn
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    /// Orders the window out *immediately* — `isVisible` is false on return, as callers and the self-test
    /// expect — while a throwaway snapshot fades away in its place (instant when Reduce Motion is on).
    func deskPetOrderOutFading() {
        deskPetBeginFadeGhost()
        orderOut(nil)
    }

    /// Places a snapshot of the window right above it and fades the snapshot out. Call this immediately
    /// before ordering the window out (useful inside an `orderOut` override that must call `super`).
    @discardableResult
    func deskPetBeginFadeGhost() -> Bool {
        deskPetDropFadeGhost()
        guard isVisible, alphaValue > 0.01, !DeskPetTheme.Motion.reduceMotion,
              let view = contentView, view.bounds.width >= 1, view.bounds.height >= 1,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        let rect = convertToScreen(view.convert(view.bounds, to: nil))
        let ghost = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        ghost.isOpaque = false
        ghost.backgroundColor = .clear
        ghost.hasShadow = hasShadow
        ghost.ignoresMouseEvents = true
        ghost.isReleasedWhenClosed = false
        ghost.hidesOnDeactivate = false
        ghost.level = level
        ghost.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        ghost.setAccessibilityElement(false)
        let imageView = NSImageView(frame: NSRect(origin: .zero, size: rect.size))
        imageView.image = image
        imageView.imageScaling = .scaleAxesIndependently
        imageView.setAccessibilityElement(false)
        if let layer = view.layer, layer.masksToBounds, layer.cornerRadius > 0 {
            // Snapshots don't always honour the content view's rounded clip; re-apply it.
            imageView.wantsLayer = true
            imageView.layer?.cornerRadius = layer.cornerRadius
            imageView.layer?.cornerCurve = layer.cornerCurve
            imageView.layer?.masksToBounds = true
        }
        ghost.contentView = imageView
        ghost.alphaValue = alphaValue
        ghost.order(.above, relativeTo: windowNumber)
        let key = ObjectIdentifier(self)
        DeskPetFadeGhosts.live[key] = ghost
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = DeskPetTheme.Motion.fadeOut
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            ghost.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                ghost.orderOut(nil)
                if DeskPetFadeGhosts.live[key] === ghost { DeskPetFadeGhosts.live[key] = nil }
            }
        })
        return true
    }

    /// Removes a still-fading snapshot, e.g. because the real window is being shown again.
    func deskPetDropFadeGhost() {
        DeskPetFadeGhosts.live.removeValue(forKey: ObjectIdentifier(self))?.orderOut(nil)
    }
}
