import AppKit
import Carbon.HIToolbox

struct HotKeySpec: Codable, Equatable, Sendable {
    var keyCode: UInt32
    var carbonModifiers: UInt32

    static func from(event: NSEvent) -> HotKeySpec? {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // Require at least one non-shift modifier so normal typing is never stolen globally.
        guard !flags.intersection([.command, .option, .control]).isEmpty else { return nil }
        let code = UInt32(event.keyCode)
        // Ignore pure modifier key presses.
        if [54, 55, 56, 58, 59, 60, 61, 62, 63].contains(code) { return nil }
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        return HotKeySpec(keyCode: code, carbonModifiers: carbon)
    }

    var displayTitle: String {
        var parts = ""
        if carbonModifiers & UInt32(controlKey) != 0 { parts += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { parts += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { parts += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { parts += "⌘" }
        return parts + Self.keyLabel(for: keyCode)
    }

    static func keyLabel(for keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
            18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
            27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
            36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
            45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`", 51: "⌫", 53: "⎋",
            96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11",
            109: "F10", 111: "F12", 118: "F4", 120: "F2", 122: "F1",
            123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        return map[keyCode] ?? "Key(\(keyCode))"
    }
}

struct HotKeyConfig: Codable, Equatable, Sendable {
    // Disabled by default per user preference; users record their own keys in Settings.
    var toggleChat: HotKeySpec? = nil
    var screenshotAsk: HotKeySpec? = nil
    var toggleVisibility: HotKeySpec? = nil
    var toggleFeeding: HotKeySpec? = nil
}

@MainActor
final class HotKeyManager {
    private static let signature: OSType = 0x44504554 // 'DPET'
    private nonisolated(unsafe) var handlerRef: EventHandlerRef?
    private nonisolated(unsafe) var refs: [UInt32: EventHotKeyRef] = [:]
    var onToggleChat: (() -> Void)?
    var onScreenshotAsk: (() -> Void)?
    var onToggleVisibility: (() -> Void)?
    var onToggleFeeding: (() -> Void)?

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return noErr }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr, hotKeyID.signature == HotKeyManager.signature else { return noErr }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                let id = hotKeyID.id
                Task { @MainActor in
                    manager.dispatch(id: id)
                }
                return noErr
            },
            1,
            &spec,
            selfPtr,
            &handlerRef
        )
    }

    deinit {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    private func dispatch(id: UInt32) {
        switch id {
        case 1: onToggleChat?()
        case 2: onScreenshotAsk?()
        case 3: onToggleVisibility?()
        case 4: onToggleFeeding?()
        default: break
        }
    }

    func apply(_ config: HotKeyConfig) {
        unregisterAll()
        if let spec = config.toggleChat { register(spec, id: 1) }
        if let spec = config.screenshotAsk { register(spec, id: 2) }
        if let spec = config.toggleVisibility { register(spec, id: 3) }
        if let spec = config.toggleFeeding { register(spec, id: 4) }
    }

    func unregisterAll() {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        refs.removeAll()
    }

    private func register(_ spec: HotKeySpec, id: UInt32) {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(spec.keyCode, spec.carbonModifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            refs[id] = ref
        }
    }
}

enum ScreenshotCapture {
    static func captureInteractivePNG() async throws -> Data? {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("deskpet-shot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let path = tempURL.path
        let ok: Bool = try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-i", "-x", path]
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0 && FileManager.default.fileExists(atPath: path)
        }.value
        guard ok else { return nil }
        let data = try Data(contentsOf: tempURL)
        return data.isEmpty ? nil : data
    }
}
