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
    @Published var showManager: Bool = false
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
    @Published var showSystemMonitor: Bool = false
    @Published var showMediaConverter: Bool = false
    @Published var systemMonitorTab: SystemMonitorTab = .overview
    @Published var systemMonitorFilter: String = ""

    let core: CoreBridge
    let windowManager: WindowManager
    let clipboardMonitor: ClipboardMonitor
    let snippetExpander: SnippetExpander
    let dictationManager: DictationManager
    let screenshotManager: ScreenshotManager
    let systemMonitor = SystemMonitor()
    let mediaConverter = MediaConverter()

    weak var previousApp: NSRunningApplication?
    var onRequestDismiss: (() -> Void)?
    var onRequestOpenSettings: ((SettingsSection) -> Void)?
    var onHotkeysChanged: (() -> Void)?
    var onMenuBarVisibilityChanged: ((Bool) -> Void)?

    private let iconCache = NSCache<NSString, NSImage>()
    private let previewCache = NSCache<NSString, NSImage>()
    private var statsTimer: Timer?
    private var toastTask: Task<Void, Never>?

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
        if browsingFolderPath != nil {
            if let child = selectedBrowsingItem {
                browsingPreview = FolderBrowser.preview(for: child)
            } else {
                browsingPreview = nil
            }
            previewFolderChildren = []
            return
        }

        if let sel = selectedItem, sel.isFolder {
            previewFolderChildren = FolderBrowser.listContents(of: sel.payload, limit: 150)
        } else {
            previewFolderChildren = []
        }
    }

    func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        let img = NSWorkspace.shared.icon(forFile: path)
        img.size = NSSize(width: 22, height: 22)
        iconCache.setObject(img, forKey: key)
        return img
    }

    func resetOnDismiss() {
        systemMonitor.stop()
        showSystemMonitor = false
        showMediaConverter = false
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
        showManager = false
    }

    func openMediaConverter() {
        showSystemMonitor = false
        showMediaConverter = true
    }

    func closeMediaConverter() {
        showMediaConverter = false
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
            let key = item.payload as NSString
            if let cached = iconCache.object(forKey: key) {
                return cached
            }
            let img = NSWorkspace.shared.icon(forFile: item.payload)
            img.size = NSSize(width: 28, height: 28)
            iconCache.setObject(img, forKey: key)
            return img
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
        showToast("Synced Raycast plist (\(hkLabel), \(rc.windowPositions.count) display positions)")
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
