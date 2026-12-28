import AppKit
import Combine
import Foundation
import ImageIO

@MainActor
final class LauncherViewModel: ObservableObject {
    @Published var query: String = "" {
        didSet { performSearch() }
    }
    @Published var mode: SearchMode = .all {
        didSet { performSearch() }
    }
    @Published var items: [SearchResultItem] = []
    @Published var calc: CalcOutput?
    @Published var selectedIndex: Int = 0 {
        didSet { updateFolderPreviewIfNeeded() }
    }
    @Published var browsingFolderPath: String? = nil
    @Published var browsingAllChildren: [FolderChildItem] = []
    @Published var browsingFilteredChildren: [FolderChildItem] = []
    @Published var previewFolderChildren: [FolderChildItem] = []
    @Published var browsingPreview: FilePreviewContent? = nil
    @Published var queryUs: Int = 0
    @Published var stats: EngineStats = .empty
    @Published var toastMessage: String?
    @Published var snippets: [SnippetModel] = []
    @Published var quicklinks: [QuicklinkModel] = []
    @Published var commandBindings: [CommandBindingModel] = []
    @Published var preferredMainHotkey: String = RaycastImporter.savedGlobalHotkey
    @Published var activeMainHotkey: String = "Option-49"
    @Published var mainHotkeyConflict: Bool = false
    @Published var accessibilityTrusted: Bool = WindowManager.isAccessibilityTrusted
    @Published var residentMemoryMB: Double = 0
    @Published var showInMenuBar: Bool = UserDefaults.standard.bool(forKey: "mycast.showInMenuBar")
    @Published var launchAtLogin: Bool = UserDefaults.standard.object(forKey: "mycast.launchAtLogin") == nil
        ? true
        : UserDefaults.standard.bool(forKey: "mycast.launchAtLogin")
    @Published var glassStyle: LauncherGlassStyle = LauncherGlassStyle(
        rawValue: UserDefaults.standard.string(forKey: "mycast.glassStyle") ?? ""
    ) ?? .clear
    @Published var appearanceMode: LauncherAppearanceMode = LauncherAppearanceMode(
        rawValue: UserDefaults.standard.string(forKey: "mycast.appearanceMode") ?? ""
    ) ?? .dark
    @Published var showSystemMonitor: Bool = false
    @Published var showMediaConverter: Bool = false
    @Published var systemMonitorTab: SystemMonitorTab = .overview
    @Published var systemMonitorFilter: String = ""
    @Published var showActionsMenu: Bool = false
    @Published var actionFilter: String = "" {
        didSet { selectedActionIndex = 0 }
    }
    @Published var selectedActionIndex: Int = 0
    @Published var renamingURL: URL? = nil
    @Published var renameDraft: String = ""
    @Published var uninstallPreview: UninstallPreview? = nil
    @Published var focusSearchNonce: Int = 0

    let core: CoreBridge
    let windowManager: WindowManager
    let clipboardMonitor: ClipboardMonitor
    let snippetExpander: SnippetExpander
    let dictationManager: DictationManager
    let screenshotManager: ScreenshotManager
    let systemMonitor = SystemMonitor()
    let mediaConverter = MediaConverter()
    let calendarManager = CalendarManager()

    var previousApp: NSRunningApplication?
    var onRequestDismiss: (() -> Void)?
    var onRequestOpenSettings: ((SettingsSection) -> Void)?
    var onHotkeysChanged: (() -> Void)?
    var onMenuBarVisibilityChanged: ((Bool) -> Void)?
    var onGlassStyleChanged: ((LauncherGlassStyle, LauncherAppearanceMode) -> Void)?

    private let iconCache = NSCache<NSString, NSImage>()
    private let previewCache = NSCache<NSString, NSImage>()
    private var statsTimer: Timer?
    private var toastTask: Task<Void, Never>?
    private var folderPreviewTask: Task<Void, Never>?

    init(
        core: CoreBridge,
        windowManager: WindowManager,
        clipboardMonitor: ClipboardMonitor,
        snippetExpander: SnippetExpander,
        dictationManager: DictationManager,
        screenshotManager: ScreenshotManager
    ) {
        self.core = core
        self.windowManager = windowManager
        self.clipboardMonitor = clipboardMonitor
        self.snippetExpander = snippetExpander
        self.dictationManager = dictationManager
        self.screenshotManager = screenshotManager
        iconCache.countLimit = 256
        previewCache.countLimit = 8

        performSearch()
        refreshMeta()
        startStatsPollingIfIndexing()
    }

    var selectedItem: SearchResultItem? {
        guard selectedIndex >= 0 && selectedIndex < items.count else { return nil }
        return items[selectedIndex]
    }

    func onPanelShown(previousApp: NSRunningApplication?) {
        self.previousApp = previousApp
        systemMonitor.start()
        calendarManager.startLiveTick()
        let runningPaths = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .compactMap { $0.bundleURL?.path }
        core.setRunningApps(runningPaths)
        accessibilityTrusted = WindowManager.isAccessibilityTrusted
        if accessibilityTrusted && !snippetExpander.isRunning {
            snippetExpander.startIfTrusted()
        }
        performSearch()
        refreshMeta()
        focusSearchNonce &+= 1
    }

    private var folderStack: [String] = []

    var selectedBrowsingItem: FolderChildItem? {
        guard browsingFolderPath != nil,
              selectedIndex >= 0 && selectedIndex < browsingFilteredChildren.count else { return nil }
        return browsingFilteredChildren[selectedIndex]
    }

    func enterFolder(_ path: String, preselectChildName: String? = nil, pushCurrent: Bool = true) {
        if pushCurrent, let current = browsingFolderPath, current != path {
            folderStack.append(current)
        }
        let children = FolderBrowser.listContents(of: path)
        browsingFolderPath = path
        browsingAllChildren = children
        browsingFilteredChildren = children
        query = ""
        if let target = preselectChildName,
           let matchIdx = children.firstIndex(where: { $0.name == target }) {
            selectedIndex = matchIdx
        } else {
            selectedIndex = 0
        }
        updateFolderPreviewIfNeeded()
    }

    func leaveFolder() {
        guard let current = browsingFolderPath else { return }
        let currentName = URL(fileURLWithPath: current).lastPathComponent
        if let prev = folderStack.popLast() {
            enterFolder(prev, preselectChildName: currentName, pushCurrent: false)
            return
        }
        let parent = URL(fileURLWithPath: current).deletingLastPathComponent().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if parent != current && current != "/" && current != home && current != "/Applications" && parent.hasPrefix(home) {
            enterFolder(parent, preselectChildName: currentName, pushCurrent: false)
        } else {
            exitFolderBrowserToMain()
        }
    }

    func exitFolderBrowserToMain() {
        folderPreviewTask?.cancel()
        folderPreviewTask = nil
        folderStack.removeAll()
        browsingFolderPath = nil
        browsingAllChildren = []
        browsingFilteredChildren = []
        browsingPreview = nil
        query = ""
        mode = .all
        performSearch()
    }

    func updateFolderPreviewIfNeeded() {
        folderPreviewTask?.cancel()
        folderPreviewTask = nil

        if browsingFolderPath != nil {
            previewFolderChildren = []
            guard let child = selectedBrowsingItem else {
                browsingPreview = nil
                return
            }
            let targetID = child.id
            folderPreviewTask = Task.detached(priority: .userInitiated) {
                let preview = FolderBrowser.preview(for: child)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.selectedBrowsingItem?.id == targetID else { return }
                    self.browsingPreview = preview
                }
            }
            return
        }

        if let sel = selectedItem, sel.isFolder {
            let targetPath = sel.payload
            folderPreviewTask = Task.detached(priority: .userInitiated) {
                let children = FolderBrowser.listContents(of: targetPath, limit: 150)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.browsingFolderPath == nil, self.selectedItem?.payload == targetPath else { return }
                    self.previewFolderChildren = children
                }
            }
        } else {
            previewFolderChildren = []
        }
    }

    private static func rasterizedIcon(forFile path: String, pointSize: CGFloat = 28) -> NSImage {
        let src = NSWorkspace.shared.icon(forFile: path)
        let px = Int(pointSize * 2) // Crisp @2x Retina bitmap (~12 KB vs multi-MB 1024px .icns reps)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            src.size = NSSize(width: pointSize, height: pointSize)
            return src
        }
        rep.size = NSSize(width: pointSize, height: pointSize)
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            src.draw(
                in: NSRect(x: 0, y: 0, width: pointSize, height: pointSize),
                from: .zero,
                operation: .copy,
                fraction: 1.0
            )
        }
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: NSSize(width: pointSize, height: pointSize))
        out.addRepresentation(rep)
        return out
    }

    func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        let img = Self.rasterizedIcon(forFile: path, pointSize: 28)
        iconCache.setObject(img, forKey: key)
        return img
    }

    func resetOnDismiss() {
        folderPreviewTask?.cancel()
        folderPreviewTask = nil
        previousApp = nil
        systemMonitor.stop()
        calendarManager.stopLiveTick()
        showSystemMonitor = false
        showMediaConverter = false
        closeActionsMenu()
        folderStack.removeAll()
        browsingFolderPath = nil
        browsingAllChildren = []
        browsingFilteredChildren = []
        previewFolderChildren = []
        browsingPreview = nil
        systemMonitorFilter = ""
        query = ""
        mode = .all
        selectedIndex = 0
    }

    func openMediaConverter() {
        showSystemMonitor = false
        showMediaConverter = true
    }

    func closeMediaConverter() {
        showMediaConverter = false
        focusSearchNonce &+= 1
    }

    func openSystemMonitor(tab: SystemMonitorTab = .overview) {
        systemMonitorTab = tab
        systemMonitorFilter = ""
        showSystemMonitor = true
        systemMonitor.activeTab = tab
        systemMonitor.start(detailed: true)
    }

    func closeSystemMonitor() {
        showSystemMonitor = false
        systemMonitorFilter = ""
        systemMonitor.detailedMode = false
        focusSearchNonce &+= 1
    }

    func moveSystemMonitorTab(delta: Int) {
        let all = SystemMonitorTab.allCases
        guard let idx = all.firstIndex(of: systemMonitorTab) else { return }
        systemMonitorTab = all[(idx + delta + all.count) % all.count]
        systemMonitor.activeTab = systemMonitorTab
    }

    func performSearch() {
        if browsingFolderPath != nil {
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty {
                browsingFilteredChildren = browsingAllChildren
            } else {
                browsingFilteredChildren = browsingAllChildren.filter { $0.name.lowercased().contains(q) }
            }
            selectedIndex = 0
            updateFolderPreviewIfNeeded()
            return
        }

        let res = core.search(query: query, mode: mode, limit: 40)
        self.calc = res.calc
        self.items = res.items
        self.queryUs = res.queryUs
        if mode == .clipboard && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let pinCount = res.items.prefix(while: \.pinned).count
            self.selectedIndex = (pinCount < res.items.count) ? pinCount : 0
        } else {
            self.selectedIndex = 0
        }
        updateFolderPreviewIfNeeded()
    }

    func refreshMeta() {
        stats = core.stats()
        snippets = core.listSnippets()
        quicklinks = core.listQuicklinks()
        commandBindings = core.listCommandBindings()
        accessibilityTrusted = WindowManager.isAccessibilityTrusted
        residentMemoryMB = Self.currentResidentMemoryMB()
    }

    func moveSelection(delta: Int) {
        let count = (browsingFolderPath != nil) ? browsingFilteredChildren.count : items.count
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    func cycleMode(forward: Bool = true) {
        let all = SearchMode.allCases
        guard let idx = all.firstIndex(of: mode) else { return }
        let nextIdx = (idx + (forward ? 1 : all.count - 1)) % all.count
        mode = all[nextIdx]
    }

    func activatePrimary(revealInFinder: Bool = false) {
        if browsingFolderPath != nil {
            guard let child = selectedBrowsingItem else { return }
            if revealInFinder {
                NSWorkspace.shared.activateFileViewerSelecting([child.url])
                onRequestDismiss?()
            } else if child.isDirectory {
                enterFolder(child.url.path)
            } else {
                NSWorkspace.shared.open(child.url)
                onRequestDismiss?()
            }
            return
        }

        // If calculator card is shown and no items (or query is purely calc), Enter copies calc result.
        if let calc = calc, items.isEmpty {
            copyCalcResult(calc)
            return
        }
        // If query is math with a calc result and user hits Enter with no strong app match, copy calc!
        if let calc = calc, let first = items.first, first.score < 200 {
            copyCalcResult(calc)
            return
        }
        guard let item = selectedItem else {
            if let calc = calc {
                copyCalcResult(calc)
            }
            return
        }
        execute(item: item, revealInFinder: revealInFinder)
    }

    func copyCalcResult(_ calc: CalcOutput) {
        clipboardMonitor.writeToPasteboard(calc.formatted, suppressRecord: false)
        showToast("Copied \(calc.formatted)")
        onRequestDismiss?()
    }

    func execute(item: SearchResultItem, revealInFinder: Bool = false) {
        core.recordUse(itemKey: item.id)

        switch item.kind {
        case "app":
            let url = URL(fileURLWithPath: item.payload)
            if revealInFinder {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else if let running = NSWorkspace.shared.runningApplications.first(where: {
                $0.bundleURL?.standardizedFileURL == url.standardizedFileURL && !$0.isTerminated
            }) {
                running.activate()
            } else {
                let config = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.openApplication(at: url, configuration: config)
            }
            onRequestDismiss?()

        case "file":
            let url = URL(fileURLWithPath: item.payload)
            if revealInFinder {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                NSWorkspace.shared.open(url)
            }
            onRequestDismiss?()

        case "clipboard":
            let target = previousApp
            onRequestDismiss?()
            if item.isClipboardImage {
                clipboardMonitor.copyAndPasteImage(filePath: item.payload, into: target)
            } else {
                clipboardMonitor.copyAndPaste(item.payload, into: target)
            }

        case "snippet":
            let currentClip = NSPasteboard.general.string(forType: .string) ?? ""
            let expanded = core.expandSnippet(content: item.payload, clipboard: currentClip)
            let target = previousApp
            onRequestDismiss?()
            clipboardMonitor.copyAndPaste(expanded, into: target)

        case "quicklink":
            if item.payload.contains("{query}") {
                // Pre-fill keyword so user can immediately type the search query.
                query = "\(item.badge) "
                mode = .all
            } else if let url = URL(string: item.payload),
                      let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(url)
                onRequestDismiss?()
            } else {
                showToast("Blocked non-HTTP(S) URL")
            }

        case "command":
            switch item.payload {
            case "cmd:screenshot-area":
                onRequestDismiss?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    self?.screenshotManager.captureArea()
                }
            case "cmd:screenshot-full":
                onRequestDismiss?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    self?.screenshotManager.captureFullscreen()
                }
            case "cmd:screenshot-window":
                onRequestDismiss?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    self?.screenshotManager.captureWindow()
                }
            case "cmd:screenshot-ocr":
                onRequestDismiss?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    self?.screenshotManager.captureTextOCR()
                }
            case "cmd:screen-record":
                onRequestDismiss?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    self?.screenshotManager.recordScreen()
                }
            case "cmd:screenshot-annotate-clip":
                onRequestDismiss?()
                screenshotManager.annotateClipboardImage()
            case "cmd:convert-media":
                openMediaConverter()
            case "mode:sysmon":
                openSystemMonitor()
            case "mode:clipboard":
                query = ""
                mode = .clipboard
            default:
                break
            }

        case "window":
            let target = previousApp
            onRequestDismiss?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                guard let self else { return }
                let ok = self.windowManager.execute(actionID: item.payload, targetApp: target)
                if !ok && !WindowManager.isAccessibilityTrusted {
                    Task { @MainActor in
                        self.showToast("Enable Accessibility for Mycast in System Settings")
                    }
                }
            }

        default:
            break
        }
    }

    func copySelectedPayload() {
        if let calc = calc, selectedItem == nil {
            copyCalcResult(calc)
            return
        }
        guard let item = selectedItem else { return }
        if item.isClipboardImage {
            clipboardMonitor.writeImageToPasteboard(filePath: item.payload, suppressRecord: false)
            showToast("Copied image")
            return
        }
        let text: String
        if item.kind == "snippet" {
            let clip = NSPasteboard.general.string(forType: .string) ?? ""
            text = core.expandSnippet(content: item.payload, clipboard: clip)
        } else {
            text = item.payload
        }
        clipboardMonitor.writeToPasteboard(text, suppressRecord: false)
        showToast("Copied to clipboard")
    }

    func togglePinSelectedClipboard() {
        guard let item = selectedItem, item.kind == "clipboard", let id = item.clipboardID else { return }
        core.toggleClipboardPin(id: id)
        performSearch()
    }

    func deleteSelectedClipboard() {
        guard let item = selectedItem, item.kind == "clipboard", let id = item.clipboardID else { return }
        if item.isClipboardImage {
            try? FileManager.default.removeItem(atPath: item.payload)
        }
        core.deleteClipboard(id: id)
        performSearch()
        refreshMeta()
        focusSearchNonce &+= 1
    }

    func previewImage(for path: String) -> NSImage? {
        let key = path as NSString
        if let cached = previewCache.object(forKey: key) {
            return cached
        }
        guard let img = Self.downsampledImage(at: path, maxPixelSize: 800) else { return nil }
        previewCache.setObject(img, forKey: key)
        return img
    }

    func icon(for item: SearchResultItem) -> NSImage {
        if item.isClipboardImage {
            let key = "thumb:\(item.payload)" as NSString
            if let cached = iconCache.object(forKey: key) {
                return cached
            }
            if let img = Self.downsampledImage(at: item.payload, maxPixelSize: 48) {
                iconCache.setObject(img, forKey: key)
                return img
            }
            return NSImage(systemSymbolName: "photo", accessibilityDescription: "Image") ?? NSImage()
        }
        if item.kind == "app" || item.kind == "file" {
            return icon(forPath: item.payload)
        }
        let symbol: String
        switch item.kind {
        case "command":
            switch item.payload {
            case "cmd:screenshot-area", "cmd:screenshot-full", "cmd:screenshot-window", "cmd:screenshot-annotate-clip": symbol = "camera.viewfinder"
            case "cmd:screenshot-ocr": symbol = "text.viewfinder"
            case "cmd:screen-record": symbol = "record.circle"
            case "cmd:convert-media": symbol = "film.stack"
            case "mode:sysmon": symbol = "cpu"
            case "mode:clipboard": symbol = "doc.on.clipboard"
            default: symbol = "terminal"
            }
        case "clipboard": symbol = item.pinned ? "pin.fill" : "doc.on.clipboard"
        case "snippet": symbol = "text.badge.plus"
        case "quicklink": symbol = "link.circle.fill"
        case "window": symbol = "macwindow.split.2x1"
        default: symbol = "sparkles"
        }
        return NSImage(systemSymbolName: symbol, accessibilityDescription: item.kind)
            ?? NSImage()
    }

    func saveSnippet(id: Int64 = 0, name: String, keyword: String, content: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let k = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, !k.isEmpty, !content.isEmpty else { return }
        core.upsertSnippet(id: id, name: n, keyword: k, content: content)
        refreshMeta()
        performSearch()
    }

    func removeSnippet(id: Int64) {
        core.deleteSnippet(id: id)
        refreshMeta()
        performSearch()
    }

    func saveQuicklink(id: Int64 = 0, name: String, keyword: String, urlTemplate: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let k = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let u = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, !k.isEmpty, !u.isEmpty else { return }
        core.upsertQuicklink(id: id, name: n, keyword: k, urlTemplate: u)
        refreshMeta()
        performSearch()
    }

    func removeQuicklink(id: Int64) {
        core.deleteQuicklink(id: id)
        refreshMeta()
        performSearch()
    }

    func updateMainHotkey(_ raw: String) {
        RaycastImporter.savedGlobalHotkey = raw
        preferredMainHotkey = raw
        onHotkeysChanged?()
    }

    func setShowInMenuBar(_ visible: Bool) {
        showInMenuBar = visible
        UserDefaults.standard.set(visible, forKey: "mycast.showInMenuBar")
        onMenuBarVisibilityChanged?(visible)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLogin = enabled
        UserDefaults.standard.set(enabled, forKey: "mycast.launchAtLogin")
        LoginItemManager.setEnabled(enabled)
    }

    func setGlassStyle(_ style: LauncherGlassStyle) {
        glassStyle = style
        UserDefaults.standard.set(style.rawValue, forKey: "mycast.glassStyle")
        onGlassStyleChanged?(glassStyle, appearanceMode)
    }

    func setAppearanceMode(_ mode: LauncherAppearanceMode) {
        appearanceMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "mycast.appearanceMode")
        onGlassStyleChanged?(glassStyle, appearanceMode)
    }

    func saveCommandBinding(targetId: String, label: String, alias: String, hotkey: String) {
        core.upsertCommandBinding(targetId: targetId, label: label, alias: alias, hotkey: hotkey)
        refreshMeta()
        performSearch()
        onHotkeysChanged?()
    }

    func removeCommandBinding(targetId: String) {
        core.deleteCommandBinding(targetId: targetId)
        refreshMeta()
        performSearch()
        onHotkeysChanged?()
    }

    func syncFromRaycastPlist() {
        let rc = RaycastImporter.bootstrapFromRaycastIfNeeded(force: true)
        preferredMainHotkey = RaycastImporter.savedGlobalHotkey
        onHotkeysChanged?()
        let hkLabel = rc.globalHotkey.map(HotkeySpec.display) ?? "default"
        showToast("Synced Raycast hotkey (\(hkLabel))")
    }

    func importRayconfigInteractive() {
        let panel = NSOpenPanel()
        panel.title = "Import Raycast Settings (.rayconfig)"
        panel.message = "In Raycast, run 'Export Settings & Data' (leave password blank) and select the .rayconfig file."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.data, .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let summary = RaycastImporter.importRayconfig(from: url, core: core)
        if let err = summary.errorMessage {
            showToast(err)
            return
        }
        preferredMainHotkey = RaycastImporter.savedGlobalHotkey
        refreshMeta()
        performSearch()
        onHotkeysChanged?()
        showToast("Imported \(summary.quicklinksImported) links, \(summary.snippetsImported) snippets, \(summary.bindingsImported) hotkeys/aliases")
    }

    func clearClipboardHistory(keepPinned: Bool) {
        core.clearClipboard(keepPinned: keepPinned)
        refreshMeta()
        performSearch()
        showToast(keepPinned ? "Cleared unpinned history" : "Cleared all clipboard history")
    }

    func reindexFiles() {
        core.startIndexing()
        refreshMeta()
        startStatsPollingIfIndexing()
        showToast("Re-indexing apps & files in Rust…")
    }

    // MARK: - Contextual ⌘K Actions Menu

    var actionsTargetTitle: String {
        if let child = selectedBrowsingItem {
            return child.name
        }
        if let item = selectedItem {
            return item.title
        }
        return "Mycast"
    }

    var contextActions: [ContextAction] {
        if let child = selectedBrowsingItem {
            return ContextActionsHelper.actions(forBrowsingChild: child)
        }
        if let item = selectedItem {
            return ContextActionsHelper.actions(for: item)
        }
        return [
            ContextAction(id: "settings", title: "Open Settings…", icon: "gearshape", shortcut: "⌘,", kind: .openSettings(.general))
        ]
    }

    var filteredContextActions: [ContextAction] {
        let q = actionFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let all = contextActions
        guard !q.isEmpty else { return all }
        return all.filter { $0.title.lowercased().contains(q) }
    }

    func toggleActionsMenu() {
        if showActionsMenu {
            closeActionsMenu()
        } else {
            openActionsMenu()
        }
    }

    func openActionsMenu() {
        actionFilter = ""
        selectedActionIndex = 0
        renamingURL = nil
        renameDraft = ""
        uninstallPreview = nil
        showActionsMenu = true
    }

    func closeActionsMenu() {
        showActionsMenu = false
        actionFilter = ""
        selectedActionIndex = 0
        renamingURL = nil
        renameDraft = ""
        uninstallPreview = nil
    }

    func moveActionSelection(delta: Int) {
        let count = filteredContextActions.count
        guard count > 0 else { return }
        selectedActionIndex = (selectedActionIndex + delta + count) % count
    }

    func executeSelectedAction() {
        let list = filteredContextActions
        guard selectedActionIndex >= 0 && selectedActionIndex < list.count else { return }
        executeContextAction(list[selectedActionIndex])
    }

    func executeContextAction(_ action: ContextAction) {
        switch action.kind {
        case .openApp(let path):
            closeActionsMenu()
            let url = URL(fileURLWithPath: path)
            if let running = ContextActionsHelper.runningApp(path: path) {
                running.activate()
            } else {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
            onRequestDismiss?()

        case .quitApp(let path):
            closeActionsMenu()
            if let running = ContextActionsHelper.runningApp(path: path) {
                let name = running.localizedName ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                running.terminate()
                showToast("Quit \(name)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    self?.refreshRunningAppsOnly()
                }
            }

        case .forceQuitApp(let path):
            closeActionsMenu()
            if let running = ContextActionsHelper.runningApp(path: path) {
                let name = running.localizedName ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                running.forceTerminate()
                showToast("Force quit \(name)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.refreshRunningAppsOnly()
                }
            }

        case .hideApp(let path):
            closeActionsMenu()
            if let running = ContextActionsHelper.runningApp(path: path) {
                running.hide()
                showToast("Hidden \(running.localizedName ?? "App")")
            }

        case .uninstallApp(let path):
            let appURL = URL(fileURLWithPath: path)
            let appName = appURL.deletingPathExtension().lastPathComponent
            uninstallPreview = UninstallPreview(
                appURL: appURL,
                appName: appName,
                relatedURLs: [],
                totalSizeText: "Calculating…"
            )
            Task.detached(priority: .userInitiated) { [weak self] in
                let full = ContextActionsHelper.buildUninstallPreview(appPath: path)
                await MainActor.run { [weak self] in
                    guard let self, self.uninstallPreview?.appURL == full.appURL else { return }
                    self.uninstallPreview = full
                }
            }

        case .browseFolder(let path):
            closeActionsMenu()
            enterFolder(path)

        case .openFile(let path):
            closeActionsMenu()
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            onRequestDismiss?()

        case .revealInFinder(let path):
            closeActionsMenu()
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            onRequestDismiss?()

        case .openInGhostty(let dirPath):
            closeActionsMenu()
            ContextActionsHelper.openDirectoryInGhostty(dirPath)
            onRequestDismiss?()

        case .renamePath(let path):
            let url = URL(fileURLWithPath: path)
            renamingURL = url
            renameDraft = url.lastPathComponent

        case .copyFile(let path):
            closeActionsMenu()
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([URL(fileURLWithPath: path) as NSURL])
            showToast("Copied file")

        case .copyPath(let path):
            closeActionsMenu()
            clipboardMonitor.writeToPasteboard(path, suppressRecord: false)
            showToast("Copied path")

        case .trashPath(let path):
            closeActionsMenu()
            trashItem(atPath: path)

        case .pastePrimary:
            closeActionsMenu()
            activatePrimary(revealInFinder: false)

        case .copyPrimary:
            closeActionsMenu()
            copySelectedPayload()

        case .togglePinClipboard:
            closeActionsMenu()
            togglePinSelectedClipboard()

        case .annotateClipboardImage(let path):
            closeActionsMenu()
            onRequestDismiss?()
            if let img = NSImage(contentsOfFile: path) {
                screenshotManager.openEditor(with: img)
            }

        case .deleteClipboard:
            closeActionsMenu()
            deleteSelectedClipboard()

        case .openSettings(let section):
            closeActionsMenu()
            onRequestOpenSettings?(section)
        }
    }

    func commitRename() {
        guard let oldURL = renamingURL else { return }
        let newName = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, !newName.contains("/") else {
            showToast("Invalid name")
            return
        }
        let newURL = oldURL.deletingLastPathComponent().appendingPathComponent(newName)
        if newURL.path == oldURL.path {
            closeActionsMenu()
            return
        }
        do {
            try FileManager.default.moveItem(at: oldURL, to: newURL)
            closeActionsMenu()
            showToast("Renamed to \(newName)")
            if let curDir = browsingFolderPath {
                enterFolder(curDir, preselectChildName: newName, pushCurrent: false)
            } else {
                core.startIndexing()
                performSearch()
            }
        } catch {
            showToast("Rename failed: \(error.localizedDescription)")
        }
    }

    func confirmUninstall() {
        guard let preview = uninstallPreview else { return }
        let path = preview.appURL.path
        if let running = ContextActionsHelper.runningApp(path: path) {
            running.terminate()
        }
        let urls = [preview.appURL] + preview.relatedURLs
        let appName = preview.appName
        closeActionsMenu()

        NSWorkspace.shared.recycle(urls) { [weak self] _, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let error {
                    self.showToast("Uninstall failed: \(error.localizedDescription)")
                } else {
                    self.core.refreshApps()
                    self.refreshRunningAppsOnly()
                    self.showToast("Moved \(appName) to Trash")
                }
            }
        }
    }

    func trashItem(atPath path: String) {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            showToast("Moved \(name) to Trash")
            if let curDir = browsingFolderPath {
                enterFolder(curDir, pushCurrent: false)
            } else {
                core.startIndexing()
                performSearch()
            }
        } catch {
            showToast("Trash failed: \(error.localizedDescription)")
        }
    }

    func triggerContextActionByShortcut(_ shortcut: String) -> Bool {
        guard let match = contextActions.first(where: { $0.shortcut == shortcut }) else {
            return false
        }
        executeContextAction(match)
        return true
    }

    func openSelectedInGhostty() {
        if let child = selectedBrowsingItem {
            let dir = child.isDirectory ? child.url.path : child.url.deletingLastPathComponent().path
            ContextActionsHelper.openDirectoryInGhostty(dir)
            onRequestDismiss?()
            return
        }
        if let item = selectedItem, item.kind == "file" {
            let dir = item.isFolder ? item.payload : URL(fileURLWithPath: item.payload).deletingLastPathComponent().path
            ContextActionsHelper.openDirectoryInGhostty(dir)
            onRequestDismiss?()
        }
    }

    func startRenameSelected() {
        let targetPath: String? = {
            if let child = selectedBrowsingItem { return child.url.path }
            if let item = selectedItem, item.kind == "file" { return item.payload }
            return nil
        }()
        guard let path = targetPath else { return }
        openActionsMenu()
        let url = URL(fileURLWithPath: path)
        renamingURL = url
        renameDraft = url.lastPathComponent
    }

    private func refreshRunningAppsOnly() {
        let runningPaths = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .compactMap { $0.bundleURL?.path }
        core.setRunningApps(runningPaths)
        performSearch()
    }

    func showToast(_ msg: String) {
        toastMessage = msg
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }

    /// Only polls while background indexing is active; stops immediately once done (0 idle wakeups).
    private func startStatsPollingIfIndexing() {
        statsTimer?.invalidate()
        guard core.stats().indexing else { return }
        statsTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let s = self.core.stats()
                self.stats = s
                if !s.indexing {
                    self.statsTimer?.invalidate()
                    self.statsTimer = nil
                    self.performSearch()
                }
            }
        }
    }

    private static func downsampledImage(at path: String, maxPixelSize: CGFloat) -> NSImage? {
        let url = URL(fileURLWithPath: path)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private static func currentResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }
}
