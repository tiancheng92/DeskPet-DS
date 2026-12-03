import AppKit

/// Non-blocking, DeskPet-styled floating toast pill that adapts live to Light/Dark Mode
/// and replaces jarring modal `NSAlert` popups for transient status and error notices.
@MainActor
final class PetToast {
    static let shared = PetToast()

    private final class ToastSurfaceView: NSView {
        var isError = false
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            layer?.cornerRadius = 14
            layer?.cornerCurve = .continuous
            layer?.backgroundColor = (isError ? NSColor.systemRed.withAlphaComponent(0.92) : ChatPalette.ocean.withAlphaComponent(0.95)).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        }
    }

    private var panel: NSPanel?
    private let surface = ToastSurfaceView()
    private let iconView = NSImageView()
    private let textLabel = NSTextField(wrappingLabelWithString: "")
    private var dismissWorkItem: DispatchWorkItem?

    private init() {
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 42),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        surface.wantsLayer = true
        iconView.contentTintColor = .white
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        textLabel.font = .systemFont(ofSize: 13, weight: .medium)
        textLabel.textColor = .white
        textLabel.maximumNumberOfLines = 2
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.preferredMaxLayoutWidth = 340

        let stack = NSStackView(views: [iconView, textLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            stack.topAnchor.constraint(equalTo: surface.topAnchor),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor)
        ])
        p.contentView = surface
        panel = p
    }

    func show(_ message: String, symbol: String = "sparkles", isError: Bool = false, duration: TimeInterval = 2.8) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let panel else { return }
        dismissWorkItem?.cancel()

        surface.isError = isError
        surface.needsDisplay = true
        iconView.image = NSImage(systemSymbolName: isError ? "exclamationmark.triangle.fill" : symbol, accessibilityDescription: nil)
        textLabel.stringValue = trimmed

        surface.layoutSubtreeIfNeeded()
        let fitting = surface.fittingSize
        let width = min(400, max(160, ceil(fitting.width)))
        let height = max(38, ceil(fitting.height))
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let origin = CGPoint(
            x: visible.midX - width / 2,
            y: visible.maxY - height - 22
        )
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }

        let work = DispatchWorkItem { [weak self] in
            self?.dismiss()
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func dismiss() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        guard let panel, panel.isVisible else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in
                if let panel, panel.alphaValue <= 0.01 {
                    panel.orderOut(nil)
                    panel.alphaValue = 1
                }
            }
        })
    }
}

/// Pure native AppKit DeskPet-styled modal dialog replacing gray system `NSAlert`s
/// for confirmations, API key entry, custom Pomodoro minutes, and permission guidance.
@MainActor
enum PetDialog {
    private final class DialogPanel: NSPanel {
        var onCancel: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel?() }
    }

    private final class SurfaceView: NSView {
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            layer?.cornerRadius = 18
            layer?.cornerCurve = .continuous
            layer?.backgroundColor = ChatPalette.paper.cgColor
            layer?.borderWidth = 1
            layer?.borderColor = ChatPalette.seam.cgColor
        }
    }

    @MainActor
    private final class ButtonHandler: NSObject {
        var confirmed = false
        @objc func accept() {
            confirmed = true
            NSApp.stopModal(withCode: .OK)
        }
        @objc func cancel() {
            confirmed = false
            NSApp.stopModal(withCode: .cancel)
        }
    }

    private static func makeActionButton(title: String, primary: Bool, destructive: Bool, target: AnyObject, action: Selector, keyEquivalent: String) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.font = .systemFont(ofSize: 13, weight: primary ? .semibold : .regular)
        button.keyEquivalent = keyEquivalent
        if destructive {
            button.hasDestructiveAction = true
            button.bezelColor = .systemRed
        } else if primary {
            button.bezelColor = ChatPalette.ocean
        }
        return button
    }

    private static func run(
        title: String,
        message: String,
        symbol: String,
        confirmTitle: String,
        cancelTitle: String,
        destructive: Bool,
        field: NSTextField?
    ) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let handler = ButtonHandler()
        let panel = DialogPanel(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: field == nil ? 176 : 216),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .modalPanel
        panel.onCancel = { handler.cancel() }

        let surface = SurfaceView(frame: panel.contentRect(forFrameRect: panel.frame))
        surface.wantsLayer = true

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = destructive ? .systemRed : ChatPalette.ink
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let heading = NSTextField(labelWithString: title)
        heading.font = NSFontManager.shared.convert(.speechBubbleText, toSize: 18)
        heading.textColor = ChatPalette.ink
        heading.lineBreakMode = .byTruncatingTail

        let headerRow = NSStackView(views: [icon, heading])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 9

        let body = NSTextField(wrappingLabelWithString: message)
        body.font = .systemFont(ofSize: 13)
        body.textColor = .secondaryLabelColor
        body.preferredMaxLayoutWidth = 342

        let cancelButton = makeActionButton(title: cancelTitle, primary: false, destructive: false, target: handler, action: #selector(ButtonHandler.cancel), keyEquivalent: "\u{1b}")
        let confirmButton = makeActionButton(title: confirmTitle, primary: true, destructive: destructive, target: handler, action: #selector(ButtonHandler.accept), keyEquivalent: "\r")

        let buttonRow = NSStackView(views: [NSView(), cancelButton, confirmButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8

        var rows: [NSView] = [headerRow, body]
        if let field {
            field.font = .systemFont(ofSize: 13.5)
            field.bezelStyle = .roundedBezel
            field.controlSize = .large
            field.target = handler
            field.action = #selector(ButtonHandler.accept)
            rows.append(field)
        }
        rows.append(buttonRow)

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 22, bottom: 18, right: 22)
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            stack.topAnchor.constraint(equalTo: surface.topAnchor),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44)
        ])
        if let field {
            field.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44).isActive = true
        }
        panel.contentView = surface
        surface.layoutSubtreeIfNeeded()
        let fit = surface.fittingSize
        let size = NSSize(width: max(380, ceil(fit.width)), height: max(154, ceil(fit.height)))
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main ?? NSScreen.screens.first
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2 + 40, width: size.width, height: size.height), display: true)
        panel.makeKeyAndOrderFront(nil)
        if let field {
            panel.makeFirstResponder(field)
        }
        let code = NSApp.runModal(for: panel)
        panel.orderOut(nil)
        return code == .OK && handler.confirmed
    }

    static func confirm(
        title: String,
        message: String,
        confirmTitle: String = "确定",
        cancelTitle: String = "取消",
        symbol: String = "sparkles",
        destructive: Bool = false
    ) -> Bool {
        run(title: title, message: message, symbol: symbol, confirmTitle: confirmTitle, cancelTitle: cancelTitle, destructive: destructive, field: nil)
    }

    static func prompt(
        title: String,
        message: String,
        placeholder: String = "",
        initialValue: String = "",
        secure: Bool = false,
        confirmTitle: String = "确定",
        cancelTitle: String = "取消",
        symbol: String = "pencil"
    ) -> String? {
        let field: NSTextField = secure ? NSSecureTextField() : NSTextField()
        field.placeholderString = placeholder
        field.stringValue = initialValue
        guard run(title: title, message: message, symbol: symbol, confirmTitle: confirmTitle, cancelTitle: cancelTitle, destructive: false, field: field) else {
            return nil
        }
        return field.stringValue
    }

    /// Ocean-themed authorization modal for non-read-only MCP tool invocations with adaptive code block preview.
    static func approveTool(server: String, tool: String, arguments: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let handler = ButtonHandler()
        let panel = DialogPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 260),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .modalPanel
        panel.onCancel = { handler.cancel() }

        let surface = SurfaceView(frame: panel.contentRect(forFrameRect: panel.frame))
        surface.wantsLayer = true

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "wrench.and.screwdriver.fill", accessibilityDescription: nil)
        icon.contentTintColor = ChatPalette.ink
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let heading = NSTextField(labelWithString: "允许调用「\(tool)」？")
        heading.font = NSFontManager.shared.convert(.speechBubbleText, toSize: 18)
        heading.textColor = ChatPalette.ink
        heading.lineBreakMode = .byTruncatingTail

        let headerRow = NSStackView(views: [icon, heading])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 9

        let body = NSTextField(wrappingLabelWithString: "来自 \(server) 的此工具未标为只读，请确认以下调用参数：")
        body.font = .systemFont(ofSize: 13)
        body.textColor = .secondaryLabelColor
        body.preferredMaxLayoutWidth = 392

        let codeBox = NSBox()
        codeBox.boxType = .custom
        codeBox.cornerRadius = 10
        codeBox.borderWidth = 1
        codeBox.borderColor = ChatPalette.seam
        codeBox.fillColor = ChatPalette.codePaper
        codeBox.contentViewMargins = NSSize(width: 6, height: 6)

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 96))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let textView = NSTextView(frame: scroll.bounds)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = .labelColor
        textView.string = arguments.isEmpty ? "{}" : arguments
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        scroll.translatesAutoresizingMaskIntoConstraints = false
        if let content = codeBox.contentView {
            content.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: content.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                scroll.heightAnchor.constraint(equalToConstant: 96)
            ])
        }

        let cancelButton = makeActionButton(title: "取消", primary: false, destructive: false, target: handler, action: #selector(ButtonHandler.cancel), keyEquivalent: "\u{1b}")
        let confirmButton = makeActionButton(title: "允许调用", primary: true, destructive: false, target: handler, action: #selector(ButtonHandler.accept), keyEquivalent: "\r")
        let buttonRow = NSStackView(views: [NSView(), cancelButton, confirmButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8

        let stack = NSStackView(views: [headerRow, body, codeBox, buttonRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 22, bottom: 18, right: 22)
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            stack.topAnchor.constraint(equalTo: surface.topAnchor),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            codeBox.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44),
            buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44)
        ])
        panel.contentView = surface
        surface.layoutSubtreeIfNeeded()
        let fit = surface.fittingSize
        let size = NSSize(width: max(430, ceil(fit.width)), height: max(240, ceil(fit.height)))
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main ?? NSScreen.screens.first
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2 + 40, width: size.width, height: size.height), display: true)
        panel.makeKeyAndOrderFront(nil)
        let code = NSApp.runModal(for: panel)
        panel.orderOut(nil)
        return code == .OK && handler.confirmed
    }
}
