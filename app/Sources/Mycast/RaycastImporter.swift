import AppKit
import Foundation

struct RaycastPlistSettings {
    var globalHotkey: String?
    var followSystemAppearance: Bool = true
    var preferredWindowMode: String = "default"
    var windowPositions: [String: NSPoint] = [:]
}

struct RayconfigImportSummary {
    var quicklinksImported = 0
    var snippetsImported = 0
    var bindingsImported = 0
    var globalHotkeyImported: String?
    var errorMessage: String?
}

/// Imports unencrypted Raycast macOS preferences (`com.raycast.macos.plist`) and
/// user-exported `.rayconfig` JSON archives into Mycast.
enum RaycastImporter {
    private static let globalHotkeyKey = "mycast.globalHotkey"
    private static let followSystemKey = "mycast.followSystemAppearance"
    private static let windowPositionsKey = "mycast.windowPositions"
    private static let didBootstrapPlistKey = "mycast.didBootstrapRaycastPlist"

    /// Read readable settings from Raycast's local macOS plist (`~/Library/Preferences/com.raycast.macos.plist`).
    static func readRaycastPlist() -> RaycastPlistSettings {
        var settings = RaycastPlistSettings()
        guard let domain = UserDefaults(suiteName: "com.raycast.macos") else { return settings }

        if let hk = domain.string(forKey: "raycastGlobalHotkey"), !hk.isEmpty {
            settings.globalHotkey = hk
        }
        if domain.object(forKey: "raycastShouldFollowSystemAppearance") != nil {
            settings.followSystemAppearance = domain.bool(forKey: "raycastShouldFollowSystemAppearance")
        }
        if let mode = domain.string(forKey: "raycastPreferredWindowMode") {
            settings.preferredWindowMode = mode
        }
        if let posMap = domain.dictionary(forKey: "mainWindowPositionCache") as? [String: String] {
            for (k, v) in posMap {
                let pt = NSPointFromString(v)
                if pt != .zero {
                    settings.windowPositions[k] = pt
                }
            }
        }
        return settings
    }

    /// On first launch (or explicit sync), map readable Raycast plist preferences into Mycast defaults.
    static func bootstrapFromRaycastIfNeeded(force: Bool = false) -> RaycastPlistSettings {
        let rc = readRaycastPlist()
        let ud = UserDefaults.standard
        if !force && ud.bool(forKey: didBootstrapPlistKey) {
            return rc
        }
        if let hk = rc.globalHotkey {
            ud.set(hk, forKey: globalHotkeyKey)
        }
        ud.set(rc.followSystemAppearance, forKey: followSystemKey)
        if !rc.windowPositions.isEmpty {
            var encoded: [String: String] = [:]
            for (k, pt) in rc.windowPositions {
                encoded[k] = NSStringFromPoint(pt)
            }
            ud.set(encoded, forKey: windowPositionsKey)
        }
        ud.set(true, forKey: didBootstrapPlistKey)
        return rc
    }

    static var savedGlobalHotkey: String {
        get { UserDefaults.standard.string(forKey: globalHotkeyKey) ?? "Command-49" }
        set { UserDefaults.standard.set(newValue, forKey: globalHotkeyKey) }
    }

    static var followSystemAppearance: Bool {
        get {
            if UserDefaults.standard.object(forKey: followSystemKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: followSystemKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: followSystemKey) }
    }

    static func savedWindowOrigin(for screen: NSScreen) -> NSPoint? {
        guard let map = UserDefaults.standard.dictionary(forKey: windowPositionsKey) as? [String: String] else {
            return nil
        }
        let f = screen.frame
        let key = String(format: "(%.1f, %.1f, %.1f, %.1f)", f.origin.x, f.origin.y, f.width, f.height)
        if let exact = map[key] {
            return NSPointFromString(exact)
        }
        // Match Raycast's "<displayID>(x, y, w, h)" key suffix!
        if let match = map.first(where: { $0.key.hasSuffix(key) }) {
            return NSPointFromString(match.value)
        }
        return nil
    }

    static func saveWindowOrigin(_ origin: NSPoint, for screen: NSScreen) {
        var map = (UserDefaults.standard.dictionary(forKey: windowPositionsKey) as? [String: String]) ?? [:]
        let f = screen.frame
        let key = String(format: "(%.1f, %.1f, %.1f, %.1f)", f.origin.x, f.origin.y, f.width, f.height)
        map[key] = NSStringFromPoint(origin)
        UserDefaults.standard.set(map, forKey: windowPositionsKey)
    }

    /// Import an unencrypted `.rayconfig` JSON file exported from Raycast ("Export Settings & Data" without password).
    static func importRayconfig(from url: URL, core: CoreBridge) -> RayconfigImportSummary {
        var summary = RayconfigImportSummary()
        guard let data = try? Data(contentsOf: url) else {
            summary.errorMessage = "Could not read file."
            return summary
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            summary.errorMessage = "File is encrypted or invalid JSON. In Raycast, export without a password."
            return summary
        }

        // 1. Quicklinks
        if let qlinks = json["quicklinks"] as? [[String: Any]] {
            for item in qlinks {
                let name = (item["name"] as? String) ?? ""
                let link = (item["link"] as? String) ?? (item["url"] as? String) ?? ""
                let kw = (item["alias"] as? String)
                    ?? (item["keyword"] as? String)
                    ?? name.lowercased().replacingOccurrences(of: " ", with: "")
                guard !name.isEmpty, !link.isEmpty else { continue }
                let normalizedLink = link
                    .replacingOccurrences(of: "{argument}", with: "{query}")
                    .replacingOccurrences(of: "{argument name=\"query\"}", with: "{query}")
                core.upsertQuicklink(name: name, keyword: kw, urlTemplate: normalizedLink)
                summary.quicklinksImported += 1
            }
        }

        // 2. Snippets
        if let snippets = json["snippets"] as? [[String: Any]] {
            for item in snippets {
                let name = (item["name"] as? String) ?? ""
                let text = (item["text"] as? String) ?? (item["content"] as? String) ?? ""
                let kw = (item["keyword"] as? String) ?? ""
                guard !name.isEmpty, !kw.isEmpty, !text.isEmpty else { continue }
                core.upsertSnippet(name: name, keyword: kw, content: text)
                summary.snippetsImported += 1
            }
        }

        // 3. Global hotkey if present
        if let prefs = json["preferences"] as? [String: Any],
           let hk = prefs["globalHotkey"] as? String,
           HotkeySpec.parse(hk) != nil {
            savedGlobalHotkey = hk
            summary.globalHotkeyImported = hk
        }

        // 4. Command aliases & hotkeys (Raycast exports under `commands`, `builtinCommands`, `applications`, or `hotkeys`/`aliases`)
        let sections = ["commands", "builtinCommands", "applications", "extensions"]
        for key in sections {
            if let dict = json[key] as? [String: Any] {
                for (rawId, rawVal) in dict {
                    guard let entry = rawVal as? [String: Any] else { continue }
                    let alias = (entry["alias"] as? String) ?? ""
                    let hotkey = (entry["hotkey"] as? String) ?? ""
                    guard !alias.isEmpty || !hotkey.isEmpty else { continue }
                    if let (targetId, label) = mapRaycastCommandID(rawId, entry: entry) {
                        core.upsertCommandBinding(targetId: targetId, label: label, alias: alias, hotkey: hotkey)
                        summary.bindingsImported += 1
                    }
                }
            } else if let arr = json[key] as? [[String: Any]] {
                for entry in arr {
                    let rawId = (entry["id"] as? String) ?? (entry["path"] as? String) ?? (entry["name"] as? String) ?? ""
                    let alias = (entry["alias"] as? String) ?? ""
                    let hotkey = (entry["hotkey"] as? String) ?? ""
                    guard !rawId.isEmpty, (!alias.isEmpty || !hotkey.isEmpty) else { continue }
                    if let (targetId, label) = mapRaycastCommandID(rawId, entry: entry) {
                        core.upsertCommandBinding(targetId: targetId, label: label, alias: alias, hotkey: hotkey)
                        summary.bindingsImported += 1
                    }
                }
            }
        }

        return summary
    }

    private static func mapRaycastCommandID(_ rawId: String, entry: [String: Any]) -> (String, String)? {
        let lower = rawId.lowercased()
        if lower.hasSuffix(".app") {
            let label = URL(fileURLWithPath: rawId).deletingPathExtension().lastPathComponent
            return ("app:\(rawId)", label)
        }
        if lower.contains("clipboard") {
            return ("mode:clipboard", "Clipboard History")
        }
        if lower.contains("snippet") {
            return ("mode:snippets", "Snippets")
        }
        if lower.contains("file") && lower.contains("search") {
            return ("mode:files", "File Search")
        }

        let winMap: [(String, String, String)] = [
            ("left-half", "win:left-half", "Left Half"),
            ("right-half", "win:right-half", "Right Half"),
            ("top-half", "win:top-half", "Top Half"),
            ("bottom-half", "win:bottom-half", "Bottom Half"),
            ("almost-maximize", "win:almost-maximize", "Almost Maximize"),
            ("maximize", "win:maximize", "Maximize Window"),
            ("center-third", "win:center-third", "Center Third"),
            ("first-third", "win:first-third", "First Third"),
            ("last-third", "win:last-third", "Last Third"),
            ("first-two-thirds", "win:first-two-thirds", "First Two Thirds"),
            ("last-two-thirds", "win:last-two-thirds", "Last Two Thirds"),
            ("top-left", "win:top-left", "Top Left Quarter"),
            ("top-right", "win:top-right", "Top Right Quarter"),
            ("bottom-left", "win:bottom-left", "Bottom Left Quarter"),
            ("bottom-right", "win:bottom-right", "Bottom Right Quarter"),
            ("next-display", "win:next-display", "Next Display"),
            ("restore", "win:restore", "Restore Window"),
            ("center", "win:center", "Center Window"),
        ]
        for (needle, target, label) in winMap {
            if lower.contains(needle) {
                return (target, label)
            }
        }

        if let path = entry["path"] as? String, path.hasSuffix(".app") {
            let label = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            return ("app:\(path)", label)
        }
        return nil
    }
}
