import AppKit
import ApplicationServices
import Foundation

/// Bulletproof macOS window snapping & tiling via Accessibility (AXUIElement) API.
/// Supports Electron/Chromium apps (AXEnhancedUserInterface workaround), multi-monitor
/// coordinate conversion, and CGWindowList topmost-window fallback.
final class WindowManager {
    private var savedFrames: [pid_t: CGRect] = [:]

    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func promptAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Execute a window action ID (e.g. "win:left-half") on the target application's window.
    @discardableResult
    func execute(actionID: String, targetApp: NSRunningApplication?) -> Bool {
        guard Self.isAccessibilityTrusted else {
            Self.promptAccessibilityPermission()
            return false
        }

        let myPID = ProcessInfo.processInfo.processIdentifier
        let resolvedPID: pid_t
        if let app = targetApp, app.processIdentifier != myPID, !app.isTerminated {
            resolvedPID = app.processIdentifier
        } else if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != myPID {
            resolvedPID = front.processIdentifier
        } else if let topPID = Self.topmostNormalWindowPID(excluding: myPID) {
            resolvedPID = topPID
        } else {
            return false
        }

        let appElement = AXUIElementCreateApplication(resolvedPID)
        guard let window = Self.resolveTargetWindow(for: appElement) else {
            return false
        }

        guard let currentRect = getFrame(of: window) else { return false }

        if actionID == "win:restore" {
            guard let prev = savedFrames[resolvedPID] else { return false }
            applyFrame(of: window, appElement: appElement, to: prev)
            savedFrames.removeValue(forKey: resolvedPID)
            NSRunningApplication(processIdentifier: resolvedPID)?.activate()
            return true
        }

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return false }
        let primaryHeight = screens[0].frame.height

        let winCenter = CGPoint(x: currentRect.midX, y: currentRect.midY)
        let currentScreenIndex = screens.firstIndex { screen in
            axVisibleFrame(for: screen, primaryHeight: primaryHeight).contains(winCenter)
        } ?? 0
        let screen = screens[currentScreenIndex]
        let vf = axVisibleFrame(for: screen, primaryHeight: primaryHeight)

        let targetRect: CGRect
        switch actionID {
        case "win:left-half":
            targetRect = CGRect(x: vf.minX, y: vf.minY, width: floor(vf.width / 2), height: vf.height)
        case "win:right-half":
            let half = floor(vf.width / 2)
            targetRect = CGRect(x: vf.minX + half, y: vf.minY, width: vf.width - half, height: vf.height)
        case "win:top-half":
            targetRect = CGRect(x: vf.minX, y: vf.minY, width: vf.width, height: floor(vf.height / 2))
        case "win:bottom-half":
            let half = floor(vf.height / 2)
            targetRect = CGRect(x: vf.minX, y: vf.minY + half, width: vf.width, height: vf.height - half)
        case "win:maximize":
            targetRect = vf
        case "win:almost-maximize":
            let w = round(vf.width * 0.9)
            let h = round(vf.height * 0.9)
            targetRect = CGRect(x: round(vf.minX + (vf.width - w) / 2), y: round(vf.minY + (vf.height - h) / 2), width: w, height: h)
        case "win:center":
            let w = min(currentRect.width, vf.width)
            let h = min(currentRect.height, vf.height)
            targetRect = CGRect(x: round(vf.minX + (vf.width - w) / 2), y: round(vf.minY + (vf.height - h) / 2), width: w, height: h)
        case "win:top-left":
            targetRect = CGRect(x: vf.minX, y: vf.minY, width: floor(vf.width / 2), height: floor(vf.height / 2))
        case "win:top-right":
            let hw = floor(vf.width / 2)
            targetRect = CGRect(x: vf.minX + hw, y: vf.minY, width: vf.width - hw, height: floor(vf.height / 2))
        case "win:bottom-left":
            let hh = floor(vf.height / 2)
            targetRect = CGRect(x: vf.minX, y: vf.minY + hh, width: floor(vf.width / 2), height: vf.height - hh)
        case "win:bottom-right":
            let hw = floor(vf.width / 2)
            let hh = floor(vf.height / 2)
            targetRect = CGRect(x: vf.minX + hw, y: vf.minY + hh, width: vf.width - hw, height: vf.height - hh)
        case "win:first-third":
            targetRect = CGRect(x: vf.minX, y: vf.minY, width: floor(vf.width / 3), height: vf.height)
        case "win:center-third":
            let t = floor(vf.width / 3)
            targetRect = CGRect(x: vf.minX + t, y: vf.minY, width: t, height: vf.height)
        case "win:last-third":
            let t = floor(vf.width / 3)
            targetRect = CGRect(x: vf.minX + t * 2, y: vf.minY, width: vf.width - t * 2, height: vf.height)
        case "win:first-two-thirds":
            targetRect = CGRect(x: vf.minX, y: vf.minY, width: floor((vf.width * 2) / 3), height: vf.height)
        case "win:last-two-thirds":
            let t = floor(vf.width / 3)
            targetRect = CGRect(x: vf.minX + t, y: vf.minY, width: vf.width - t, height: vf.height)
        case "win:next-display":
            let nextIdx = (currentScreenIndex + 1) % screens.count
            let nextVF = axVisibleFrame(for: screens[nextIdx], primaryHeight: primaryHeight)
            let w = min(currentRect.width, nextVF.width)
            let h = min(currentRect.height, nextVF.height)
            targetRect = CGRect(
                x: round(nextVF.minX + (nextVF.width - w) / 2),
                y: round(nextVF.minY + (nextVF.height - h) / 2),
                width: w,
                height: h
            )
        default:
            return false
        }

        savedFrames[resolvedPID] = currentRect
        applyFrame(of: window, appElement: appElement, to: targetRect)
        NSRunningApplication(processIdentifier: resolvedPID)?.activate()
        return true
    }

    private static func asAXElement(_ ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(ref, to: AXUIElement.self)
    }

    private static func asAXValue(_ ref: CFTypeRef?) -> AXValue? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        return unsafeBitCast(ref, to: AXValue.self)
    }

    private static func resolveTargetWindow(for appElement: AXUIElement) -> AXUIElement? {
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, attr as CFString, &ref) == .success,
               let el = asAXElement(ref) {
                return el
            }
        }
        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let windows = windowsRef as? [AXUIElement] {
            for win in windows {
                var subroleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXSubroleAttribute as CFString, &subroleRef) == .success,
                   let subrole = subroleRef as? String,
                   subrole == (kAXStandardWindowSubrole as String) {
                    return win
                }
            }
            return windows.first
        }
        return nil
    }

    private static func topmostNormalWindowPID(excluding myPID: pid_t) -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? -1
            let pid = (info[kCGWindowOwnerPID as String] as? pid_t) ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 0
            if layer == 0 && alpha > 0.1 && pid > 0 && pid != myPID {
                if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular {
                    return pid
                }
            }
        }
        return nil
    }

    /// Convert NSScreen.visibleFrame (bottom-left origin) into AX/Quartz coordinates (top-left origin of primary screen).
    private func axVisibleFrame(for screen: NSScreen, primaryHeight: CGFloat) -> CGRect {
        let vf = screen.visibleFrame
        let axY = primaryHeight - vf.maxY
        return CGRect(x: vf.origin.x, y: axY, width: vf.width, height: vf.height)
    }

    private func getFrame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = Self.asAXValue(posRef),
              let sizeVal = Self.asAXValue(sizeRef) else {
            return nil
        }
        var pos = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posVal, .cgPoint, &pos)
        AXValueGetValue(sizeVal, .cgSize, &size)
        return CGRect(origin: pos, size: size)
    }

    private func applyFrame(of window: AXUIElement, appElement: AXUIElement, to rect: CGRect) {
        // Temporarily disable AXEnhancedUserInterface for Electron/Chromium apps that block/lag AX resizing
        let enhancedAttr = "AXEnhancedUserInterface" as CFString
        var wasEnhanced = false
        var enhancedVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, enhancedAttr, &enhancedVal) == .success,
           let b = enhancedVal as? Bool, b {
            wasEnhanced = true
            AXUIElementSetAttributeValue(appElement, enhancedAttr, kCFBooleanFalse)
        }

        var pos = rect.origin
        var size = rect.size
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        }
        if let posVal = AXValueCreate(.cgPoint, &pos) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        }
        if let posVal = AXValueCreate(.cgPoint, &pos) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        }

        if wasEnhanced {
            AXUIElementSetAttributeValue(appElement, enhancedAttr, kCFBooleanTrue)
        }
    }
}
