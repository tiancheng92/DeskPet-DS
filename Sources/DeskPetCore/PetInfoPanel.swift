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
            HStack(spacing: 9) {
                Image(nsImage: Bundle.main.image(forResource: "AppIcon") ?? NSApp.applicationIconImage)
                    .resizable().scaledToFit().frame(width: 34, height: 34).accessibilityHidden(true)
                    .allowsHitTesting(false)
                Text(heading).font(Font(NSFontManager.shared.convert(.speechBubbleText, toSize: 19)))
                    .foregroundStyle(.white)
                    .allowsHitTesting(false)
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 28, height: 28)
                        .background(.white.opacity(0.16), in: Circle())
                }.buttonStyle(.plain).keyboardShortcut("w", modifiers: .command)
                .accessibilityLabel("关闭" + windowTitle).help("关闭" + windowTitle + "（Esc / ⌘W）")
            }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 13)
        }.fixedSize(horizontal: false, vertical: true)
    }
}

final class PetInfoPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }

    init<Content: View>(title: String, heading: String, size: NSSize = NSSize(width: 580, height: 540), content: Content) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .resizable],
                   backing: .buffered, defer: false)
        self.title = title
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = true
        isMovableByWindowBackground = true
        contentMinSize = CGSize(width: 520, height: 420)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        let page = VStack(spacing: 0) {
            PetBanner(heading: heading, windowTitle: title, close: { [weak self] in self?.close() })
            content
        }.background(Color(nsColor: ChatPalette.paper)).tint(Color(nsColor: ChatPalette.ink))
        .frame(minWidth: 480, minHeight: 380)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color(nsColor: ChatPalette.seam)).allowsHitTesting(false) }
        contentView = NSHostingView(rootView: page)
        center()
    }
}
