import AppKit
import ApplicationServices
import Foundation

/// Global snippet text-expansion engine using a lightweight CGEventTap rolling buffer.
/// Automatically activates when Accessibility permission is granted.
final class SnippetExpander {
    private let core: CoreBridge
    private let clipboardMonitor: ClipboardMonitor
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var buffer = ""
    private var isExpanding = false

    init(core: CoreBridge, clipboardMonitor: ClipboardMonitor) {
        self.core = core
        self.clipboardMonitor = clipboardMonitor
    }

    deinit {
        stop()
    }

    var isRunning: Bool {
        eventTap != nil
    }

    @discardableResult
    func startIfTrusted() -> Bool {
        guard eventTap == nil else { return true }
        guard AXIsProcessTrusted() else { return false }

        let mask = (1 << CGEventType.keyDown.rawValue)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, userData in
                guard let ptr = userData else { return Unmanaged.passUnretained(event) }
                let expander = Unmanaged<SnippetExpander>.fromOpaque(ptr).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let t = expander.eventTap {
                        CGEvent.tapEnable(tap: t, enable: true)
                    }
                    return Unmanaged.passUnretained(event)
                }
                expander.handleKeyDown(event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: selfPtr
        ) else {
            return false
        }

        self.eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        runLoopSource = nil
        eventTap = nil
        buffer.removeAll()
    }

    private func handleKeyDown(_ event: CGEvent) {
        if isExpanding { return }

        // Ignore shortcuts with Command or Control modifiers.
        let flags = event.flags
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            buffer.removeAll()
            return
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        // Backspace trims buffer; Return/Tab/Escape resets buffer.
        if keyCode == 51 {
            if !buffer.isEmpty { buffer.removeLast() }
            return
        }
        if keyCode == 36 || keyCode == 48 || keyCode == 53 || (keyCode >= 123 && keyCode <= 126) {
            buffer.removeAll()
            return
        }

        var len = 0
        var chars = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &len, unicodeString: &chars)
        guard len > 0 else { return }

        let typed = String(utf16CodeUnits: chars, count: len)
        buffer.append(typed)
        if buffer.count > 48 {
            buffer = String(buffer.suffix(48))
        }

        let currentClip = NSPasteboard.general.string(forType: .string) ?? ""
        guard let match = core.matchSnippetSuffix(buffer: buffer, clipboard: currentClip) else {
            return
        }

        buffer.removeAll()
        expand(keywordLen: match.keywordLen, replacement: match.expanded)
    }

    private func expand(keywordLen: Int, replacement: String) {
        isExpanding = true
        let previousClip = NSPasteboard.general.string(forType: .string)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            guard let self else { return }
            let src = CGEventSource(stateID: .hidSystemState)
            // Delete the typed keyword characters
            for _ in 0..<keywordLen {
                let down = CGEvent(keyboardEventSource: src, virtualKey: 51, keyDown: true)
                let up = CGEvent(keyboardEventSource: src, virtualKey: 51, keyDown: false)
                down?.post(tap: .cghidEventTap)
                up?.post(tap: .cghidEventTap)
            }

            // Paste replacement cleanly without polluting clipboard history
            self.clipboardMonitor.writeToPasteboard(replacement, suppressRecord: true)
            ClipboardMonitor.sendCommandV()

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                if let prev = previousClip {
                    self.clipboardMonitor.writeToPasteboard(prev, suppressRecord: true)
                }
                self.isExpanding = false
            }
        }
    }
}
