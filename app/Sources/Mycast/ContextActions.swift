import AppKit
import Foundation

enum ContextActionKind: Equatable {
    // App actions
    case openApp(String)
    case quitApp(String)
    case forceQuitApp(String)
    case hideApp(String)
    case uninstallApp(String)

    // Folder & File actions
    case browseFolder(String)
    case openFile(String)
    case revealInFinder(String)
    case openInGhostty(String)
    case renamePath(String)
    case copyFile(String)
    case copyPath(String)
    case trashPath(String)

    // Clipboard / Snippet / Quicklink / Command
    case pastePrimary
    case copyPrimary
    case togglePinClipboard
    case annotateClipboardImage(String)
    case deleteClipboard
    case openSettings(SettingsSection)
}

struct ContextAction: Identifiable, Equatable {
    let id: String
    let title: String
    let icon: String
    let shortcut: String
    let isDestructive: Bool
    let kind: ContextActionKind

    init(
        id: String,
        title: String,
        icon: String,
        shortcut: String = "",
        isDestructive: Bool = false,
        kind: ContextActionKind
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.shortcut = shortcut
        self.isDestructive = isDestructive
        self.kind = kind
    }
}

struct UninstallPreview: Equatable {
    let appURL: URL
    let appName: String
    let relatedURLs: [URL]
    let totalSizeText: String
}

enum ContextActionsHelper {
    static func isAppRunning(path: String) -> Bool {
        let target = URL(fileURLWithPath: path).standardizedFileURL
        return NSWorkspace.shared.runningApplications.contains {
            !$0.isTerminated && $0.bundleURL?.standardizedFileURL == target
        }
    }

    static func runningApp(path: String) -> NSRunningApplication? {
        let target = URL(fileURLWithPath: path).standardizedFileURL
        return NSWorkspace.shared.runningApplications.first {
            !$0.isTerminated && $0.bundleURL?.standardizedFileURL == target
        }
    }

    static func isSystemProtectedApp(path: String) -> Bool {
        path.hasPrefix("/System/")
    }

    static func actions(forBrowsingChild child: FolderChildItem) -> [ContextAction] {
        let path = child.url.path
        if child.isDirectory {
            return folderActions(path: path)
        } else {
            return fileActions(path: path)
        }
    }

    static func actions(for item: SearchResultItem) -> [ContextAction] {
        switch item.kind {
        case "app":
            var list: [ContextAction] = [
                ContextAction(id: "open-app", title: "Open Application", icon: "arrow.up.forward.app", shortcut: "↩", kind: .openApp(item.payload))
            ]
            if isAppRunning(path: item.payload) {
                list.append(ContextAction(id: "quit-app", title: "Quit Application", icon: "xmark.circle", shortcut: "⌘Q", isDestructive: true, kind: .quitApp(item.payload)))
                list.append(ContextAction(id: "force-quit", title: "Force Quit", icon: "bolt.slash", shortcut: "⌥⌘Q", isDestructive: true, kind: .forceQuitApp(item.payload)))
                list.append(ContextAction(id: "hide-app", title: "Hide Application", icon: "eye.slash", kind: .hideApp(item.payload)))
            }
            list.append(ContextAction(id: "reveal", title: "Show in Finder", icon: "folder", shortcut: "⌘↩", kind: .revealInFinder(item.payload)))
            list.append(ContextAction(id: "copy-path", title: "Copy Path", icon: "doc.on.clipboard", shortcut: "⇧⌘C", kind: .copyPath(item.payload)))
            if !isSystemProtectedApp(path: item.payload) {
                list.append(ContextAction(id: "uninstall", title: "Uninstall Application…", icon: "trash", isDestructive: true, kind: .uninstallApp(item.payload)))
            }
            return list

        case "file":
            if item.isFolder {
                return folderActions(path: item.payload)
            } else {
                return fileActions(path: item.payload)
            }

        case "clipboard":
            var list: [ContextAction] = [
                ContextAction(id: "paste", title: "Paste to Active App", icon: "doc.on.clipboard", shortcut: "↩", kind: .pastePrimary),
                ContextAction(id: "copy", title: "Copy to Clipboard", icon: "doc.on.doc", shortcut: "⌘C", kind: .copyPrimary),
                ContextAction(id: "pin", title: item.pinned ? "Unpin Entry" : "Pin Entry", icon: item.pinned ? "pin.slash" : "pin", shortcut: "⌘P", kind: .togglePinClipboard)
            ]
            if item.isClipboardImage {
                list.append(ContextAction(id: "annotate", title: "Annotate in Editor", icon: "pencil.and.outline", kind: .annotateClipboardImage(item.payload)))
            }
            list.append(ContextAction(id: "delete-clip", title: "Delete Entry", icon: "trash", shortcut: "⌃X", isDestructive: true, kind: .deleteClipboard))
            return list

        case "snippet":
            return [
                ContextAction(id: "paste-snip", title: "Paste Expanded Snippet", icon: "text.insert", shortcut: "↩", kind: .pastePrimary),
                ContextAction(id: "copy-snip", title: "Copy Expanded Snippet", icon: "doc.on.doc", shortcut: "⌘C", kind: .copyPrimary),
                ContextAction(id: "edit-snips", title: "Manage Snippets…", icon: "slider.horizontal.3", kind: .openSettings(.snippets))
            ]

        case "quicklink":
            return [
                ContextAction(id: "open-ql", title: "Open Link", icon: "safari", shortcut: "↩", kind: .pastePrimary),
                ContextAction(id: "copy-ql", title: "Copy URL", icon: "link", shortcut: "⌘C", kind: .copyPrimary),
                ContextAction(id: "edit-ql", title: "Manage Quicklinks…", icon: "slider.horizontal.3", kind: .openSettings(.quicklinks))
            ]

        default:
            return [
                ContextAction(id: "run-cmd", title: "Run Command", icon: "play.fill", shortcut: "↩", kind: .pastePrimary),
                ContextAction(id: "settings", title: "Open Settings…", icon: "gearshape", shortcut: "⌘,", kind: .openSettings(.general))
            ]
        }
    }

    private static func folderActions(path: String) -> [ContextAction] {
        [
            ContextAction(id: "browse", title: "Browse Inside", icon: "folder.badge.plus", shortcut: "→", kind: .browseFolder(path)),
            ContextAction(id: "reveal", title: "Open in Finder", icon: "macwindow", shortcut: "⌘↩", kind: .revealInFinder(path)),
            ContextAction(id: "ghostty", title: "Open in Ghostty", icon: "terminal", shortcut: "⌘G", kind: .openInGhostty(path)),
            ContextAction(id: "rename", title: "Rename…", icon: "pencil", shortcut: "⌘R", kind: .renamePath(path)),
            ContextAction(id: "copy-path", title: "Copy Path", icon: "doc.on.clipboard", shortcut: "⇧⌘C", kind: .copyPath(path)),
            ContextAction(id: "trash", title: "Move to Trash", icon: "trash", shortcut: "⌃X", isDestructive: true, kind: .trashPath(path))
        ]
    }

    private static func fileActions(path: String) -> [ContextAction] {
        let parentDir = URL(fileURLWithPath: path).deletingLastPathComponent().path
        return [
            ContextAction(id: "open-file", title: "Open File", icon: "arrow.up.right.square", shortcut: "↩", kind: .openFile(path)),
            ContextAction(id: "reveal", title: "Show in Finder", icon: "folder", shortcut: "⌘↩", kind: .revealInFinder(path)),
            ContextAction(id: "ghostty", title: "Open Folder in Ghostty", icon: "terminal", shortcut: "⌘G", kind: .openInGhostty(parentDir)),
            ContextAction(id: "rename", title: "Rename…", icon: "pencil", shortcut: "⌘R", kind: .renamePath(path)),
            ContextAction(id: "copy-file", title: "Copy File", icon: "doc.on.doc", shortcut: "⌘C", kind: .copyFile(path)),
            ContextAction(id: "copy-path", title: "Copy Path", icon: "doc.on.clipboard", shortcut: "⇧⌘C", kind: .copyPath(path)),
            ContextAction(id: "trash", title: "Move to Trash", icon: "trash", shortcut: "⌃X", isDestructive: true, kind: .trashPath(path))
        ]
    }

    static func openDirectoryInGhostty(_ dirPath: String) {
        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
        let ghosttyURL = URL(fileURLWithPath: "/Applications/Ghostty.app")
        let fallbackTerminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let appURL = FileManager.default.fileExists(atPath: ghosttyURL.path) ? ghosttyURL : fallbackTerminalURL

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([dirURL], withApplicationAt: appURL, configuration: config)
    }

    static func buildUninstallPreview(appPath: String) -> UninstallPreview {
        let appURL = URL(fileURLWithPath: appPath)
        let bundle = Bundle(url: appURL)
        let appName = appURL.deletingPathExtension().lastPathComponent
        let bundleID = bundle?.bundleIdentifier

        let home = FileManager.default.homeDirectoryForCurrentUser
        let fm = FileManager.default
        var related: [URL] = []
        var seen = Set<String>()

        func addIfExists(_ url: URL) {
            let p = url.standardizedFileURL.path
            guard !seen.contains(p), fm.fileExists(atPath: p) else { return }
            seen.insert(p)
            related.append(url)
        }

        if let bid = bundleID, !bid.isEmpty {
            addIfExists(home.appendingPathComponent("Library/Application Support/\(bid)"))
            addIfExists(home.appendingPathComponent("Library/Caches/\(bid)"))
            addIfExists(home.appendingPathComponent("Library/HTTPStorages/\(bid)"))
            addIfExists(home.appendingPathComponent("Library/Preferences/\(bid).plist"))
            addIfExists(home.appendingPathComponent("Library/Saved Application State/\(bid).savedState"))
            addIfExists(home.appendingPathComponent("Library/WebKit/\(bid)"))
            addIfExists(home.appendingPathComponent("Library/Logs/\(bid)"))
        }
        if !appName.isEmpty {
            addIfExists(home.appendingPathComponent("Library/Application Support/\(appName)"))
            addIfExists(home.appendingPathComponent("Library/Caches/\(appName)"))
            addIfExists(home.appendingPathComponent("Library/Logs/\(appName)"))
        }

        var totalBytes: Int64 = directorySize(url: appURL)
        for u in related {
            totalBytes += directorySize(url: u)
        }
        let formatted = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)

        return UninstallPreview(
            appURL: appURL,
            appName: appName,
            relatedURLs: related,
            totalSizeText: formatted
        )
    }

    private static func directorySize(url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        }
        guard let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else {
            return 0
        }
        var sum: Int64 = 0
        var count = 0
        for case let fileURL as URL in en {
            if let sz = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                sum += Int64(sz)
            }
            count += 1
            if count > 4000 { break }
        }
        return sum
    }
}
