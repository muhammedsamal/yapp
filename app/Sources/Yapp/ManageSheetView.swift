import AppKit
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    // Core
    case general = "General"
    case shortcuts = "Shortcuts"
    case advanced = "Advanced"
    case about = "About"
    // Modules
    case applications = "Applications"
    case calendar = "Calendar"
    case calculator = "Calculator"
    case clipboard = "Clipboard History"
    case dictation = "MyVoice"
    case screenshots = "Screenshots"
    case fileSearch = "File Search"
    case quicklinks = "Quicklinks"
    case snippets = "Snippets"
    case windowManagement = "Window Management"

    var id: String { rawValue }

    var isCore: Bool {
        switch self {
        case .general, .shortcuts, .advanced, .about: return true
        default: return false
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape.fill"
        case .shortcuts: return "command"
        case .advanced: return "wrench.and.screwdriver.fill"
        case .about: return "sparkle"
        case .applications: return "square.grid.2x2.fill"
        case .calendar: return "calendar"
        case .calculator: return "plus.forwardslash.minus"
        case .clipboard: return "list.clipboard.fill"
        case .dictation: return "mic.fill"
        case .screenshots: return "camera.viewfinder"
        case .fileSearch: return "folder.fill"
        case .quicklinks: return "link"
        case .snippets: return "text.quote"
        case .windowManagement: return "macwindow.split.2x1"
        }
    }

    var iconColor: Color {
        switch self {
        case .general, .shortcuts, .advanced, .about: return Color.white.opacity(0.14)
        case .applications: return Color(red: 0.25, green: 0.45, blue: 0.95)
        case .calendar: return Color(red: 0.94, green: 0.28, blue: 0.26)
        case .calculator: return Color(red: 0.42, green: 0.44, blue: 0.48)
        case .clipboard: return Color(red: 0.68, green: 0.42, blue: 0.20)
        case .dictation: return Color(red: 0.88, green: 0.28, blue: 0.30)
        case .screenshots: return Color(red: 0.92, green: 0.28, blue: 0.52)
        case .fileSearch: return Color(red: 0.22, green: 0.56, blue: 0.96)
        case .quicklinks: return Color(red: 0.16, green: 0.68, blue: 0.72)
        case .snippets: return Color(red: 0.62, green: 0.34, blue: 0.88)
        case .windowManagement: return Color(red: 0.20, green: 0.68, blue: 0.46)
        }
    }

    var subtitle: String {
        switch self {
        case .general: return "Configure global hotkey, Raycast import, and system permissions."
        case .shortcuts: return "Bind global hotkeys and search aliases to apps and commands."
        case .advanced: return "Manage Rust indexer, storage database, and maintenance tools."
        case .about: return "Native macOS launcher powered by a zero-dependency Rust core."
        case .applications: return "Running apps and /Applications are prioritized for instant switching."
        case .calendar: return "Show your next upcoming Apple Calendar event at the top of the launcher."
        case .calculator: return "Instant math, percentages, hex/binary, and unit conversions."
        case .clipboard: return "Search for text, links, and code you copied earlier and paste it again."
        case .dictation: return "Voice-to-text with TinyASR, Google Gemini, or Whisper, triggered by Right ⌘ tap."
        case .screenshots: return "Capture, annotate, copy, and save screenshots natively."
        case .fileSearch: return "Parallel Rust background indexer for sub-millisecond file lookup."
        case .quicklinks: return "Jump straight into web searches using short keywords."
        case .snippets: return "Expand short keywords into dynamic text anywhere on macOS."
        case .windowManagement: return "Snap, tile, center, and restore windows via Accessibility API."
        }
    }
}

/// Standalone Raycast-style Settings window (`NSWindow`).
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    func show(viewModel: LauncherViewModel, initialSection: SettingsSection = .general) {
        viewModel.refreshMeta()
        if let win = window {
            win.contentView = NSHostingView(rootView: SettingsRootView(vm: viewModel, initialSection: initialSection))
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let root = SettingsRootView(vm: viewModel, initialSection: initialSection)
        let hosting = NSHostingView(rootView: root)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 720, height: 520)
        win.backgroundColor = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1.0)
        win.appearance = NSAppearance(named: .darkAqua)
        win.contentView = hosting
        win.center()

        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct SettingsRootView: View {
    @ObservedObject var vm: LauncherViewModel
    @State private var selection: SettingsSection
    @State private var history: [SettingsSection]
    @State private var historyIndex: Int = 0
    @State private var searchText: String = ""

    // Forms
    @State private var snipName = ""
    @State private var snipKeyword = ""
    @State private var snipContent = ""
    @State private var qlName = ""
    @State private var qlKeyword = ""
    @State private var qlURL = ""
    @State private var selectedTarget = "win:left-half"
    @State private var bindAlias = ""
    @State private var bindHotkey = ""

    init(vm: LauncherViewModel, initialSection: SettingsSection = .general) {
        self.vm = vm
        _selection = State(initialValue: initialSection)
        _history = State(initialValue: [initialSection])
    }

    private let quickTargets: [(id: String, label: String)] = [
        ("cmd:screenshot-full", "Capture Fullscreen"),
        ("cmd:screenshot-area", "Capture Area"),
        ("cmd:screenshot-window", "Capture Window"),
        ("cmd:screenshot-ocr", "Capture Text (OCR)"),
        ("cmd:screen-record", "Record Screen"),
        ("cmd:screenshot-annotate-clip", "Annotate Clipboard Image"),
        ("cmd:convert-media", "Convert Media"),
        ("mode:sysmon", "System Monitor"),
        ("mode:clipboard", "Clipboard History"),
        ("mode:snippets", "Snippets"),
        ("mode:files", "File Search"),
        ("win:left-half", "Window · Left Half"),
        ("win:right-half", "Window · Right Half"),
        ("win:top-half", "Window · Top Half"),
        ("win:bottom-half", "Window · Bottom Half"),
        ("win:maximize", "Window · Maximize"),
        ("win:almost-maximize", "Window · Almost Maximize"),
        ("win:center", "Window · Center"),
        ("win:top-left", "Window · Top Left Quarter"),
        ("win:top-right", "Window · Top Right Quarter"),
        ("win:bottom-left", "Window · Bottom Left Quarter"),
        ("win:bottom-right", "Window · Bottom Right Quarter"),
        ("win:first-third", "Window · First Third"),
        ("win:center-third", "Window · Center Third"),
        ("win:last-third", "Window · Last Third"),
        ("win:next-display", "Window · Next Display"),
        ("win:restore", "Window · Restore")
    ]

    private func navigate(to sec: SettingsSection) {
        guard sec != selection else { return }
        selection = sec
        if historyIndex < history.count - 1 {
            history = Array(history.prefix(historyIndex + 1))
        }
        history.append(sec)
        historyIndex = history.count - 1
    }

    private func goBack() {
        guard historyIndex > 0 else { return }
        historyIndex -= 1
        selection = history[historyIndex]
    }

    private func goForward() {
        guard historyIndex < history.count - 1 else { return }
        historyIndex += 1
        selection = history[historyIndex]
    }

    private func filtered(_ items: [SettingsSection]) -> [SettingsSection] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter { $0.rawValue.lowercased().contains(q) }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 0.75)
            detailPane
        }
        .background(Color(red: 0.075, green: 0.075, blue: 0.082))
        .preferredColorScheme(.dark)
        .onAppear { vm.refreshMeta() }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            // Room for macOS traffic lights
            Spacer().frame(height: 36)

            // Search bar
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                TextField("Search settings...", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(Color.white.opacity(0.08), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.1), lineWidth: 0.6))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    // Header badge (Local-only / Zero Telemetry)
                    HStack(spacing: 10) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 32, height: 32)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Yapp Local")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("Rust Core · No Telemetry")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .padding(.bottom, 6)

                    let coreItems = filtered(SettingsSection.allCases.filter(\.isCore))
                    ForEach(coreItems) { item in
                        SidebarItemRow(section: item, isSelected: selection == item) {
                            navigate(to: item)
                        }
                    }

                    let modItems = filtered(SettingsSection.allCases.filter { !$0.isCore })
                    if !coreItems.isEmpty && !modItems.isEmpty {
                        Rectangle()
                            .fill(Color.white.opacity(0.07))
                            .frame(height: 0.75)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    }

                    ForEach(modItems) { item in
                        SidebarItemRow(section: item, isSelected: selection == item) {
                            navigate(to: item)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 14)
            }
            .scrollIndicators(.hidden)
        }
        .frame(width: 228)
        .background(Color(red: 0.095, green: 0.095, blue: 0.105))
    }

    // MARK: - Detail Pane

    private var detailPane: some View {
        VStack(spacing: 0) {
            // Top bar with Raycast-style < > navigation capsule
            HStack {
                HStack(spacing: 2) {
                    Button(action: goBack) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 28, height: 26)
                            .foregroundStyle(historyIndex > 0 ? .primary : .tertiary)
                    }
                    .buttonStyle(.plain)
                    .disabled(historyIndex == 0)

                    Rectangle()
                        .fill(Color.white.opacity(0.1))
                        .frame(width: 0.75, height: 14)

                    Button(action: goForward) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 28, height: 26)
                            .foregroundStyle(historyIndex < history.count - 1 ? .primary : .tertiary)
                    }
                    .buttonStyle(.plain)
                    .disabled(historyIndex >= history.count - 1)
                }
                .background(Color.white.opacity(0.07), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.1), lineWidth: 0.6))

                Spacer()

                if let toast = vm.toastMessage {
                    Text(toast)
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.1), in: Capsule())
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 6)

            ScrollView {
                VStack(spacing: 16) {
                    heroHeader(for: selection)
                    sectionBody(for: selection)
                }
                .padding(.horizontal, 28)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func heroHeader(for sec: SettingsSection) -> some View {
        VStack(spacing: 10) {
            if sec == .about {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 64, height: 64)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [sec.iconColor.opacity(0.95), sec.iconColor.opacity(0.65)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 54, height: 54)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.white.opacity(0.18), lineWidth: 0.75)
                        )
                    Image(systemName: sec.icon)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }

            Text(sec.rawValue)
                .font(.system(size: 21, weight: .bold))

            Text(sec.subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
        }
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func sectionBody(for sec: SettingsSection) -> some View {
        switch sec {
        case .general: generalBody
        case .shortcuts: shortcutsBody
        case .advanced: advancedBody
        case .about: aboutBody
        case .applications: applicationsBody
        case .calendar: CalendarSettingsBody(calendar: vm.calendarManager)
        case .calculator: calculatorBody
        case .clipboard: clipboardBody
        case .dictation: DictationSettingsBody(dictation: vm.dictationManager)
        case .screenshots: screenshotsBody
        case .fileSearch: fileSearchBody
        case .quicklinks: quicklinksBody
        case .snippets: snippetsBody
        case .windowManagement: windowManagementBody
        }
    }

    // MARK: - Section Bodies

    private var generalBody: some View {
        VStack(spacing: 14) {
            SettingsCard {
                SettingsRow(title: "Yapp Hotkey", subtitle: "Primary global shortcut to toggle the launcher") {
                    HStack(spacing: 6) {
                        DarkPillButton("⌘ Space", active: vm.preferredMainHotkey == "Command-49") {
                            vm.updateMainHotkey("Command-49")
                        }
                        DarkPillButton("⌥ Space", active: vm.preferredMainHotkey == "Option-49") {
                            vm.updateMainHotkey("Option-49")
                        }
                        DarkPillButton("⌃ Space", active: vm.preferredMainHotkey == "Control-49") {
                            vm.updateMainHotkey("Control-49")
                        }
                    }
                }
                if vm.mainHotkeyConflict {
                    SettingsDivider()
                    SettingsRow(
                        title: "Hotkey Conflict",
                        subtitle: "\(HotkeySpec.display(vm.preferredMainHotkey)) is currently held by Raycast or Spotlight (active fallback: \(HotkeySpec.display(vm.activeMainHotkey)))"
                    ) {
                        DarkPillButton("Reclaim") {
                            vm.updateMainHotkey(vm.preferredMainHotkey)
                        }
                    }
                }
            }

            SettingsCard {
                SettingsRow(
                    title: "Import Raycast Configuration",
                    subtitle: "Import snippets, quicklinks, aliases, and hotkeys from an unencrypted .rayconfig export"
                ) {
                    DarkPillButton("Import .rayconfig…") {
                        vm.importRayconfigInteractive()
                    }
                }
                SettingsDivider()
                SettingsRow(
                    title: "Sync Raycast Global Hotkey",
                    subtitle: "Import the global launcher hotkey from com.raycast.macos preferences"
                ) {
                    DarkPillButton("Sync Plist") {
                        vm.syncFromRaycastPlist()
                    }
                }
            }

            SettingsCard {
                SettingsRow(title: "Liquid Glass Style", subtitle: "Clear delivers maximum transparency & specular glow; Frosted uses native Tahoe blur") {
                    HStack(spacing: 6) {
                        ForEach(LauncherGlassStyle.allCases) { style in
                            DarkPillButton(style.rawValue, active: vm.glassStyle == style) {
                                vm.setGlassStyle(style)
                            }
                        }
                    }
                }
                SettingsDivider()
                SettingsRow(title: "Panel Appearance", subtitle: "Follow macOS Auto or lock the glass panel to Dark / Light") {
                    HStack(spacing: 6) {
                        ForEach(LauncherAppearanceMode.allCases) { mode in
                            DarkPillButton(mode.rawValue, active: vm.appearanceMode == mode) {
                                vm.setAppearanceMode(mode)
                            }
                        }
                    }
                }
            }

            SettingsCard {
                SettingsRow(title: "Launch at Login", subtitle: "Automatically start Yapp in the background when you sign in to macOS") {
                    Toggle("", isOn: Binding(
                        get: { vm.launchAtLogin },
                        set: { vm.setLaunchAtLogin($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(title: "Show in Menu Bar", subtitle: "Display the Yapp icon in the macOS menu bar") {
                    Toggle("", isOn: Binding(
                        get: { vm.showInMenuBar },
                        set: { vm.setShowInMenuBar($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(
                    title: "Accessibility Permission",
                    subtitle: vm.accessibilityTrusted
                        ? "Granted — Window Management and global snippet text expansion are active"
                        : "Required for window snapping and live snippet expansion"
                ) {
                    if vm.accessibilityTrusted {
                        Text("Granted")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.green)
                    } else {
                        DarkPillButton("Grant Access") {
                            WindowManager.promptAccessibilityPermission()
                        }
                    }
                }
            }
        }
    }

    private var shortcutsBody: some View {
        VStack(spacing: 14) {
            SettingsCard {
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Picker("", selection: $selectedTarget) {
                            ForEach(quickTargets, id: \.id) { item in
                                Text(item.label).tag(item.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 190)

                        TextField("Alias (e.g. lh)", text: $bindAlias)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 100)

                        TextField("Hotkey (e.g. Option-49)", text: $bindHotkey)
                            .textFieldStyle(.roundedBorder)

                        DarkPillButton("Add") {
                            let label = quickTargets.first(where: { $0.id == selectedTarget })?.label ?? selectedTarget
                            vm.saveCommandBinding(
                                targetId: selectedTarget,
                                label: label,
                                alias: bindAlias,
                                hotkey: bindHotkey
                            )
                            bindAlias = ""
                            bindHotkey = ""
                        }
                    }
                }
                .padding(14)
            }

            SettingsCard {
                if vm.commandBindings.isEmpty {
                    Text("No custom shortcuts yet.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(20)
                } else {
                    ForEach(Array(vm.commandBindings.enumerated()), id: \.element.id) { idx, b in
                        if idx > 0 { SettingsDivider() }
                        HStack(spacing: 10) {
                            bindingIcon(for: b.targetId)

                            Text(b.label.isEmpty ? b.targetId : b.label)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.95))
                                .lineLimit(1)

                            Spacer(minLength: 12)

                            HStack(spacing: 8) {
                                if !b.alias.isEmpty {
                                    Text(b.alias)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                                }
                                if !b.hotkey.isEmpty {
                                    Text(HotkeySpec.display(b.hotkey))
                                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 6))
                                }
                                Button {
                                    vm.removeCommandBinding(targetId: b.targetId)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func bindingIcon(for targetId: String) -> some View {
        if targetId.hasPrefix("app:") {
            let path = String(targetId.dropFirst(4))
            Image(nsImage: vm.icon(forPath: path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 22, height: 22)
        } else {
            let (symbol, color): (String, Color) = {
                if targetId == "mode:clipboard" { return ("list.clipboard.fill", SettingsSection.clipboard.iconColor) }
                if targetId == "mode:sysmon" { return ("cpu", Color(red: 0.28, green: 0.56, blue: 0.90)) }
                if targetId == "mode:snippets" { return ("text.quote", SettingsSection.snippets.iconColor) }
                if targetId == "mode:files" { return ("folder.fill", SettingsSection.fileSearch.iconColor) }
                if targetId == "cmd:screenshot-ocr" { return ("text.viewfinder", SettingsSection.screenshots.iconColor) }
                if targetId == "cmd:screen-record" { return ("record.circle", Color(red: 0.90, green: 0.24, blue: 0.24)) }
                if targetId.hasPrefix("cmd:screenshot") { return ("camera.viewfinder", SettingsSection.screenshots.iconColor) }
                if targetId == "cmd:convert-media" { return ("film.stack", Color(red: 0.85, green: 0.42, blue: 0.22)) }
                if targetId.hasPrefix("win:") { return ("macwindow.split.2x1", SettingsSection.windowManagement.iconColor) }
                return ("command", Color.white.opacity(0.14))
            }()
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(color)
                    .frame(width: 22, height: 22)
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
            }
        }
    }

    private var clipboardBody: some View {
        VStack(spacing: 14) {
            SettingsCard {
                SettingsRow(title: "Clipboard History Hotkey", subtitle: "Open Clipboard History from anywhere") {
                    Text("⌥ Space")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                }
                SettingsDivider()
                SettingsRow(title: "Stored Entries", subtitle: "Deduplicated SQLite WAL history (max 500 unpinned + unlimited pinned)") {
                    Text("\(vm.stats.clipboardCount) items")
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            SettingsCard {
                SettingsRow(title: "Ignore Password Managers", subtitle: "Automatically skips concealed and transient pasteboard entries (1Password, Keychain)") {
                    Text("Enabled")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.green)
                }
                SettingsDivider()
                SettingsRow(title: "Clear Unpinned History", subtitle: "Remove all non-pinned clipboard entries from SQLite") {
                    DarkPillButton("Clear History") {
                        vm.clearClipboardHistory(keepPinned: true)
                    }
                }
            }
        }
    }

    private var snippetsBody: some View {
        VStack(spacing: 14) {
            SettingsCard {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("Name (e.g. Work Email)", text: $snipName)
                        TextField("Keyword (e.g. ;email)", text: $snipKeyword)
                            .frame(width: 140)
                    }
                    HStack(spacing: 8) {
                        TextField("Content — supports {date}, {time}, {datetime}, {clipboard}", text: $snipContent)
                        DarkPillButton("Add") {
                            vm.saveSnippet(name: snipName, keyword: snipKeyword, content: snipContent)
                            snipName = ""
                            snipKeyword = ""
                            snipContent = ""
                        }
                    }
                }
                .textFieldStyle(.roundedBorder)
                .padding(14)
            }

            SettingsCard {
                ForEach(Array(vm.snippets.enumerated()), id: \.element.id) { idx, s in
                    if idx > 0 { SettingsDivider() }
                    SettingsRow(title: s.name, subtitle: s.content) {
                        HStack(spacing: 8) {
                            Text(s.keyword)
                                .font(.system(size: 11.5, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
                            Button {
                                vm.removeSnippet(id: s.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var quicklinksBody: some View {
        VStack(spacing: 14) {
            SettingsCard {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("Name (e.g. Crates.io)", text: $qlName)
                        TextField("Keyword (e.g. cr)", text: $qlKeyword)
                            .frame(width: 120)
                    }
                    HStack(spacing: 8) {
                        TextField("URL template with {query}", text: $qlURL)
                        DarkPillButton("Add") {
                            vm.saveQuicklink(name: qlName, keyword: qlKeyword, urlTemplate: qlURL)
                            qlName = ""
                            qlKeyword = ""
                            qlURL = ""
                        }
                    }
                }
                .textFieldStyle(.roundedBorder)
                .padding(14)
            }

            SettingsCard {
                ForEach(Array(vm.quicklinks.enumerated()), id: \.element.id) { idx, q in
                    if idx > 0 { SettingsDivider() }
                    SettingsRow(title: q.name, subtitle: q.urlTemplate) {
                        HStack(spacing: 8) {
                            Text(q.keyword)
                                .font(.system(size: 11.5, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
                            Button {
                                vm.removeQuicklink(id: q.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var applicationsBody: some View {
        SettingsCard {
            SettingsRow(title: "Indexed Applications", subtitle: "Scans /Applications, ~/Applications, and /System/Applications") {
                Text("\(vm.stats.appCount) apps")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            SettingsDivider()
            SettingsRow(title: "Smart Switcher Priority", subtitle: "Currently running apps and /Applications rank ahead of system utilities") {
                Text("Enabled")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.green)
            }
            SettingsDivider()
            SettingsRow(title: "Refresh Applications", subtitle: "Re-scan installed .app bundles immediately") {
                DarkPillButton("Refresh") {
                    vm.core.refreshApps()
                    vm.refreshMeta()
                    vm.performSearch()
                    vm.showToast("Applications refreshed")
                }
            }
        }
    }

    private var screenshotsBody: some View {
        VStack(spacing: 14) {
            SettingsCard {
                SettingsRow(title: "Capture Fullscreen", subtitle: "Snap the entire screen immediately") {
                    Text("⇧⌘ 3")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                }
                SettingsDivider()
                SettingsRow(title: "Capture Area", subtitle: "Crosshair region selection") {
                    Text("⇧⌘ 4")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                }
                SettingsDivider()
                SettingsRow(title: "Capture Window", subtitle: "Click any window to capture cleanly") {
                    Text("⇧⌘ 5")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                }
                SettingsDivider()
                SettingsRow(title: "After Capture", subtitle: "Always copies to clipboard; choose whether to also save a file") {
                    HStack(spacing: 6) {
                        DarkPillButton("Copy Only", active: vm.screenshotManager.saveMode == .copyOnly) {
                            vm.screenshotManager.setSaveMode(.copyOnly)
                        }
                        DarkPillButton("Copy & Save", active: vm.screenshotManager.saveMode == .copyAndSave) {
                            vm.screenshotManager.setSaveMode(.copyAndSave)
                        }
                    }
                }
                SettingsDivider()
                SettingsRow(title: "Open Editor After Capture", subtitle: "Show the annotation toolbar (Pen, Shapes, Text, Blur, Steps) after snipping") {
                    Toggle("", isOn: Binding(
                        get: { vm.screenshotManager.openEditorAfterCapture },
                        set: { vm.screenshotManager.setOpenEditor($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            SettingsCard {
                SettingsRow(title: "Save Folder", subtitle: vm.screenshotManager.saveDirectory) {
                    DarkPillButton("Choose…") {
                        vm.screenshotManager.pickSaveDirectory()
                    }
                }
                SettingsDivider()
                SettingsRow(title: "File Format", subtitle: "Lossless PNG or compact JPG when saving") {
                    HStack(spacing: 6) {
                        DarkPillButton("PNG", active: vm.screenshotManager.imageFormat == "png") {
                            vm.screenshotManager.setImageFormat("png")
                        }
                        DarkPillButton("JPG", active: vm.screenshotManager.imageFormat == "jpg") {
                            vm.screenshotManager.setImageFormat("jpg")
                        }
                    }
                }
                SettingsDivider()
                SettingsRow(title: "Shutter Sound", subtitle: "Play macOS camera shutter sound on capture") {
                    Toggle("", isOn: Binding(
                        get: { vm.screenshotManager.playShutterSound },
                        set: { vm.screenshotManager.setPlayShutterSound($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            SettingsCard {
                SettingsRow(title: "Record Microphone Audio", subtitle: "Include default microphone audio during screen recordings") {
                    Toggle("", isOn: Binding(
                        get: { vm.screenshotManager.recordMicAudio },
                        set: { vm.screenshotManager.setRecordMicAudio($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(title: "Show Mouse Clicks", subtitle: "Highlight mouse clicks in recorded screen videos") {
                    Toggle("", isOn: Binding(
                        get: { vm.screenshotManager.recordShowClicks },
                        set: { vm.screenshotManager.setRecordShowClicks($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(title: "Quick Actions", subtitle: "Test capture, OCR, or screen recording") {
                    HStack(spacing: 6) {
                        DarkPillButton("Area") { vm.screenshotManager.captureArea() }
                        DarkPillButton("OCR") { vm.screenshotManager.captureTextOCR() }
                        DarkPillButton("Record") { vm.screenshotManager.recordScreen() }
                    }
                }
            }
        }
    }

    private var fileSearchBody: some View {
        SettingsCard {
            SettingsRow(title: "Indexed Files & Folders", subtitle: "Parallel Rust walker over /Applications, Desktop, Documents, Downloads, Projects, iCloud Drive") {
                Text("\(vm.stats.fileCount) items")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            SettingsDivider()
            SettingsRow(title: "Full Disk Access", subtitle: "Grant in macOS Privacy & Security to index all folders without repeated prompts") {
                DarkPillButton("Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            SettingsDivider()
            SettingsRow(title: "Quick Prefix", subtitle: "Type `f <query>` in the launcher to search files directly") {
                DarkPillButton("Re-index Now") {
                    vm.reindexFiles()
                }
            }
        }
    }

    private var calculatorBody: some View {
        SettingsCard {
            SettingsRow(title: "Arithmetic & Functions", subtitle: "(2 + 3) * 4, sqrt(144), pow(2, 10), 0xff + 1") {
                Text("Active").foregroundStyle(.green).font(.system(size: 12, weight: .semibold))
            }
            SettingsDivider()
            SettingsRow(title: "Percentages", subtitle: "15% of 240, 200 + 15%, 100 - 20%") {
                Text("Active").foregroundStyle(.green).font(.system(size: 12, weight: .semibold))
            }
            SettingsDivider()
            SettingsRow(title: "Unit Conversions", subtitle: "100 km to mi, 72 f to c, 500 mb to gb, 10 kg to lb") {
                Text("Active").foregroundStyle(.green).font(.system(size: 12, weight: .semibold))
            }
        }
    }

    private var windowManagementBody: some View {
        VStack(spacing: 14) {
            SettingsCard {
                SettingsRow(
                    title: "Accessibility Status",
                    subtitle: "Required for moving and resizing other application windows"
                ) {
                    if vm.accessibilityTrusted {
                        Text("Active").foregroundStyle(.green).font(.system(size: 12, weight: .semibold))
                    } else {
                        DarkPillButton("Grant Access") {
                            WindowManager.promptAccessibilityPermission()
                        }
                    }
                }
                SettingsDivider()
                SettingsRow(title: "Available Commands", subtitle: "18 layouts: Halves, Quarters, Thirds, Maximize, Almost Maximize, Center, Next Display, Restore") {
                    DarkPillButton("Bind Hotkeys") {
                        navigate(to: .shortcuts)
                    }
                }
            }
        }
    }

    private var advancedBody: some View {
        SettingsCard {
            SettingsRow(title: "Re-index Applications & Files", subtitle: "Runs a full parallel Rust background scan") {
                DarkPillButton("Re-index") { vm.reindexFiles() }
            }
            SettingsDivider()
            SettingsRow(title: "Clear All Clipboard History", subtitle: "Removes both pinned and unpinned entries") {
                DarkPillButton("Clear All") { vm.clearClipboardHistory(keepPinned: false) }
            }
        }
    }

    private var aboutBody: some View {
        SettingsCard {
            SettingsRow(title: "Version", subtitle: "Yapp 0.2.0 (SwiftUI + AppKit + Rust Static Core)") {
                Text("arm64")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            SettingsDivider()
            SettingsRow(title: "Memory Footprint", subtitle: "Live resident memory (RSS) including Rust index & SwiftUI shell") {
                Text(String(format: "%.1f MB", vm.residentMemoryMB))
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
            }
            SettingsDivider()
            SettingsRow(title: "Last Search Latency", subtitle: "Rust fuzzy matcher + frecency ranking time") {
                Text("\(vm.queryUs) µs")
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
            }
        }
    }
}

// MARK: - Raycast-Style Settings Components

private struct SidebarItemRow: View {
    let section: SettingsSection
    let isSelected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(section.iconColor)
                        .frame(width: 22, height: 22)
                    Image(systemName: section.icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                }

                Text(section.rawValue)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.88))
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                isSelected
                    ? Color.white.opacity(0.12)
                    : (hovered ? Color.white.opacity(0.055) : Color.clear),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.075), lineWidth: 0.75)
        )
    }
}

private struct SettingsRow<Trailing: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let trailing: Trailing

    init(title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(.primary.opacity(0.95))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }
}

private struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.06))
            .frame(height: 0.75)
            .padding(.horizontal, 14)
    }
}

private struct DarkPillButton: View {
    let title: String
    let active: Bool
    let action: () -> Void
    @State private var hovered = false

    init(_ title: String, active: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.active = active
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? .white : .primary.opacity(0.9))
                .padding(.horizontal, 11)
                .padding(.vertical, 5.5)
                .background(
                    active
                        ? Color.accentColor.opacity(0.45)
                        : Color.white.opacity(hovered ? 0.14 : 0.09),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color.white.opacity(active ? 0.3 : 0.12), lineWidth: 0.6)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct DictationSettingsBody: View {
    @ObservedObject var dictation: DictationManager
    @State private var apiKeyDraft: String = ""
    @State private var customVocabDraft: String = ""
    @State private var ruleFromDraft: String = ""
    @State private var ruleToDraft: String = ""

    private var engineSubtitle: String {
        switch dictation.provider {
        case .tinyasr: return "Offline and lightweight; audio stays on this Mac"
        case .gemini: return "Streams audio to Google; falls back to an installed offline engine if it fails"
        case .whisper: return "Offline whisper.cpp; audio stays on this Mac, uses more memory"
        }
    }

    private var languageSubtitle: String {
        switch dictation.provider {
        case .tinyasr: return "Pack: \(dictation.selectedLanguage.pack).tzf (~32 MB offline INT4 Zipformer)"
        case .gemini: return "Gemini uses English, or auto-detects for every other choice"
        case .whisper: return "Choose the spoken language or detect it automatically"
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            SettingsCard {
                SettingsRow(title: "Enable MyVoice (Right ⌘)", subtitle: "Tap Right Command once to record with live streaming text, tap again to copy & paste into the active input") {
                    Toggle("", isOn: Binding(
                        get: { dictation.enabled },
                        set: { dictation.setEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(title: "Default Speech Engine", subtitle: engineSubtitle) {
                    HStack(spacing: 6) {
                        ForEach(DictationProvider.allCases) { engine in
                            DarkPillButton(engine.displayName, active: dictation.provider == engine) {
                                dictation.setProvider(engine)
                            }
                        }
                    }
                }
                if dictation.provider == .gemini {
                    SettingsDivider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Gemini API Key (Keychain)")
                                    .font(.system(size: 13.5))
                                Text(dictation.hasGeminiAPIKey
                                    ? "Stored securely in macOS Keychain · active for real-time streaming"
                                    : "Paste your AI Studio key (Free tier or Google AI Ultra credits) — uses an installed offline engine until set")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary.opacity(0.78))
                            }
                            Spacer()
                            DarkPillButton("Get Key") {
                                if let url = URL(string: "https://aistudio.google.com/apikey") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        }
                        HStack(spacing: 8) {
                            SecureField(dictation.hasGeminiAPIKey ? "Saved in Keychain (paste new key to replace)" : "AIza…", text: $apiKeyDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12))
                                .onSubmit {
                                    if !apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        dictation.saveGeminiAPIKey(apiKeyDraft)
                                        apiKeyDraft = ""
                                    }
                                }
                            DarkPillButton("Save") {
                                dictation.saveGeminiAPIKey(apiKeyDraft)
                                apiKeyDraft = ""
                            }
                            DarkPillButton(dictation.isTestingGemini ? "Testing…" : "Test") {
                                dictation.testGeminiConnection(draftKey: apiKeyDraft)
                            }
                            if dictation.hasGeminiAPIKey {
                                DarkPillButton("Clear") {
                                    dictation.clearGeminiAPIKey()
                                    apiKeyDraft = ""
                                }
                            }
                        }
                        if let status = dictation.geminiTestStatus {
                            Text(status)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(dictation.geminiTestSuccess == true ? .green : (dictation.geminiTestSuccess == false ? .orange : .secondary))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)

                    SettingsDivider()
                    SettingsRow(
                        title: "Gemini Transcription Mode",
                        subtitle: "Smart removes filler words & formats punctuation; Verbatim transcribes word-for-word"
                    ) {
                        HStack(spacing: 6) {
                            DarkPillButton("Smart", active: dictation.geminiMode == .smart) {
                                dictation.setGeminiMode(.smart)
                            }
                            DarkPillButton("Verbatim", active: dictation.geminiMode == .verbatim) {
                                dictation.setGeminiMode(.verbatim)
                            }
                        }
                    }
                }
                SettingsDivider()
                SettingsRow(title: "Auto-paste after Copying", subtitle: "Paste transcribed text into the active app automatically (requires Accessibility)") {
                    Toggle("", isOn: Binding(
                        get: { dictation.autoPaste },
                        set: { dictation.setAutoPaste($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(title: "Sound Effects", subtitle: "Play subtle start/stop chimes when recording") {
                    Toggle("", isOn: Binding(
                        get: { dictation.soundEffects },
                        set: { dictation.setSoundEffects($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(
                    title: "Language",
                    subtitle: languageSubtitle
                ) {
                    Picker("", selection: Binding(
                        get: { dictation.provider == .tinyasr ? dictation.selectedLanguage.code : dictation.language },
                        set: { dictation.setLanguage($0) }
                    )) {
                        if dictation.provider != .tinyasr {
                            Text("Auto-detect").tag("auto")
                        }
                        ForEach(TinyASRLanguage.all) { lang in
                            Text(lang.name).tag(lang.code)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }
            }

            SettingsCard {
                SettingsRow(
                    title: "Software Engineering Vocabulary & Auto-Casing",
                    subtitle: "Guides the selected engine and auto-corrects ~200+ dev terms (TypeScript, SwiftUI, PostgreSQL, kubectl, SQLite, GraphQL)"
                ) {
                    Toggle("", isOn: Binding(
                        get: { dictation.devVocabulary },
                        set: { dictation.setDevVocabulary($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Custom Dictionary")
                                .font(.system(size: 13.5))
                            Text("Comma-separated project names, tools, and jargon to recognize accurately")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary.opacity(0.78))
                        }
                        Spacer()
                        DarkPillButton("Save") {
                            dictation.setCustomVocabulary(customVocabDraft)
                        }
                    }
                    TextField("e.g. Yapp, Ghostty, Remotion, Supabase, Drizzle", text: $customVocabDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .onSubmit {
                            dictation.setCustomVocabulary(customVocabDraft)
                        }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
            }

            SettingsCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Custom Word Replacements")
                        .font(.system(size: 13.5))
                    Text("Automatically replace misheard phrases after transcription (runs in <0.2ms on live & final text)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary.opacity(0.78))
                    HStack(spacing: 8) {
                        TextField("Misheard (e.g. anti gravity)", text: $ruleFromDraft)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        TextField("Replace with (e.g. Antigravity)", text: $ruleToDraft)
                        DarkPillButton("Add") {
                            dictation.addReplacementRule(from: ruleFromDraft, to: ruleToDraft)
                            ruleFromDraft = ""
                            ruleToDraft = ""
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                ForEach(dictation.customReplacements) { rule in
                    SettingsDivider()
                    SettingsRow(title: "\(rule.from)  →  \(rule.to)") {
                        Button {
                            dictation.removeReplacementRule(id: rule.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            SettingsCard {
                SettingsRow(
                    title: "Local Dictation Log (SQLite)",
                    subtitle: "~/Library/Application Support/Yapp/dictation_history.db · stores raw + final transcript, engine, latency & app"
                ) {
                    Toggle("", isOn: Binding(
                        get: { dictation.saveHistory },
                        set: { dictation.setSaveHistory($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(
                    title: "Archive Audio Clips (.wav)",
                    subtitle: "Also keep 16 kHz mono WAV recordings in Application Support/Yapp/recordings/ for future ASR training"
                ) {
                    Toggle("", isOn: Binding(
                        get: { dictation.saveAudioClips },
                        set: { dictation.setSaveAudioClips($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(
                    title: "Recorded Interactions",
                    subtitle: dictation.historyExportStatus ?? "\(dictation.historyCount) saved locally (never uploaded)"
                ) {
                    HStack(spacing: 6) {
                        DarkPillButton("Export JSONL") {
                            dictation.exportHistoryJSONL()
                        }
                        DarkPillButton("Reveal DB") {
                            dictation.revealHistoryInFinder()
                        }
                    }
                }
            }

            SettingsCard {
                SettingsRow(
                    title: "TinyASR",
                    subtitle: "Telegram TinyASR · In-Process Rust INT4 + Silero VAD (Apache 2.0)"
                ) {
                    if dictation.isDownloadingModel {
                        Text("\(Int(dictation.downloadProgress * 100))%")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    } else if dictation.modelLoaded {
                        Text("Loaded · Offline")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.green)
                    } else if dictation.isModelDownloaded && dictation.provider != .tinyasr {
                        Text("Ready")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.green)
                    } else if dictation.isModelDownloaded {
                        DarkPillButton("Load") {
                            Task { await dictation.preloadModelIfPresent() }
                        }
                    } else {
                        DarkPillButton("Download (~34 MB)") {
                            dictation.downloadSelectedModel()
                        }
                    }
                }
                if dictation.isDownloadingModel {
                    ProgressView(value: dictation.downloadProgress)
                        .progressViewStyle(.linear)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                }
                SettingsDivider()
                SettingsRow(
                    title: "TinyASR Model",
                    subtitle: dictation.downloadStatus ?? dictation.asrModelURL.path
                ) {
                    Text(dictation.isModelDownloaded ? "Downloaded" : "Not Installed")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(dictation.isModelDownloaded ? .green : .orange)
                }
                SettingsDivider()
                SettingsRow(
                    title: "Whisper",
                    subtitle: dictation.isWhisperInstalled
                        ? dictation.whisperModelPath
                        : "Run `brew install whisper-cpp`, then put ggml-large-v3-turbo.bin in ~/Library/Application Support/Yapp/models/"
                ) {
                    Text(dictation.whisperServerReady ? "Loaded · Offline" : (dictation.isWhisperInstalled ? "Ready" : "Not Installed"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(dictation.isWhisperInstalled ? .green : .orange)
                }
            }
        }
        .onAppear {
            customVocabDraft = dictation.customVocabulary
        }
    }
}

private struct CalendarSettingsBody: View {
    @ObservedObject var calendar: CalendarManager

    var body: some View {
        VStack(spacing: 14) {
            SettingsCard {
                SettingsRow(
                    title: "Show Upcoming Event Banner",
                    subtitle: "Displays your closest active or upcoming event above Suggestions (hidden when nothing is within your window)"
                ) {
                    Toggle("", isOn: Binding(
                        get: { calendar.enabled },
                        set: { calendar.setEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                SettingsDivider()

                SettingsRow(
                    title: "Calendar Access",
                    subtitle: authSubtitle
                ) {
                    switch calendar.authState {
                    case .authorized:
                        Text("Granted")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.green)
                    case .notDetermined:
                        DarkPillButton("Grant Access") {
                            calendar.requestAccess()
                        }
                    case .denied:
                        DarkPillButton("Open Privacy Settings") {
                            calendar.openSystemCalendarSettings()
                        }
                    }
                }

                SettingsDivider()

                SettingsRow(
                    title: "Upcoming Window",
                    subtitle: "Ignore distant events outside this window (e.g. next month or next year)"
                ) {
                    HStack(spacing: 5) {
                        ForEach(CalendarLookahead.allCases) { window in
                            DarkPillButton(window.rawValue, active: calendar.lookahead == window) {
                                calendar.setLookahead(window)
                            }
                        }
                    }
                }

                SettingsDivider()

                SettingsRow(
                    title: "Include All-Day Events",
                    subtitle: "Off by default so holidays and birthdays don't occupy the top bar all day"
                ) {
                    Toggle("", isOn: Binding(
                        get: { calendar.includeAllDay },
                        set: { calendar.setIncludeAllDay($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            if !calendar.availableCalendars.isEmpty {
                SettingsCard {
                    ForEach(Array(calendar.availableCalendars.enumerated()), id: \.element.id) { idx, cal in
                        if idx > 0 { SettingsDivider() }
                        SettingsRow(title: cal.title, subtitle: cal.sourceTitle) {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(cal.color)
                                    .frame(width: 9, height: 9)
                                Toggle("", isOn: Binding(
                                    get: { !calendar.excludedCalendarIDs.contains(cal.id) },
                                    set: { _ in calendar.toggleCalendarIncluded(cal.id) }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                            }
                        }
                    }
                }
            }

            if calendar.authState == .authorized {
                SettingsCard {
                    if calendar.upcomingEvents.isEmpty {
                        SettingsRow(
                            title: "No Upcoming Events",
                            subtitle: "Nothing scheduled within the next \(calendar.lookahead.rawValue.lowercased()) — banner stays hidden"
                        ) {
                            DarkPillButton("Refresh") {
                                calendar.refresh()
                            }
                        }
                    } else {
                        ForEach(Array(calendar.upcomingEvents.prefix(5).enumerated()), id: \.element.id) { idx, ev in
                            if idx > 0 { SettingsDivider() }
                            SettingsRow(title: ev.title, subtitle: "\(ev.calendarTitle) · \(ev.statusText(at: calendar.now))") {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(ev.color)
                                        .frame(width: 8, height: 8)
                                    if ev.meetingURL != nil {
                                        DarkPillButton(ev.meetingServiceLabel) {
                                            calendar.openEvent(ev, preferMeetingLink: true)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            calendar.refresh()
        }
    }

    private var authSubtitle: String {
        switch calendar.authState {
        case .authorized:
            return "Connected to Apple Calendar via EventKit (\(calendar.availableCalendars.count) calendars)"
        case .notDetermined:
            return "Yapp needs read access to Apple Calendar to display upcoming events"
        case .denied:
            return "Denied — enable Calendar access for Yapp in System Settings → Privacy & Security"
        }
    }
}
