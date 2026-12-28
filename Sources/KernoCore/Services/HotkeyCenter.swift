import AppKit
import Carbon
import Foundation

// MARK: - Shortcut Descriptor

public struct ShortcutBinding: Equatable, Sendable {
    public let keyCode: UInt32
    public let carbonModifiers: UInt32
    public let displayText: String

    /// Default Clipboard History shortcut: ⌘B (keycode 11)
    public static let defaultClipboard = ShortcutBinding(keyCode: 11, carbonModifiers: UInt32(cmdKey), displayText: "⌘B")
    /// Default Quick Panel shortcut: ⌃⌘B (keycode 11)
    public static let defaultQuickPanel = ShortcutBinding(keyCode: 11, carbonModifiers: UInt32(controlKey | cmdKey), displayText: "⌃⌘B")
    /// Default Translate Selected Text shortcut: ⌃⌘T (keycode 17)
    public static let defaultSelectionTranslate = ShortcutBinding(keyCode: 17, carbonModifiers: UInt32(controlKey | cmdKey), displayText: "⌃⌘T")

    /// Parses saved format like `"command:11"` or `"control+command:11"`.
    public static func parse(_ raw: String?, fallback: ShortcutBinding) -> ShortcutBinding {
        guard let raw, !raw.isEmpty else { return fallback }
        let parts = raw.split(separator: ":")
        guard parts.count == 2, let code = UInt32(parts[1]) else { return fallback }
        let modTokens = parts[0].lowercased().split(separator: "+").map(String.init)
        var mods: UInt32 = 0
        var glyphs = ""
        if modTokens.contains("control") || modTokens.contains("ctrl") {
            mods |= UInt32(controlKey)
            glyphs += "⌃"
        }
        if modTokens.contains("option") || modTokens.contains("alt") {
            mods |= UInt32(optionKey)
            glyphs += "⌥"
        }
        if modTokens.contains("shift") {
            mods |= UInt32(shiftKey)
            glyphs += "⇧"
        }
        if modTokens.contains("command") || modTokens.contains("cmd") {
            mods |= UInt32(cmdKey)
            glyphs += "⌘"
        }
        guard mods != 0 else { return fallback }
        return ShortcutBinding(keyCode: code, carbonModifiers: mods, displayText: glyphs + keyName(for: code))
    }

    var encoded: String {
        var parts: [String] = []
        if carbonModifiers & UInt32(controlKey) != 0 { parts.append("control") }
        if carbonModifiers & UInt32(optionKey) != 0 { parts.append("option") }
        if carbonModifiers & UInt32(shiftKey) != 0 { parts.append("shift") }
        if carbonModifiers & UInt32(cmdKey) != 0 { parts.append("command") }
        return parts.joined(separator: "+") + ":\(keyCode)"
    }

    static func captured(code: UInt16, modifiers: NSEvent.ModifierFlags) -> Self? {
        guard !modifiers.intersection([.control, .option, .command]).isEmpty,
              !keyName(for: UInt32(code)).hasPrefix("#") else { return nil }
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("control") }
        if modifiers.contains(.option) { parts.append("option") }
        if modifiers.contains(.shift) { parts.append("shift") }
        if modifiers.contains(.command) { parts.append("command") }
        return parse(parts.joined(separator: "+") + ":\(code)", fallback: .defaultClipboard)
    }

    private static func keyName(for code: UInt32) -> String {
        let map: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 31: "O", 32: "U",
            34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 45: "N", 46: "M", 49: "Space",
            18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
            27: "-", 28: "8", 29: "0", 30: "]", 33: "[", 36: "↩", 39: "'", 41: ";", 42: "\\",
            43: ",", 44: "/", 47: ".", 48: "⇥", 50: "`", 51: "⌫", 117: "⌦",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
            100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13",
            107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
            123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟"
        ]
        return map[code] ?? "#\(code)"
    }
}

// MARK: - Global Carbon Hotkey Manager

@MainActor
public final class HotkeyCenter {
    public static let shared = HotkeyCenter()

    private static let signature: OSType = 0x4B524E4F // 'KRNO'
    private var handlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var registered: [UInt32: ShortcutBinding] = [:]
    private var callbacks: [UInt32: () -> Void] = [:]

    private init() {}

    @discardableResult
    public func register(id: UInt32, binding: ShortcutBinding, action: @escaping () -> Void) -> Bool {
        installHandlerIfNeeded()
        guard handlerRef != nil else { return false }
        if registered[id] == binding {
            callbacks[id] = action
            return true
        }

        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(
            binding.keyCode,
            binding.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard status == noErr, let ref = hotKeyRef else { return false }
        // Keep the previous combination working if Carbon rejects the replacement.
        unregister(id: id)
        registered[id] = binding
        hotKeyRefs[id] = ref
        callbacks[id] = action
        return true
    }

    public func unregister(id: UInt32) {
        if let ref = hotKeyRefs.removeValue(forKey: id) {
            UnregisterEventHotKey(ref)
        }
        registered.removeValue(forKey: id)
        callbacks.removeValue(forKey: id)
    }

    public func unregisterAll() {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        registered.removeAll()
        callbacks.removeAll()
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userInfo in
                guard let event, let userInfo else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr else { return err }
                guard hotKeyID.signature == HotkeyCenter.signature else { return OSStatus(eventNotHandledErr) }
                let center = Unmanaged<HotkeyCenter>.fromOpaque(userInfo).takeUnretainedValue()
                Task { @MainActor in
                    center.callbacks[hotKeyID.id]?()
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &handlerRef
        )
    }
}
