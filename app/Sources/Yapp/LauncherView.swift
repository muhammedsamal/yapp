import AppKit
import SwiftUI

struct LauncherView: View {
    @ObservedObject var vm: LauncherViewModel
    @FocusState private var isSearchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var suggestionSplitIndex: Int {
        guard vm.query.isEmpty, vm.mode == .all, vm.items.count > 5 else { return 0 }
        return min(5, vm.items.count)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if vm.showMediaConverter {
                MediaConverterView(converter: vm.mediaConverter) {
                    vm.closeMediaConverter()
                }
            } else if vm.showSystemMonitor {
                SystemMonitorView(
                    monitor: vm.systemMonitor,
                    selectedTab: $vm.systemMonitorTab,
                    filterText: $vm.systemMonitorFilter
                ) {
                    vm.closeSystemMonitor()
                }
            } else {
                VStack(spacing: 0) {
                    searchHeader

                    if let calc = vm.calc {
                        calculatorCard(calc)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 6)
                    } else if vm.query.isEmpty && vm.mode == .all && vm.browsingFolderPath == nil {
                        UpcomingEventBanner(calendar: vm.calendarManager) {
                            vm.onRequestDismiss?()
                        }
                    }

                    if vm.browsingFolderPath != nil {
                        folderBrowserSplitBody
                    } else if vm.mode == .clipboard && !vm.items.isEmpty {
                        clipboardSplitBody
                    } else if let sel = vm.selectedItem, sel.isFolder {
                        folderPreviewSplitBody(folder: sel)
                    } else {
                        resultsList
                    }
                }

                ZStack {
                    SystemStatsCapsule(monitor: vm.systemMonitor) {
                        vm.openSystemMonitor(tab: .overview)
                    }
                    HStack {
                        Spacer()
                        ActionsHotButton(isOpen: vm.showActionsMenu) {
                            vm.toggleActionsMenu()
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }

            if vm.showActionsMenu {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture { vm.closeActionsMenu() }

                HStack {
                    Spacer()
                    ActionsPopoverCard(vm: vm)
                }
                .padding(.trailing, 12)
                .padding(.bottom, 46)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
            }
        }
        .frame(width: 750, height: 474)
        .background {
            if vm.glassStyle == .clear {
                ZStack {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .opacity(0.55)
                    GlassPalette.clearScrim(for: vm.appearanceMode.colorScheme ?? colorScheme)
                }
            }
        }
        .preferredColorScheme(vm.appearanceMode.colorScheme)
        .animation(.spring(response: 0.18, dampingFraction: 0.88), value: vm.showActionsMenu)
        .overlay(alignment: .bottom) {
            if let toast = vm.toastMessage {
                toastPill(toast)
                    .padding(.bottom, 48)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.spring(response: 0.22, dampingFraction: 0.86), value: vm.toastMessage)
        .onAppear {
            isSearchFocused = true
        }
        .onChange(of: vm.focusSearchNonce) { _, _ in
            isSearchFocused = true
            DispatchQueue.main.async { isSearchFocused = true }
        }
        .onChange(of: vm.showActionsMenu) { _, isOpen in
            if !isOpen {
                DispatchQueue.main.async { isSearchFocused = true }
            }
        }
    }

    private var searchHeader: some View {
        HStack(spacing: 11) {
            // Aligns on exact same 18pt rail as row icons below
            Image(systemName: "sparkle")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary.opacity(0.65))
                .frame(width: 22, height: 22)

            if let folderPath = vm.browsingFolderPath {
                folderChip(path: folderPath)
            } else if vm.mode != .all {
                modeChip
            }

            TextField(placeholderText, text: $vm.query)
                .textFieldStyle(.plain)
                .font(.system(size: 17.5, weight: .regular))
                .focused($isSearchFocused)
                .onSubmit {
                    vm.activatePrimary(revealInFinder: NSEvent.modifierFlags.contains(.command))
                }

            if !vm.query.isEmpty {
                Button {
                    vm.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary.opacity(0.65))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private func folderChip(path: String) -> some View {
        let title = URL(fileURLWithPath: path).lastPathComponent
        glassChip(icon: "folder.fill", title: title.isEmpty ? "/" : title) {
            vm.leaveFolder()
        }
    }

    @ViewBuilder
    private var modeChip: some View {
        glassChip(icon: nil, title: vm.mode.label) {
            vm.mode = .all
        }
    }

    @ViewBuilder
    private func glassChip(icon: String?, title: String, action: @escaping () -> Void) -> some View {
        let chip = Button(action: action) {
            HStack(spacing: icon == nil ? 4 : 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.blue.opacity(0.9))
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .opacity(0.7)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)

        if #available(macOS 26.0, *) {
            chip.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            chip.background(GlassPalette.cardFill, in: Capsule())
        }
    }

    private var placeholderText: String {
        if let path = vm.browsingFolderPath {
            return "Filter in \(URL(fileURLWithPath: path).lastPathComponent)..."
        }
        switch vm.mode {
        case .all: return "Search for apps or commands..."
        case .files: return "Search files..."
        case .clipboard: return "Search clipboard history..."
        case .snippets: return "Search snippets..."
        case .windows: return "Window management..."
        case .quicklinks: return "Search quicklinks..."
        }
    }

    private func calculatorCard(_ calc: CalcOutput) -> some View {
        HStack(spacing: 14) {
            Text(calc.expression)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer()
            Text(calc.formatted)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(GlassPalette.cardFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(GlassPalette.cardBorder, lineWidth: 0.6)
                )
        )
    }

    private func folderPreviewSplitBody(folder: SearchResultItem) -> some View {
        HStack(spacing: 0) {
            resultsList
                .frame(width: 335)
            Rectangle()
                .fill(GlassPalette.divider)
                .frame(width: 0.75)
                .padding(.top, 4)
                .padding(.bottom, 12)
            folderContentsPane(
                title: FolderBrowser.displayPath(folder.payload),
                path: folder.payload,
                children: vm.previewFolderChildren
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var folderBrowserSplitBody: some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if vm.browsingFilteredChildren.isEmpty {
                            Text(vm.query.isEmpty ? "Empty folder" : "No matches")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 60)
                        } else {
                            ForEach(Array(vm.browsingFilteredChildren.enumerated()), id: \.element.id) { idx, child in
                                FolderChildRowView(
                                    child: child,
                                    icon: vm.icon(forPath: child.url.path),
                                    isSelected: idx == vm.selectedIndex
                                )
                                .id(child.id)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    vm.selectedIndex = idx
                                    if child.isDirectory {
                                        vm.enterFolder(child.url.path)
                                    } else {
                                        NSWorkspace.shared.open(child.url)
                                        vm.onRequestDismiss?()
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 2)
                    .padding(.bottom, 44)
                }
                .scrollIndicators(.hidden)
                .onChange(of: vm.selectedIndex) { _, newIdx in
                    if newIdx >= 0 && newIdx < vm.browsingFilteredChildren.count {
                        withAnimation(.easeOut(duration: 0.08)) {
                            proxy.scrollTo(vm.browsingFilteredChildren[newIdx].id, anchor: .center)
                        }
                    }
                }
            }
            .frame(width: 335)

            Rectangle()
                .fill(GlassPalette.divider)
                .frame(width: 0.75)
                .padding(.top, 4)
                .padding(.bottom, 12)

            fileOrFolderPreviewPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var fileOrFolderPreviewPane: some View {
        switch vm.browsingPreview {
        case .folder(let children):
            if let child = vm.selectedBrowsingItem {
                folderContentsPane(
                    title: FolderBrowser.displayPath(child.url.path),
                    path: child.url.path,
                    children: children
                )
            }
        case .image(let path, let sizeText, let mod):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("\(sizeText)  ·  \(mod)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    openInFinderButton(path: path)
                }
                if let img = vm.previewImage(for: path) {
                    Spacer(minLength: 4)
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: 300)
                    Spacer(minLength: 44)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
        case .text(let snippet, let sizeText, let mod):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("\(sizeText)  ·  \(mod)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let p = vm.selectedBrowsingItem?.url.path {
                        openInFinderButton(path: p)
                    }
                }
                ScrollView {
                    Text(snippet)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.88))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.bottom, 48)
                }
                .scrollIndicators(.hidden)
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
        case .generic(let name, let displayPath, let sizeText, let mod):
            VStack(spacing: 10) {
                Spacer()
                if let p = vm.selectedBrowsingItem?.url.path {
                    Image(nsImage: vm.icon(forPath: p))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 56, height: 56)
                }
                Text(name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text("\(sizeText)  ·  \(mod)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text(displayPath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .padding(16)
        case nil:
            Spacer()
        }
    }

    private func folderContentsPane(title: String, path: String, children: [FolderChildItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(children.count) items")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Button {
                    vm.enterFolder(path)
                } label: {
                    Text("Browse →")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(GlassPalette.cardFill, in: Capsule())
                }
                .buttonStyle(.plain)
                openInFinderButton(path: path)
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)

            if children.isEmpty {
                Spacer()
                Text("Folder is empty or needs permission")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(children) { child in
                            HStack(spacing: 8) {
                                Image(nsImage: vm.icon(forPath: child.url.path))
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 16, height: 16)
                                Text(child.name)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.primary.opacity(0.9))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 6)
                                if child.isDirectory {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                } else if !child.sizeText.isEmpty {
                                    Text(child.sizeText)
                                        .font(.system(size: 10.5))
                                        .monospacedDigit()
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 29)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if child.isDirectory {
                                    vm.enterFolder(child.url.path)
                                } else {
                                    NSWorkspace.shared.open(child.url)
                                    vm.onRequestDismiss?()
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 44)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func openInFinderButton(path: String) -> some View {
        Button {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            vm.onRequestDismiss?()
        } label: {
            Image(systemName: "arrow.up.right.square")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("Reveal in Finder (⌘↩)")
    }

    private var clipboardSplitBody: some View {
        HStack(spacing: 0) {
            resultsList
                .frame(width: 315)
            Rectangle()
                .fill(GlassPalette.divider)
                .frame(width: 0.75)
                .padding(.top, 4)
                .padding(.bottom, 12)
            clipboardPreviewPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var clipboardPreviewPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let sel = vm.selectedItem, sel.kind == "clipboard" {
                HStack {
                    Text(sel.subtitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        vm.togglePinSelectedClipboard()
                    } label: {
                        Image(systemName: sel.pinned ? "pin.slash.fill" : "pin")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Pin / Unpin (⌘P)")

                    Button {
                        vm.deleteSelectedClipboard()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .foregroundStyle(.red.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                    .help("Delete entry")
                }

                if sel.isClipboardImage {
                    if let img = vm.previewImage(for: sel.payload) {
                        VStack {
                            Spacer(minLength: 4)
                            Image(nsImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(GlassPalette.cardBorder, lineWidth: 0.75)
                                )
                                .frame(maxWidth: .infinity, maxHeight: 310)
                            Spacer(minLength: 44)
                        }
                    } else {
                        Text("Image file unavailable")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ScrollView {
                        Text(sel.payload)
                            .font(.system(size: 12.5, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(.bottom, 52)
                    }
                    .scrollIndicators(.hidden)
                }
            } else {
                Spacer()
                Text("Select a clipboard item")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private var clipboardPinnedCount: Int {
        guard vm.mode == .clipboard else { return 0 }
        return vm.items.prefix(while: \.pinned).count
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if vm.items.isEmpty {
                        emptyState
                    } else if vm.mode == .clipboard {
                        let pinCount = clipboardPinnedCount
                        if pinCount > 0 {
                            sectionHeader("Pinned")
                            ForEach(Array(vm.items.prefix(pinCount).enumerated()), id: \.element.id) { index, item in
                                row(item: item, index: index, compactClipboard: true)
                            }
                            if pinCount < vm.items.count {
                                sectionHeader("Recent")
                                    .id("section:recent")
                                    .padding(.top, 6)
                                ForEach(Array(vm.items.dropFirst(pinCount).enumerated()), id: \.element.id) { offset, item in
                                    row(item: item, index: pinCount + offset, compactClipboard: true)
                                }
                            }
                        } else {
                            sectionHeader("Recent")
                            ForEach(Array(vm.items.enumerated()), id: \.element.id) { index, item in
                                row(item: item, index: index, compactClipboard: true)
                            }
                        }
                    } else if suggestionSplitIndex > 0 {
                        sectionHeader("Suggestions")
                        ForEach(Array(vm.items.prefix(suggestionSplitIndex).enumerated()), id: \.element.id) { index, item in
                            row(item: item, index: index)
                        }

                        if suggestionSplitIndex < vm.items.count {
                            sectionHeader("Commands")
                                .padding(.top, 6)
                            ForEach(Array(vm.items.dropFirst(suggestionSplitIndex).enumerated()), id: \.element.id) { offset, item in
                                row(item: item, index: suggestionSplitIndex + offset)
                            }
                        }
                    } else {
                        if vm.mode != .all {
                            sectionHeader(vm.mode.label)
                        }
                        ForEach(Array(vm.items.enumerated()), id: \.element.id) { index, item in
                            row(item: item, index: index)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .padding(.bottom, 44)
            }
            .scrollIndicators(.hidden)
            .onAppear {
                if vm.mode == .clipboard && vm.query.isEmpty && clipboardPinnedCount > 0 && clipboardPinnedCount < vm.items.count {
                    DispatchQueue.main.async {
                        proxy.scrollTo("section:recent", anchor: .top)
                    }
                }
            }
            .onChange(of: vm.query) { _, _ in
                if let first = vm.items.first {
                    proxy.scrollTo(first.id, anchor: .top)
                }
            }
            .onChange(of: vm.mode) { _, newMode in
                if newMode == .clipboard && vm.query.isEmpty && clipboardPinnedCount > 0 && clipboardPinnedCount < vm.items.count {
                    DispatchQueue.main.async {
                        proxy.scrollTo("section:recent", anchor: .top)
                    }
                }
            }
            .onChange(of: vm.selectedIndex) { _, newIdx in
                if newIdx >= 0 && newIdx < vm.items.count {
                    withAnimation(.easeOut(duration: 0.08)) {
                        proxy.scrollTo(vm.items[newIdx].id, anchor: .center)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary.opacity(0.68))
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 3)
    }

    private func row(item: SearchResultItem, index: Int, compactClipboard: Bool = false) -> some View {
        ResultRowView(
            item: item,
            icon: vm.icon(for: item),
            isSelected: index == vm.selectedIndex,
            compactClipboard: compactClipboard
        )
        .id(item.id)
        .contentShape(Rectangle())
        .onTapGesture {
            vm.selectedIndex = index
            vm.execute(item: item)
        }
    }

    @ViewBuilder
    private func toastPill(_ text: String) -> some View {
        let label = Text(text)
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)

        if #available(macOS 26.0, *) {
            label.glassEffect(.regular, in: .capsule)
        } else {
            label
                .background(.ultraThickMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 0.7))
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text(vm.query.isEmpty ? "Start typing to search" : "No results for \"\(vm.query)\"")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }
}

private struct SystemStatsCapsule: View {
    @ObservedObject var monitor: SystemMonitor
    var onTap: () -> Void

    var body: some View {
        let content = Button(action: onTap) {
            HStack(spacing: 11) {
                statItem(icon: "cpu", value: monitor.cpuPercent, color: UsageColor.forUsage(monitor.cpuPercent))
                statItem(icon: "memorychip", value: monitor.ramPercent, color: UsageColor.forUsage(monitor.ramPercent))
                statItem(icon: "internaldrive", value: monitor.diskPercent, color: UsageColor.forUsage(monitor.diskPercent))
                HStack(spacing: 5) {
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary.opacity(0.75))
                        NumberFlowText(text: monitor.netDownText)
                    }
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary.opacity(0.75))
                        NumberFlowText(text: monitor.netUpText)
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary.opacity(0.84))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)

        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.6))
        }
    }

    private func statItem(icon: String, value: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(color.opacity(0.85))
            NumberFlowText(text: "\(value)%", numericValue: Double(value))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
        }
        .animation(.easeInOut(duration: 0.25), value: color)
    }
}

private struct UpcomingEventBanner: View {
    @ObservedObject var calendar: CalendarManager
    var onDismiss: () -> Void
    @State private var hovered = false

    var body: some View {
        if calendar.enabled, let event = calendar.nextEvent {
            let now = calendar.now
            let ongoing = event.isOngoing(at: now)
            let soon = event.isStartingSoon(at: now)

            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(event.color)
                    .frame(width: 3, height: 18)

                HStack(spacing: 7) {
                    Text(event.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.95))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(event.calendarTitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary.opacity(0.65))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    if ongoing || soon {
                        Circle()
                            .fill(ongoing ? UsageColor.green : UsageColor.amber)
                            .frame(width: 6, height: 6)
                    }
                    Text(event.statusText(at: now))
                        .font(.system(size: 11.5, weight: ongoing || soon ? .semibold : .medium))
                        .monospacedDigit()
                        .foregroundStyle(
                            ongoing ? UsageColor.green : (soon ? UsageColor.amber : .secondary.opacity(0.85))
                        )
                        .lineLimit(1)
                }

                if event.meetingURL != nil {
                    Button {
                        calendar.openEvent(event, preferMeetingLink: true)
                        onDismiss()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "video.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(event.meetingServiceLabel)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.88), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(hovered ? GlassPalette.selectionFill : GlassPalette.cardFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(GlassPalette.cardBorder, lineWidth: 0.6)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onHover { hovered = $0 }
            .onTapGesture {
                calendar.openEvent(event, preferMeetingLink: false)
                onDismiss()
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
    }
}

private struct ActionsHotButton: View {
    let isOpen: Bool
    var onTap: () -> Void

    var body: some View {
        let content = Button(action: onTap) {
            Image(systemName: "ellipsis")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(isOpen ? 1.0 : 0.82))
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Actions (⌘K)")

        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .circle)
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(GlassPalette.cardBorder, lineWidth: 0.6))
        }
    }
}

private struct ActionsPopoverCard: View {
    @ObservedObject var vm: LauncherViewModel
    @FocusState private var isFilterFocused: Bool
    @FocusState private var isRenameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Target header
            HStack(spacing: 7) {
                Text(vm.actionsTargetTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                Text("Esc")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.top, 9)
            .padding(.bottom, 7)

            Rectangle()
                .fill(GlassPalette.divider)
                .frame(height: 0.75)

            if vm.renamingURL != nil {
                renameBody
            } else if let preview = vm.uninstallPreview {
                uninstallBody(preview)
            } else {
                actionsListBody
            }
        }
        .frame(width: 276)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.ultraThickMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(GlassPalette.cardBorder, lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.42), radius: 20, y: 10)
        .onAppear {
            if vm.renamingURL != nil {
                isRenameFocused = true
            } else {
                isFilterFocused = true
            }
        }
        .onChange(of: vm.renamingURL) { _, url in
            if url != nil {
                DispatchQueue.main.async { isRenameFocused = true }
            }
        }
    }

    private var actionsListBody: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        let list = vm.filteredContextActions
                        if list.isEmpty {
                            Text("No matching actions")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 18)
                        } else {
                            ForEach(Array(list.enumerated()), id: \.element.id) { idx, act in
                                ActionPopoverRow(
                                    action: act,
                                    isSelected: idx == vm.selectedActionIndex
                                ) {
                                    vm.executeContextAction(act)
                                }
                                .id(act.id)
                            }
                        }
                    }
                    .padding(6)
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: 240)
                .onChange(of: vm.selectedActionIndex) { _, newIdx in
                    let list = vm.filteredContextActions
                    if newIdx >= 0 && newIdx < list.count {
                        proxy.scrollTo(list[newIdx].id, anchor: .center)
                    }
                }
            }

            Rectangle()
                .fill(GlassPalette.divider)
                .frame(height: 0.75)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary.opacity(0.75))
                TextField("Search actions…", text: $vm.actionFilter)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($isFilterFocused)
                    .onSubmit {
                        vm.executeSelectedAction()
                    }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
        }
    }

    private var renameBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Rename")
                .font(.system(size: 12.5, weight: .semibold))
            TextField("New name", text: $vm.renameDraft)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12.5))
                .focused($isRenameFocused)
                .onSubmit { vm.commitRename() }

            HStack {
                Button("Cancel") {
                    vm.renamingURL = nil
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(GlassPalette.cardFill, in: RoundedRectangle(cornerRadius: 6))

                Spacer()

                Button("Rename ↩") {
                    vm.commitRename()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(12)
    }

    private func uninstallBody(_ preview: UninstallPreview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(nsImage: vm.icon(forPath: preview.appURL.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Uninstall \(preview.appName)?")
                        .font(.system(size: 13, weight: .semibold))
                    Text("\(preview.totalSizeText) · \(preview.relatedURLs.count + 1) items → Trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            if !preview.relatedURLs.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(preview.relatedURLs.prefix(4), id: \.path) { url in
                        Text("• \(url.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary.opacity(0.8))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if preview.relatedURLs.count > 4 {
                        Text("+ \(preview.relatedURLs.count - 4) more support items")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            HStack {
                Button("Cancel") {
                    vm.uninstallPreview = nil
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(GlassPalette.cardFill, in: RoundedRectangle(cornerRadius: 6))

                Spacer()

                Button("Move to Trash ↩") {
                    vm.confirmUninstall()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(Color.red.opacity(0.88), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(12)
    }
}

private struct ActionPopoverRow: View {
    let action: ContextAction
    let isSelected: Bool
    let onTap: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(systemName: action.icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(action.isDestructive ? Color.red.opacity(0.92) : (isSelected ? Color.primary : Color.secondary))
                    .frame(width: 16)

                Text(action.title)
                    .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(action.isDestructive ? Color.red.opacity(0.92) : Color.primary.opacity(0.95))
                    .lineLimit(1)

                Spacer(minLength: 6)

                if !action.shortcut.isEmpty {
                    Text(action.shortcut)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary.opacity(0.8))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(GlassPalette.cardFill, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(
                isSelected ? GlassPalette.selectionFill : (hovered ? GlassPalette.hoverFill : Color.clear),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct FolderChildRowView: View {
    let child: FolderChildItem
    let icon: NSImage
    let isSelected: Bool
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)

            Text(child.name)
                .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                .foregroundStyle(.primary.opacity(0.95))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            if child.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.7))
            } else if !child.sizeText.isEmpty {
                Text(child.sizeText)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary.opacity(0.6))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(
            Group {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(GlassPalette.selectionFill)
                } else if hovered {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(GlassPalette.hoverFill)
                } else {
                    Color.clear
                }
            }
        )
        .onHover { hovered = $0 }
    }
}

private struct ResultRowView: View {
    let item: SearchResultItem
    let icon: NSImage
    let isSelected: Bool
    var compactClipboard: Bool = false

    @State private var isHovered = false

    private var inlineSubtitle: String? {
        guard !compactClipboard, item.kind != "app", !item.subtitle.isEmpty else { return nil }
        return item.subtitle
    }

    var body: some View {
        HStack(spacing: compactClipboard ? 9 : 11) {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: compactClipboard ? 16 : 20, height: compactClipboard ? 16 : 20)
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .frame(width: compactClipboard ? 18 : 22, height: compactClipboard ? 18 : 22)
                .overlay(alignment: .bottom) {
                    if item.kind == "app" && item.meta == "running" {
                        Circle()
                            .fill(GlassPalette.runningDot)
                            .frame(width: 3, height: 3)
                            .offset(y: 5.5)
                    }
                }

            HStack(spacing: 8) {
                highlightedTitle
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let sub = inlineSubtitle {
                    Text(sub)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(.secondary.opacity(0.58))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: compactClipboard ? 6 : 12)

            if !compactClipboard {
                Text(item.badge)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.secondary.opacity(isSelected ? 0.78 : 0.55))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: compactClipboard ? 32 : 40)
        .background(rowBackground)
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(GlassPalette.selectionFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(GlassPalette.selectionBorder, lineWidth: 0.75)
                )
        } else if isHovered {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(GlassPalette.hoverFill)
        } else {
            Color.clear
        }
    }

    private var highlightedTitle: Text {
        let matchSet = Set(item.matches)
        if matchSet.isEmpty {
            return Text(item.title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.primary.opacity(0.95))
        }
        var attr = AttributedString(item.title)
        attr.font = .system(size: 13.5, weight: .regular)
        attr.foregroundColor = .primary.opacity(0.85)
        let chars = Array(item.title)
        for idx in matchSet where idx >= 0 && idx < chars.count {
            let start = attr.index(attr.startIndex, offsetByCharacters: idx)
            let end = attr.index(start, offsetByCharacters: 1)
            attr[start..<end].font = .system(size: 13.5, weight: .semibold)
            attr[start..<end].foregroundColor = .primary
        }
        return Text(attr)
    }
}
