import AppKit
import SwiftUI

@main
@MainActor
final class MycastApp: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var panel: LauncherPanel?
    private var settingsController = SettingsWindowController()
    private var hotkeyManager: HotkeyManager?
    private var localKeyMonitor: Any?

    private var core: CoreBridge!
    private var windowManager: WindowManager!
    private var clipboardMonitor: ClipboardMonitor!
    private var snippetExpander: SnippetExpander!
    private var dictationManager: DictationManager!
    private var screenshotManager: ScreenshotManager!
    private var viewModel: LauncherViewModel!

    static func main() {
        let app = NSApplication.shared
        let delegate = MycastApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Bootstrap readable Raycast plist preferences (global hotkey, system appearance, window positions)
        _ = RaycastImporter.bootstrapFromRaycastIfNeeded()

        core = CoreBridge()
        core.startIndexing()

        windowManager = WindowManager()
        clipboardMonitor = ClipboardMonitor(core: core)
        clipboardMonitor.start()

        snippetExpander = SnippetExpander(core: core, clipboardMonitor: clipboardMonitor)
        snippetExpander.startIfTrusted()

        dictationManager = DictationManager(clipboardMonitor: clipboardMonitor)
        screenshotManager = ScreenshotManager(clipboardMonitor: clipboardMonitor)

        viewModel = LauncherViewModel(
            core: core,
            windowManager: windowManager,
            clipboardMonitor: clipboardMonitor,
            snippetExpander: snippetExpander,
            dictationManager: dictationManager,
            screenshotManager: screenshotManager
        )
        viewModel.onRequestDismiss = { [weak self] in
            self?.hideLauncher()
        }
        viewModel.onRequestOpenSettings = { [weak self] section in
            self?.openSettings(section: section)
        }
        viewModel.onHotkeysChanged = { [weak self] in
            self?.registerAllHotkeys()
        }
        viewModel.onMenuBarVisibilityChanged = { [weak self] visible in
            self?.updateMenuBarVisibility(visible)
        }
        viewModel.onGlassStyleChanged = { [weak self] style, appearance in
            self?.panel?.applyGlassStyle(style, appearance: appearance)
        }

        let launcherView = LauncherView(vm: viewModel)
        let launcherPanel = LauncherPanel(rootView: launcherView)
        launcherPanel.applyGlassStyle(viewModel.glassStyle, appearance: viewModel.appearanceMode)
        launcherPanel.onDismiss = { [weak self] in
            self?.hideLauncher()
        }
        launcherPanel.shouldKeepVisibleOnResign = { [weak self] in
            self?.screenshotManager.isCapturing == true
        }
        self.panel = launcherPanel

        hotkeyManager = HotkeyManager()
        registerAllHotkeys()
        updateMenuBarVisibility(viewModel.showInMenuBar)
        LoginItemManager.setEnabled(viewModel.launchAtLogin)
        installKeyboardMonitor()

        // Show immediately on manual launch; stay silent when auto-started at login (--background).
        if !CommandLine.arguments.contains("--background") {
            showLauncher()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        clipboardMonitor?.stop()
        snippetExpander?.stop()
        dictationManager?.shutdown()
        viewModel?.calendarManager.stopLiveTick()
        hotkeyManager?.unregisterAll()
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
    }

    private func registerAllHotkeys() {
        guard let hm = hotkeyManager else { return }
        let preferred = RaycastImporter.savedGlobalHotkey
        let fallback = (preferred == "Control-49") ? "Command-Shift-49" : "Control-49"
        hm.registerMainHotkey(preferred, fallback: fallback) { [weak self] in
            Task { @MainActor in
                self?.toggleLauncher()
            }
        }
        viewModel.preferredMainHotkey = hm.preferredMainHotkey
        viewModel.activeMainHotkey = hm.activeMainHotkey
        viewModel.mainHotkeyConflict = hm.mainHotkeyConflict

        let cmdBindings = core.listCommandBindings()
            .filter { !$0.hotkey.isEmpty }
            .map { (targetId: $0.targetId, hotkey: $0.hotkey) }
        hm.setCommandHotkeys(cmdBindings) { [weak self] targetId in
            Task { @MainActor in
                self?.handleCommandHotkey(targetId)
            }
        }
        refreshStatusMenuTitle()
    }

    private func handleCommandHotkey(_ targetId: String) {
        if targetId.hasPrefix("win:") {
            let front = NSWorkspace.shared.frontmostApplication
            _ = windowManager.execute(actionID: targetId, targetApp: front)
            return
        }
        if targetId.hasPrefix("app:") {
            let path = String(targetId.dropFirst(4))
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if let running = NSWorkspace.shared.runningApplications.first(where: {
                $0.bundleURL?.standardizedFileURL == url && !$0.isTerminated
            }) {
                if running.isActive {
                    running.hide()
                } else {
                    running.activate()
                }
            } else {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
            return
        }
        switch targetId {
        case "mode:clipboard":
            if let panel, panel.isVisible, viewModel.mode == .clipboard {
                hideLauncher()
            } else {
                showLauncher(mode: .clipboard)
            }
        case "mode:snippets":
            if let panel, panel.isVisible, viewModel.mode == .snippets {
                hideLauncher()
            } else {
                showLauncher(mode: .snippets)
            }
        case "mode:files":
            if let panel, panel.isVisible, viewModel.mode == .files {
                hideLauncher()
            } else {
                showLauncher(mode: .files)
            }
        case "cmd:screenshot-area":
            screenshotManager.captureArea()
        case "cmd:screenshot-full":
            screenshotManager.captureFullscreen()
        case "cmd:screenshot-window":
            screenshotManager.captureWindow()
        case "cmd:screenshot-ocr":
            screenshotManager.captureTextOCR()
        case "cmd:screen-record":
            hideLauncher()
            screenshotManager.recordScreen()
        case "cmd:screenshot-annotate-clip":
            hideLauncher()
            screenshotManager.annotateClipboardImage()
        case "cmd:convert-media":
            if let panel, panel.isVisible, viewModel.showMediaConverter {
                hideLauncher()
            } else {
                showLauncher()
                viewModel.openMediaConverter()
            }
        case "mode:sysmon":
            if let panel, panel.isVisible, viewModel.showSystemMonitor {
                hideLauncher()
            } else {
                showLauncher()
                viewModel.openSystemMonitor()
            }
        default:
            showLauncher()
        }
    }

    private func refreshStatusMenuTitle() {
        guard let first = statusItem?.menu?.items.first else { return }
        first.title = "Toggle Mycast (\(HotkeySpec.display(viewModel.activeMainHotkey)))"
    }

    private func updateMenuBarVisibility(_ visible: Bool) {
        if visible {
            if statusItem == nil {
                setupStatusItem()
            }
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "bolt.circle.fill", accessibilityDescription: "Mycast")
            button.image?.isTemplate = true
        }

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Toggle Mycast (\(HotkeySpec.display(viewModel.activeMainHotkey)))", action: #selector(menuToggle), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Clipboard History (⌥ Space)", action: #selector(menuClipboard), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Window Management", action: #selector(menuWindows), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Hotkeys, Snippets & Links…", action: #selector(menuManage), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "Import Raycast (.rayconfig)…", action: #selector(menuImportRaycast), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Re-index Files & Apps", action: #selector(menuReindex), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Mycast", action: #selector(menuQuit), keyEquivalent: "q"))

        for mi in menu.items { mi.target = self }
        item.menu = menu
        self.statusItem = item
    }

    private func installKeyboardMonitor() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible, event.window === panel else { return event }

            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            if self.viewModel.showMediaConverter {
                if event.keyCode == 53 {
                    self.viewModel.closeMediaConverter()
                    return nil
                }
                return event
            }

            if self.viewModel.showActionsMenu {
                let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
                if mods == .command && ch == "k" {
                    self.viewModel.closeActionsMenu()
                    return nil
                }
                if self.viewModel.renamingURL != nil {
                    if event.keyCode == 53 {
                        self.viewModel.renamingURL = nil
                        return nil
                    }
                    return event
                }
                if self.viewModel.uninstallPreview != nil {
                    if event.keyCode == 53 {
                        self.viewModel.uninstallPreview = nil
                        return nil
                    }
                    if event.keyCode == 36 || event.keyCode == 76 {
                        self.viewModel.confirmUninstall()
                        return nil
                    }
                    return nil
                }
                // Match displayed shortcut badges inside ⌘K popover
                if mods == .command {
                    if event.keyCode == 36 || event.keyCode == 76, self.viewModel.triggerContextActionByShortcut("⌘↩") { return nil }
                    if ch == "q", self.viewModel.triggerContextActionByShortcut("⌘Q") { return nil }
                    if ch == "g", self.viewModel.triggerContextActionByShortcut("⌘G") { return nil }
                    if ch == "r", self.viewModel.triggerContextActionByShortcut("⌘R") { return nil }
                    if ch == "c", self.viewModel.triggerContextActionByShortcut("⌘C") { return nil }
                    if ch == "p", self.viewModel.triggerContextActionByShortcut("⌘P") { return nil }
                    if ch == ",", self.viewModel.triggerContextActionByShortcut("⌘,") { return nil }
                } else if mods == [.command, .option], ch == "q", self.viewModel.triggerContextActionByShortcut("⌥⌘Q") {
                    return nil
                } else if mods == [.command, .shift], ch == "c", self.viewModel.triggerContextActionByShortcut("⇧⌘C") {
                    return nil
                } else if mods == .control, ch == "x", self.viewModel.triggerContextActionByShortcut("⌃X") {
                    return nil
                }
                switch event.keyCode {
                case 125:
                    self.viewModel.moveActionSelection(delta: 1)
                    return nil
                case 126:
                    self.viewModel.moveActionSelection(delta: -1)
                    return nil
                case 36, 76:
                    self.viewModel.executeSelectedAction()
                    return nil
                case 53:
                    if !self.viewModel.actionFilter.isEmpty {
                        self.viewModel.actionFilter = ""
                    } else {
                        self.viewModel.closeActionsMenu()
                    }
                    return nil
                default:
                    return event
                }
            }

            if self.viewModel.showSystemMonitor {
                switch event.keyCode {
                case 125:
                    self.viewModel.moveSystemMonitorTab(delta: 1)
                    return nil
                case 126:
                    self.viewModel.moveSystemMonitorTab(delta: -1)
                    return nil
                case 51:
                    if self.viewModel.systemMonitorFilter.isEmpty {
                        self.viewModel.closeSystemMonitor()
                        return nil
                    }
                case 53:
                    if !self.viewModel.systemMonitorFilter.isEmpty {
                        self.viewModel.systemMonitorFilter = ""
                    } else {
                        self.viewModel.closeSystemMonitor()
                    }
                    return nil
                default:
                    break
                }
                return event
            }

            switch event.keyCode {
            case 125: // Down arrow
                self.viewModel.moveSelection(delta: 1)
                return nil
            case 126: // Up arrow
                self.viewModel.moveSelection(delta: -1)
                return nil
            case 124: // Right arrow -> drill into highlighted folder when cursor is at end of text (or Cmd+Right)
                if mods.contains(.command) || self.isCursorAtEndOfSearch(in: panel) {
                    if let child = self.viewModel.selectedBrowsingItem, child.isDirectory {
                        self.viewModel.enterFolder(child.url.path)
                        return nil
                    } else if let sel = self.viewModel.selectedItem, sel.isFolder {
                        self.viewModel.enterFolder(sel.payload)
                        return nil
                    }
                }
            case 123: // Left arrow -> step out one folder level when cursor is at start of text (or Cmd+Left)
                if self.viewModel.browsingFolderPath != nil && (mods.contains(.command) || self.isCursorAtStartOfSearch(in: panel)) {
                    self.viewModel.leaveFolder()
                    return nil
                }
            case 51: // Backspace on empty sub-mode or folder browser steps back
                if self.viewModel.query.isEmpty {
                    if self.viewModel.browsingFolderPath != nil {
                        self.viewModel.leaveFolder()
                        return nil
                    }
                    if self.viewModel.mode != .all {
                        self.viewModel.mode = .all
                        return nil
                    }
                }
            case 53: // Escape -> return straight to main window from folder browser, or clear/dismiss
                if self.viewModel.browsingFolderPath != nil {
                    self.viewModel.exitFolderBrowserToMain()
                } else if !self.viewModel.query.isEmpty {
                    self.viewModel.query = ""
                } else if self.viewModel.mode != .all {
                    self.viewModel.mode = .all
                } else {
                    self.hideLauncher()
                }
                return nil
            case 48: // Tab -> cycle search mode
                self.viewModel.cycleMode(forward: !mods.contains(.shift))
                return nil
            case 36, 76: // Return / Enter
                self.viewModel.activatePrimary(revealInFinder: mods.contains(.command))
                return nil
            default:
                break
            }

            if mods == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "c":
                    self.viewModel.copySelectedPayload()
                    return nil
                case "p":
                    self.viewModel.togglePinSelectedClipboard()
                    return nil
                case "k":
                    self.viewModel.toggleActionsMenu()
                    return nil
                case "g":
                    self.viewModel.openSelectedInGhostty()
                    return nil
                case "r":
                    self.viewModel.startRenameSelected()
                    return nil
                case ",":
                    self.openSettings(section: .general)
                    return nil
                case "1", "2", "3", "4", "5", "6", "7", "8", "9":
                    if let n = Int(event.charactersIgnoringModifiers ?? ""), n >= 1, n <= self.viewModel.items.count {
                        self.viewModel.selectedIndex = n - 1
                        self.viewModel.execute(item: self.viewModel.items[n - 1])
                        return nil
                    }
                default:
                    break
                }
            }

            return event
        }
    }

    private func isCursorAtEndOfSearch(in panel: NSPanel) -> Bool {
        guard let editor = panel.firstResponder as? NSTextView else { return true }
        let range = editor.selectedRange()
        return range.length == 0 && range.location >= (editor.string as NSString).length
    }

    private func isCursorAtStartOfSearch(in panel: NSPanel) -> Bool {
        guard let editor = panel.firstResponder as? NSTextView else { return true }
        let range = editor.selectedRange()
        return range.length == 0 && range.location == 0
    }

    func toggleLauncher() {
        guard let panel else { return }
        if panel.isVisible {
            hideLauncher()
        } else {
            showLauncher()
        }
    }

    func showLauncher(mode: SearchMode? = nil) {
        guard let panel else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let previous = (front?.processIdentifier == ProcessInfo.processInfo.processIdentifier)
            ? viewModel.previousApp
            : front

        if let m = mode {
            viewModel.mode = m
        }
        viewModel.onPanelShown(previousApp: previous)
        panel.positionOnActiveScreen()
        // Keep the frontmost app active (no gray traffic lights, preserves window focus for tiling/paste)
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.focusSearchField()
        DispatchQueue.main.async { [weak panel] in
            guard let panel, panel.isVisible else { return }
            if !panel.isKeyWindow { panel.makeKey() }
            panel.focusSearchField()
        }
    }

    func hideLauncher() {
        panel?.orderOut(nil)
        viewModel.resetOnDismiss()
    }

    func openSettings(section: SettingsSection = .general) {
        hideLauncher()
        settingsController.show(viewModel: viewModel, initialSection: section)
    }

    @objc private func menuToggle() { toggleLauncher() }
    @objc private func menuClipboard() { showLauncher(mode: .clipboard) }
    @objc private func menuWindows() { showLauncher(mode: .windows) }
    @objc private func menuManage() {
        openSettings(section: .general)
    }
    @objc private func menuImportRaycast() {
        showLauncher()
        viewModel.importRayconfigInteractive()
    }
    @objc private func menuReindex() { viewModel.reindexFiles() }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}

enum LoginItemManager {
    private static let label = "dev.mycast.app"

    private static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
    }

    static func setEnabled(_ enabled: Bool) {
        let fm = FileManager.default
        if !enabled {
            try? fm.removeItem(at: plistURL)
            return
        }
        let appPath = Bundle.main.bundlePath
        guard appPath.hasSuffix(".app") else { return }

        let dir = plistURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/usr/bin/open", "-a", appPath, "--args", "--background"],
            "RunAtLoad": true,
            "ProcessType": "Interactive"
        ]
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: plistURL, options: .atomic)
        }
    }
}
