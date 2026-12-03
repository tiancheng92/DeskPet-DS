import AppKit
import SwiftUI

/// Native AppKit drag surface so a borderless SwiftUI panel header can always be dragged smoothly.
private struct WindowDragHandle: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

private struct BannerWave: NSViewRepresentable {
    func makeNSView(context: Context) -> RollingTide {
        RollingTide(wavelength: 220, depth: 5, period: 6)
    }
    func updateNSView(_ nsView: RollingTide, context: Context) {}
}

private struct PetBanner: View {
    let heading: String
    let windowTitle: String
    let close: () -> Void
    var body: some View {
        ZStack {
            BannerWave()
            WindowDragHandle()
            HStack(spacing: DeskPetTheme.Spacing.sm) {
                Image(nsImage: Bundle.main.image(forResource: "AppIcon") ?? NSApp.applicationIconImage)
                    .resizable().scaledToFit().frame(width: 34, height: 34).accessibilityHidden(true)
                    .allowsHitTesting(false)
                Text(heading).font(Font(DeskPetTheme.Font.title(19)))
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                    .allowsHitTesting(false)
                Spacer(minLength: 0)
                PetCloseButtonView(style: .banner, label: "关闭" + windowTitle, action: close)
            }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 13)
        }.fixedSize(horizontal: false, vertical: true)
    }
}

/// Borderless, rounded DeskPet window (settings, video wall, credits).
///
/// Behaves like a regular app window: normal level (not always-on-top), becomes key and main,
/// takes part in window cycling / the Window menu, and closes with Esc or ⌘W after a short fade.
/// It stays an `NSPanel` subclass because `DeskPet` stores these windows as `NSPanel?`.
final class PetInfoPanel: NSPanel {
    static let defaultMinSize = NSSize(width: 520, height: 420)

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { dismiss() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers
        if flags == .command, key == "w" {
            dismiss()
            return true
        }
        if flags == .command || flags == [.command, .shift], key == "`" || key == "~" {
            // DeskPet is an accessory app without a Window menu, so cycle its windows here.
            return Self.cycleWindows(from: self, backwards: flags.contains(.shift))
        }
        return super.performKeyEquivalent(with: event)
    }

    init<Content: View>(title: String, heading: String, size: NSSize = NSSize(width: 580, height: 540),
                        minSize: NSSize = PetInfoPanel.defaultMinSize, content: Content) {
        let initial = NSSize(width: max(size.width, minSize.width), height: max(size.height, minSize.height))
        super.init(contentRect: NSRect(origin: .zero, size: initial), styleMask: [.borderless, .resizable],
                   backing: .buffered, defer: false)
        self.title = title
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = true
        isMovableByWindowBackground = true
        contentMinSize = minSize
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = false
        becomesKeyOnlyIfNeeded = false
        level = .normal
        collectionBehavior = [.managed, .participatesInCycle, .fullScreenAuxiliary]
        isExcludedFromWindowsMenu = false
        let radius = DeskPetTheme.Radius.window
        let page = VStack(spacing: 0) {
            PetBanner(heading: heading, windowTitle: title, close: { [weak self] in self?.dismiss() })
            content
        }.background(Color(nsColor: ChatPalette.paper)).tint(Color(nsColor: ChatPalette.ink))
        .frame(minWidth: minSize.width, minHeight: minSize.height)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .overlay {
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(Color(nsColor: DeskPetTheme.Palette.border))
                .allowsHitTesting(false)
        }
        contentView = NSHostingView(rootView: page)
        center()
    }

    /// Activates the app and fades the window in (or just brings it front when already visible).
    func present() {
        NSApp.activate()
        deskPetFadeIn(makeKey: true)
    }

    /// Fades out, then closes (posting `willCloseNotification` like a regular close).
    func dismiss() {
        deskPetFadeOut { [weak self] in
            guard let self, !self.isVisible else { return }
            self.close()
        }
    }

    private static func cycleWindows(from current: NSWindow, backwards: Bool) -> Bool {
        let windows = NSApp.windows.filter { $0 is PetInfoPanel && $0.isVisible && !$0.isMiniaturized }
        guard windows.count > 1, let index = windows.firstIndex(where: { $0 === current }) else { return !windows.isEmpty }
        let step = backwards ? windows.count - 1 : 1
        windows[(index + step) % windows.count].makeKeyAndOrderFront(nil)
        return true
    }
}
