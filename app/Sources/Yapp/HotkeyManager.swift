import Carbon
import Foundation

/// Parsed representation of a Raycast-compatible hotkey string (e.g. "Command-49", "Control-Option-123").
struct HotkeySpec: Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let raw: String

    /// Parse strings like "Command-49", "Option-49", "Control-Option-Left", "Command-Shift-V".
    static func parse(_ raw: String) -> HotkeySpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "-").map { String($0) }
        guard let keyPart = parts.last else { return nil }

        var mods: UInt32 = 0
        for part in parts.dropLast() {
            switch part.lowercased() {
            case "command", "cmd", "⌘": mods |= UInt32(cmdKey)
            case "option", "opt", "alt", "⌥": mods |= UInt32(optionKey)
            case "control", "ctrl", "⌃": mods |= UInt32(controlKey)
            case "shift", "⇧": mods |= UInt32(shiftKey)
            default: break
            }
        }

        let code: UInt32
        if let numeric = UInt32(keyPart) {
            code = numeric
        } else if let mapped = keyCodeFromName(keyPart) {
            code = mapped
        } else {
            return nil
        }

        return HotkeySpec(keyCode: code, modifiers: mods, raw: canonicalString(modifiers: mods, keyCode: code))
    }

    static func canonicalString(modifiers: UInt32, keyCode: UInt32) -> String {
        var parts: [String] = []
        if (modifiers & UInt32(controlKey)) != 0 { parts.append("Control") }
        if (modifiers & UInt32(optionKey)) != 0 { parts.append("Option") }
        if (modifiers & UInt32(shiftKey)) != 0 { parts.append("Shift") }
        if (modifiers & UInt32(cmdKey)) != 0 { parts.append("Command") }
        parts.append("\(keyCode)")
        return parts.joined(separator: "-")
    }

    var displayString: String {
        var out = ""
        if (modifiers & UInt32(controlKey)) != 0 { out += "⌃" }
        if (modifiers & UInt32(optionKey)) != 0 { out += "⌥" }
        if (modifiers & UInt32(shiftKey)) != 0 { out += "⇧" }
        if (modifiers & UInt32(cmdKey)) != 0 { out += "⌘" }
        out += Self.keyNameFromCode(keyCode)
        return out
    }

    static func display(_ raw: String) -> String {
        parse(raw)?.displayString ?? raw
    }

    private static func keyCodeFromName(_ name: String) -> UInt32? {
        switch name.lowercased() {
        case "space": return 49
        case "return", "enter": return 36
        case "tab": return 48
        case "escape", "esc": return 53
        case "left", "←": return 123
        case "right", "→": return 124
        case "down", "↓": return 125
        case "up", "↑": return 126
        case "a": return 0
        case "s": return 1
        case "d": return 2
        case "f": return 3
        case "h": return 4
        case "g": return 5
        case "z": return 6
        case "x": return 7
        case "c": return 8
        case "v": return 9
        case "b": return 11
        case "q": return 12
        case "w": return 13
        case "e": return 14
        case "r": return 15
        case "y": return 16
        case "t": return 17
        case "1": return 18
        case "2": return 19
        case "3": return 20
        case "4": return 21
        case "6": return 22
        case "5": return 23
        case "=": return 24
        case "9": return 25
        case "7": return 26
        case "-": return 27
        case "8": return 28
        case "0": return 29
        case "]": return 30
        case "o": return 31
        case "u": return 32
        case "[": return 33
        case "i": return 34
        case "p": return 35
        case "l": return 37
        case "j": return 38
        case "'": return 39
        case "k": return 40
        case ";": return 41
        case "\\": return 42
        case ",": return 43
        case "/": return 44
        case "n": return 45
        case "m": return 46
        case ".": return 47
        default: return nil
        }
    }

    static func keyNameFromCode(_ code: UInt32) -> String {
        switch code {
        case 49: return " Space"
        case 36: return "↩"
        case 48: return "⇥"
        case 53: return "⎋"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 0: return "A"
        case 1: return "S"
        case 2: return "D"
        case 3: return "F"
        case 4: return "H"
        case 5: return "G"
        case 6: return "Z"
        case 7: return "X"
        case 8: return "C"
        case 9: return "V"
        case 11: return "B"
        case 12: return "Q"
        case 13: return "W"
        case 14: return "E"
        case 15: return "R"
        case 16: return "Y"
        case 17: return "T"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 22: return "6"
        case 23: return "5"
        case 24: return "="
        case 25: return "9"
        case 26: return "7"
        case 27: return "-"
        case 28: return "8"
        case 29: return "0"
        case 30: return "]"
        case 31: return "O"
        case 32: return "U"
        case 33: return "["
        case 34: return "I"
        case 35: return "P"
        case 37: return "L"
        case 38: return "J"
        case 39: return "'"
        case 40: return "K"
        case 41: return ";"
        case 42: return "\\"
        case 43: return ","
        case 44: return "/"
        case 45: return "N"
        case 46: return "M"
        case 47: return "."
        default: return "#\(code)"
        }
    }
}

/// Multi-hotkey Carbon manager supporting main launcher hotkey + unlimited per-command hotkeys.
final class HotkeyManager {
    private static let signature = OSType(0x4D594354) // 'MYCT'
    private var eventHandlerRef: EventHandlerRef?
    private var registeredRefs: [UInt32: EventHotKeyRef] = [:]
    private var callbacks: [UInt32: () -> Void] = [:]
    private var nextCommandID: UInt32 = 100

    private(set) var activeMainHotkey: String = "Option-49"
    private(set) var preferredMainHotkey: String = "Command-49"
    private(set) var mainHotkeyConflict: Bool = false

    init() {
        installHandler()
    }

    deinit {
        unregisterAll()
        if let eh = eventHandlerRef {
            RemoveEventHandler(eh)
        }
    }

    private func installHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, eventRef, userData in
            guard let ptr = userData, let eventRef else { return noErr }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(ptr).takeUnretainedValue()
            var hkID = EventHotKeyID()
            let status = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            if status == noErr, let action = manager.callbacks[hkID.id] {
                DispatchQueue.main.async { action() }
            }
            return noErr
        }
        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
    }

    /// Register the primary launcher hotkey. If preferred hotkey is currently held (e.g. by Raycast/Spotlight),
    /// automatically falls back to Option+Space so the launcher stays accessible.
    @discardableResult
    func registerMainHotkey(_ raw: String, fallback: String = "Option-49", onTrigger: @escaping () -> Void) -> Bool {
        unregister(id: 1)
        preferredMainHotkey = raw
        mainHotkeyConflict = false

        if let spec = HotkeySpec.parse(raw), register(id: 1, spec: spec, onTrigger: onTrigger) {
            activeMainHotkey = spec.raw
            return true
        }

        mainHotkeyConflict = true
        if raw != fallback, let fb = HotkeySpec.parse(fallback), register(id: 1, spec: fb, onTrigger: onTrigger) {
            activeMainHotkey = fb.raw
        }
        return false
    }

    /// Replace all per-command hotkeys (IDs >= 100).
    func setCommandHotkeys(_ bindings: [(targetId: String, hotkey: String)], handler: @escaping (String) -> Void) {
        for id in registeredRefs.keys where id >= 100 {
            unregister(id: id)
        }
        nextCommandID = 100

        for item in bindings {
            guard let spec = HotkeySpec.parse(item.hotkey) else { continue }
            let id = nextCommandID
            nextCommandID += 1
            let target = item.targetId
            _ = register(id: id, spec: spec) {
                handler(target)
            }
        }
    }

    private func register(id: UInt32, spec: HotkeySpec, onTrigger: @escaping () -> Void) -> Bool {
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(
            spec.keyCode,
            spec.modifiers,
            hkID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else { return false }
        registeredRefs[id] = ref
        callbacks[id] = onTrigger
        return true
    }

    private func unregister(id: UInt32) {
        if let ref = registeredRefs.removeValue(forKey: id) {
            UnregisterEventHotKey(ref)
        }
        callbacks.removeValue(forKey: id)
    }

    func unregisterAll() {
        for (_, ref) in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        callbacks.removeAll()
    }
}
