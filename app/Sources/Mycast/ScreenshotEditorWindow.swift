import AppKit
import SwiftUI

/// Floating NSPanel subclass so the Screenshot Editor always appears on top of the active app
/// (including full-screen spaces) and immediately receives keyboard focus even from an LSUIElement app.
private final class ScreenshotEditorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// CleanShot X-grade macOS Tahoe screenshot annotation editor window.
@MainActor
final class ScreenshotEditorWindowController: NSObject, NSWindowDelegate {
    private let manager: ScreenshotManager
    private var panel: ScreenshotEditorPanel?

    init(manager: ScreenshotManager) {
        self.manager = manager
        super.init()
    }

    func show(image: NSImage, existingFileURL: URL? = nil) {
        if let existing = panel {
            existing.delegate = nil
            existing.contentView = nil
            existing.close()
            panel = nil
        }

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        let screenFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let maxW = min(1060, screenFrame.width * 0.78)
        let maxH = min(700, screenFrame.height * 0.78)
        let imgW = max(1, image.size.width)
        let imgH = max(1, image.size.height)
        let scale = min((maxW - 40) / imgW, (maxH - 86) / imgH, 1.0)
        let winW = min(maxW, max(760, ceil(imgW * scale) + 40))
        let winH = min(maxH, max(480, ceil(imgH * scale) + 86))

        let win = ScreenshotEditorPanel(
            contentRect: NSRect(x: 0, y: 0, width: winW, height: winH),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.isFloatingPanel = true
        win.level = .floating
        win.hidesOnDeactivate = false
        win.becomesKeyOnlyIfNeeded = false
        win.minSize = NSSize(width: 740, height: 460)
        win.backgroundColor = NSColor(srgbRed: 0.075, green: 0.075, blue: 0.085, alpha: 1.0)
        win.appearance = NSAppearance(named: .darkAqua)
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.delegate = self

        let editorView = ScreenshotEditorView(
            initialImage: image,
            existingFileURL: existingFileURL,
            manager: manager,
            onTogglePin: { [weak win] pinned in
                win?.level = pinned ? .floating : .normal
                win?.isFloatingPanel = pinned
            },
            onClose: { [weak win] in
                win?.close()
            }
        )
        win.contentView = NSHostingView(rootView: editorView)

        let originX = round(screenFrame.midX - winW / 2)
        let originY = round(screenFrame.midY - winH / 2)
        win.setFrameOrigin(NSPoint(x: originX, y: originY))
        self.panel = win

        win.orderFrontRegardless()
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? ScreenshotEditorPanel, closed === panel else { return }
        // Immediately drop hosting view & full-res NSImage to prevent RAM retention and trigger onDisappear
        closed.delegate = nil
        closed.contentView = nil
        panel = nil
    }
}

struct ScreenshotEditorView: View {
    @ObservedObject var manager: ScreenshotManager
    var onTogglePin: ((Bool) -> Void)?
    var onClose: () -> Void

    @State private var currentImage: NSImage
    @State private var savedFileURL: URL?
    @State private var selectedTool: AnnotationTool = .arrow
    @State private var selectedColorID: String = "red"
    @State private var strokeWidth: CGFloat = 4.0
    @State private var fillShapes: Bool = false
    @State private var annotations: [ScreenshotAnnotation] = []
    @State private var redoStack: [ScreenshotAnnotation] = []
    @State private var activeDraft: ScreenshotAnnotation? = nil
    @State private var selectedAnnotationID: UUID? = nil
    @State private var dragLastNorm: CGPoint? = nil
    @State private var nextCounter: Int = 1
    @State private var beautify = BeautifyOptions()

    // Interactive Crop
    @State private var cropRectNorm: CGRect? = nil

    // Inline text placement
    @State private var pendingTextPoint: CGPoint? = nil
    @State private var pendingTextValue: String = ""
    @FocusState private var isTextInputFocused: Bool

    @State private var zoomScale: CGFloat = 1.0
    @State private var statusBanner: String? = nil
    @State private var keyMonitor: Any? = nil
    @State private var showStylePopover: Bool = false
    @State private var showBeautifyPopover: Bool = false
    @State private var isPinnedOnTop: Bool = true
    @State private var autoCopyTask: Task<Void, Never>? = nil

    init(
        initialImage: NSImage,
        existingFileURL: URL? = nil,
        manager: ScreenshotManager,
        onTogglePin: ((Bool) -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        _currentImage = State(initialValue: initialImage)
        _savedFileURL = State(initialValue: existingFileURL)
        self.manager = manager
        self.onTogglePin = onTogglePin
        self.onClose = onClose
    }

    private var currentColor: AnnotationColor {
        AnnotationColor.palette.first(where: { $0.id == selectedColorID }) ?? AnnotationColor.palette[0]
    }

    private var pixelDimensionsText: String {
        if let cg = currentImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return "\(cg.width) × \(cg.height)"
        }
        return "\(Int(currentImage.size.width)) × \(Int(currentImage.size.height))"
    }

    var body: some View {
        VStack(spacing: 0) {
            topTitleToolbar

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.75)

            canvasWorkspace
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(Color(red: 0.075, green: 0.075, blue: 0.085))
        .preferredColorScheme(.dark)
        .overlay(alignment: .bottom) {
            if let status = statusBanner {
                Text(status)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.ultraThickMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 0.6))
                    .padding(.bottom, 18)
            }
        }
        .onAppear { installKeyMonitor() }
        .onDisappear {
            autoCopyTask?.cancel()
            removeKeyMonitor()
        }
        .onChange(of: annotations) { scheduleAutoCopy() }
        .onChange(of: beautify) { scheduleAutoCopy() }
        .onChange(of: currentImage) { scheduleAutoCopy() }
    }

    private func scheduleAutoCopy() {
        autoCopyTask?.cancel()
        let img = currentImage
        let anns = annotations
        let beauty = beautify
        let fileURL = savedFileURL
        autoCopyTask = Task {
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            if let updated = manager.exportAnnotated(
                baseImage: img,
                annotations: anns,
                beautify: beauty,
                existingFileURL: fileURL,
                forceSave: false,
                recordInHistory: false
            ), savedFileURL == nil {
                savedFileURL = updated
            }
        }
    }

    private func copyNowAndClose() {
        commitPendingTextIfNeeded()
        autoCopyTask?.cancel()
        let updated = manager.exportAnnotated(
            baseImage: currentImage,
            annotations: annotations,
            beautify: beautify,
            existingFileURL: savedFileURL,
            forceSave: false
        )
        if let updated {
            savedFileURL = updated
            flashStatus("Copied & saved \(updated.lastPathComponent)")
        } else {
            flashStatus("Copied to Clipboard")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { onClose() }
    }

    private func saveAndCopy() {
        commitPendingTextIfNeeded()
        autoCopyTask?.cancel()
        if let saved = manager.exportAnnotated(
            baseImage: currentImage,
            annotations: annotations,
            beautify: beautify,
            existingFileURL: savedFileURL,
            forceSave: true
        ) {
            savedFileURL = saved
            flashStatus("Copied & saved \(saved.lastPathComponent)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { onClose() }
        }
    }

    // MARK: - Single Compact Concept Top Bar (inline with traffic lights, zero dead space)

    private var topTitleToolbar: some View {
        HStack(spacing: 8) {
            // Room for macOS traffic lights on the exact same row
            Spacer().frame(width: 68)

            // Undo / Redo
            HStack(spacing: 2) {
                toolbarIconButton("arrow.uturn.backward", help: "Undo (⌘Z)", disabled: annotations.isEmpty, action: undo)
                    .keyboardShortcut("z", modifiers: .command)
                toolbarIconButton("arrow.uturn.forward", help: "Redo (⌘⇧Z)", disabled: redoStack.isEmpty, action: redo)
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            .fixedSize()

            Spacer(minLength: 4)

            // Centered Floating Liquid Glass Tool Dock
            floatingToolDock
                .fixedSize()

            // Compact Style, Beautify & OCR Popover Controls
            HStack(spacing: 4) {
                // Color + Stroke Size + Fill popover
                Button {
                    showStylePopover.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(currentColor.swiftUIColor)
                            .frame(width: 13, height: 13)
                            .overlay(Circle().stroke(Color.white.opacity(0.65), lineWidth: 1))
                        Text("\(Int(strokeWidth))")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(Color.white.opacity(showStylePopover ? 0.14 : 0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.white.opacity(0.1), lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .help("Color, Size ([ / ]) & Fill")
                .popover(isPresented: $showStylePopover, arrowEdge: .bottom) {
                    stylePopoverContent
                }

                // Beautify Backdrop popover
                Button {
                    showBeautifyPopover.toggle()
                } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(beautify.enabled ? .white : .secondary)
                        .frame(width: 28, height: 28)
                        .background(
                            beautify.enabled ? Color.accentColor.opacity(0.65) : Color.white.opacity(showBeautifyPopover ? 0.14 : 0.06),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.white.opacity(0.1), lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .help("Beautify Backdrop")
                .popover(isPresented: $showBeautifyPopover, arrowEdge: .bottom) {
                    beautifyPopoverContent
                }

                // OCR icon
                toolbarIconButton("text.viewfinder", help: "Extract Text (OCR)") {
                    runEditorOCR()
                }

                if selectedAnnotationID != nil {
                    toolbarIconButton("trash", help: "Delete Selected (⌫)") {
                        deleteSelectedAnnotation()
                    }
                } else if !annotations.isEmpty {
                    toolbarIconButton("xmark.circle", help: "Clear All Markups") {
                        annotations.removeAll()
                        redoStack.removeAll()
                        selectedAnnotationID = nil
                        nextCounter = 1
                    }
                }
            }
            .fixedSize()

            Spacer(minLength: 4)

            // Right Icon-Only Actions: Pin, Save (Copies + Saves) & Copy (Default)
            HStack(spacing: 6) {
                Button {
                    isPinnedOnTop.toggle()
                    onTogglePin?(isPinnedOnTop)
                } label: {
                    Image(systemName: isPinnedOnTop ? "pin.fill" : "pin")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isPinnedOnTop ? Color.accentColor : .secondary)
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(isPinnedOnTop ? 0.11 : 0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(isPinnedOnTop ? "Pinned on top (click to unpin)" : "Pin on top")

                Button(action: saveAndCopy) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.92))
                        .frame(width: 30, height: 28)
                        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .help("Copy & Save (⌘S)")
                .keyboardShortcut("s", modifiers: .command)

                Button(action: copyNowAndClose) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 28)
                        .background(
                            LinearGradient(
                                colors: [Color.accentColor, Color.accentColor.opacity(0.82)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.white.opacity(0.24), lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .help("Copy to Clipboard (⌘C / ↩)")
                .keyboardShortcut("c", modifiers: .command)
            }
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(Color(red: 0.088, green: 0.088, blue: 0.098))
    }

    private var stylePopoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 8), count: 4), spacing: 8) {
                ForEach(AnnotationColor.palette) { c in
                    Button {
                        selectedColorID = c.id
                    } label: {
                        Circle()
                            .fill(c.swiftUIColor)
                            .frame(width: 22, height: 22)
                            .overlay(
                                Circle()
                                    .stroke(Color.white, lineWidth: selectedColorID == c.id ? 2.2 : 0.4)
                                    .padding(-2)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Size")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(strokeWidth)) px")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Slider(value: $strokeWidth, in: 2...14, step: 1)
            }

            Toggle("Fill Shapes", isOn: $fillShapes)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 12))
        }
        .padding(14)
        .frame(width: 196)
    }

    private var beautifyPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Beautify Backdrop", isOn: $beautify.enabled)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 12.5, weight: .medium))

            if beautify.enabled {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(BeautifyBackdrop.presets) { preset in
                        Button {
                            beautify.backdropID = preset.id
                        } label: {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(preset.gradient)
                                .frame(height: 26)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(Color.white, lineWidth: beautify.backdropID == preset.id ? 2 : 0.4)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(preset.name)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Padding").font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(beautify.padding))").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    Slider(value: $beautify.padding, in: 16...96, step: 4)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Corners").font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(beautify.cornerRadius))").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    Slider(value: $beautify.cornerRadius, in: 0...28, step: 2)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Shadow").font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(beautify.shadowStrength * 100))%").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    Slider(value: $beautify.shadowStrength, in: 0...1, step: 0.05)
                }
            }
        }
        .padding(14)
        .frame(width: 226)
    }

    @ViewBuilder
    private var floatingToolDock: some View {
        let dock = HStack(spacing: 1) {
            ForEach(AnnotationTool.allCases) { tool in
                Button {
                    commitPendingTextIfNeeded()
                    if tool != .crop { cropRectNorm = nil }
                    selectedTool = tool
                    if tool != .select { selectedAnnotationID = nil }
                } label: {
                    Image(systemName: tool.icon)
                        .font(.system(size: 12.5, weight: selectedTool == tool ? .semibold : .regular))
                        .foregroundStyle(selectedTool == tool ? .white : .secondary)
                        .frame(width: 28, height: 26)
                        .background(
                            selectedTool == tool ? Color.white.opacity(0.18) : Color.clear,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .help("\(tool.rawValue) (\(tool.shortcutKey))")
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)

        if #available(macOS 26.0, *) {
            dock.glassEffect(.regular, in: .capsule)
        } else {
            dock
                .background(Color.white.opacity(0.06), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 0.6))
        }
    }

    private func toolbarIconButton(_ symbol: String, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(disabled ? .tertiary : .secondary)
                .frame(width: 28, height: 28)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    // MARK: - Interactive Canvas Workspace

    private var canvasWorkspace: some View {
        GeometryReader { geo in
            let extraPad: CGFloat = beautify.enabled ? min(44, beautify.padding * 0.55) : 0
            let baseFit = aspectFitSize(imageSize: currentImage.size, in: CGSize(
                width: max(120, geo.size.width - 44 - extraPad * 2),
                height: max(120, geo.size.height - 44 - extraPad * 2)
            ))
            let fitted = CGSize(width: floor(baseFit.width * zoomScale), height: floor(baseFit.height * zoomScale))

            ScrollView([.horizontal, .vertical]) {
                ZStack {
                    ZStack {
                        ZStack(alignment: .topLeading) {
                            Image(nsImage: currentImage)
                                .resizable()
                                .frame(width: fitted.width, height: fitted.height)

                            Canvas { ctx, size in
                                for ann in annotations {
                                    drawAnnotation(ann, in: &ctx, size: size, isSelected: ann.id == selectedAnnotationID)
                                }
                                if let draft = activeDraft {
                                    drawAnnotation(draft, in: &ctx, size: size, isSelected: false)
                                }
                                if selectedTool == .crop, let cr = cropRectNorm {
                                    drawCropOverlay(cr, in: &ctx, size: size)
                                }
                            }
                            .frame(width: fitted.width, height: fitted.height)

                            if let normPt = pendingTextPoint {
                                TextField("Type text…", text: $pendingTextValue)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: max(14, strokeWidth * 3.4), weight: .semibold))
                                    .foregroundStyle(currentColor.swiftUIColor)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(currentColor.swiftUIColor.opacity(0.85), lineWidth: 1))
                                    .frame(minWidth: 120, maxWidth: 320)
                                    .focused($isTextInputFocused)
                                    .onSubmit { commitPendingTextIfNeeded() }
                                    .offset(
                                        x: min(max(4, normPt.x * fitted.width), max(4, fitted.width - 140)),
                                        y: min(max(4, normPt.y * fitted.height), max(4, fitted.height - 34))
                                    )
                            }
                        }
                        .frame(width: fitted.width, height: fitted.height)
                        .background(CanvasCursorView(cursor: EditorCursors.cursor(for: selectedTool)))
                        .clipShape(RoundedRectangle(cornerRadius: beautify.enabled ? beautify.cornerRadius : 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: beautify.enabled ? beautify.cornerRadius : 8, style: .continuous)
                                .stroke(Color.white.opacity(beautify.enabled ? 0.24 : 0.14), lineWidth: 0.75)
                        )
                        .shadow(
                            color: .black.opacity(beautify.enabled ? 0.65 * beautify.shadowStrength : 0.48),
                            radius: beautify.enabled ? 24 * beautify.shadowStrength : 16,
                            y: 8
                        )
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in handleDragChanged(value: value, canvasSize: fitted) }
                                .onEnded { value in handleDragEnded(value: value, canvasSize: fitted) }
                        )
                    }
                    .padding(extraPad)
                    .background {
                        if beautify.enabled {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(beautify.backdrop.gradient)
                                .shadow(color: .black.opacity(0.45), radius: 18, y: 6)
                        }
                    }
                }
                .frame(
                    minWidth: geo.size.width,
                    minHeight: geo.size.height
                )
            }
            .scrollIndicators(.hidden)
        }
        .background(
            ZStack {
                Color(red: 0.048, green: 0.048, blue: 0.056)
                RadialGradient(
                    colors: [Color.white.opacity(0.045), Color.clear],
                    center: .center,
                    startRadius: 20,
                    endRadius: 460
                )
                Canvas { ctx, size in
                    let step: CGFloat = 18
                    var x: CGFloat = step
                    while x < size.width {
                        var y: CGFloat = step
                        while y < size.height {
                            ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.4, height: 1.4)), with: .color(.white.opacity(0.065)))
                            y += step
                        }
                        x += step
                    }
                }
                .allowsHitTesting(false)
            }
        )
        .overlay(alignment: .bottomLeading) {
            floatingCanvasHUD
                .padding(14)
        }
        .overlay(alignment: .bottom) {
            if selectedTool == .crop, let cr = cropRectNorm, cr.width > 0.03 && cr.height > 0.03 {
                floatingCropHUD(cr)
                    .padding(.bottom, 14)
            }
        }
    }

    @ViewBuilder
    private var floatingCanvasHUD: some View {
        let hud = HStack(spacing: 8) {
            Text(pixelDimensionsText)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
            Rectangle().fill(Color.white.opacity(0.14)).frame(width: 0.75, height: 12)
            Button { zoomScale = max(0.5, zoomScale - 0.25) } label: {
                Image(systemName: "minus").font(.system(size: 9.5, weight: .bold))
            }.buttonStyle(.plain)
            Button { zoomScale = 1.0 } label: {
                Text("\(Int(zoomScale * 100))%")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .frame(width: 34)
            }.buttonStyle(.plain)
            Button { zoomScale = min(2.0, zoomScale + 0.25) } label: {
                Image(systemName: "plus").font(.system(size: 9.5, weight: .bold))
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)

        if #available(macOS 26.0, *) {
            hud.glassEffect(.regular, in: .capsule)
        } else {
            hud.background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.6))
        }
    }

    @ViewBuilder
    private func floatingCropHUD(_ rect: CGRect) -> some View {
        let hud = HStack(spacing: 8) {
            Button("Cancel") { cropRectNorm = nil }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)

            Button("Apply Crop ↩") { applyCrop(rect) }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.accentColor, in: Capsule())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)

        if #available(macOS 26.0, *) {
            hud.glassEffect(.regular, in: .capsule)
        } else {
            hud.background(.ultraThinMaterial, in: Capsule())
        }
    }

    // MARK: - Gestures & Tools

    private func handleDragChanged(value: DragGesture.Value, canvasSize: CGSize) {
        let startNorm = normalize(value.startLocation, in: canvasSize)
        let currNorm = normalize(value.location, in: canvasSize)

        if selectedTool == .select {
            if dragLastNorm == nil {
                // Hit-test topmost annotation
                if let hit = annotations.last(where: { $0.boundingNormRect.insetBy(dx: -0.02, dy: -0.02).contains(startNorm) }) {
                    selectedAnnotationID = hit.id
                } else {
                    selectedAnnotationID = nil
                }
                dragLastNorm = startNorm
            }
            if let selID = selectedAnnotationID, let last = dragLastNorm,
               let idx = annotations.firstIndex(where: { $0.id == selID }) {
                annotations[idx].translateBy(dx: currNorm.x - last.x, dy: currNorm.y - last.y)
                dragLastNorm = currNorm
            }
            return
        }

        if selectedTool == .crop {
            cropRectNorm = CGRect(
                x: min(startNorm.x, currNorm.x),
                y: min(startNorm.y, currNorm.y),
                width: abs(currNorm.x - startNorm.x),
                height: abs(currNorm.y - startNorm.y)
            )
            return
        }

        if selectedTool == .text || selectedTool == .counter { return }

        if activeDraft == nil {
            commitPendingTextIfNeeded()
            activeDraft = ScreenshotAnnotation(
                tool: selectedTool,
                colorID: selectedColorID,
                strokeWidth: strokeWidth,
                filled: fillShapes,
                start: startNorm,
                end: currNorm,
                points: [startNorm, currNorm]
            )
        } else {
            activeDraft?.end = currNorm
            if selectedTool == .pen || selectedTool == .highlighter {
                activeDraft?.points.append(currNorm)
            }
        }
    }

    private func handleDragEnded(value: DragGesture.Value, canvasSize: CGSize) {
        let endNorm = normalize(value.location, in: canvasSize)
        dragLastNorm = nil

        if selectedTool == .select || selectedTool == .crop { return }

        if selectedTool == .text {
            commitPendingTextIfNeeded()
            pendingTextPoint = endNorm
            pendingTextValue = ""
            DispatchQueue.main.async { isTextInputFocused = true }
            return
        }

        if selectedTool == .counter {
            commitPendingTextIfNeeded()
            let stamp = ScreenshotAnnotation(
                tool: .counter,
                colorID: selectedColorID,
                strokeWidth: strokeWidth,
                start: endNorm,
                end: endNorm,
                points: [],
                counterNumber: nextCounter
            )
            nextCounter += 1
            annotations.append(stamp)
            redoStack.removeAll()
            return
        }

        if var draft = activeDraft {
            draft.end = endNorm
            annotations.append(draft)
            redoStack.removeAll()
            activeDraft = nil
        }
    }

    private func applyCrop(_ normRect: CGRect) {
        // Bake current annotations before cropping so coordinates stay exact
        let baked = ScreenshotManager.renderAnnotatedImage(baseImage: currentImage, annotations: annotations)
        currentImage = ScreenshotManager.cropImage(baked, normalizedRect: normRect)
        annotations.removeAll()
        redoStack.removeAll()
        selectedAnnotationID = nil
        cropRectNorm = nil
        selectedTool = .arrow
        flashStatus("Cropped to \(pixelDimensionsText)")
    }

    private func commitPendingTextIfNeeded() {
        guard let pt = pendingTextPoint else { return }
        let trimmed = pendingTextValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let ann = ScreenshotAnnotation(
                tool: .text,
                colorID: selectedColorID,
                strokeWidth: strokeWidth,
                start: pt,
                end: pt,
                points: [],
                text: trimmed
            )
            annotations.append(ann)
            redoStack.removeAll()
        }
        pendingTextPoint = nil
        pendingTextValue = ""
    }

    private func deleteSelectedAnnotation() {
        guard let id = selectedAnnotationID else { return }
        annotations.removeAll { $0.id == id }
        selectedAnnotationID = nil
    }

    private func undo() {
        guard let last = annotations.popLast() else { return }
        redoStack.append(last)
        if last.tool == .counter && nextCounter > 1 { nextCounter -= 1 }
    }

    private func redo() {
        guard let item = redoStack.popLast() else { return }
        annotations.append(item)
        if item.tool == .counter { nextCounter += 1 }
    }

    private func flashStatus(_ msg: String) {
        statusBanner = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if statusBanner == msg { statusBanner = nil }
        }
    }

    private func runEditorOCR() {
        flashStatus("Extracting text…")
        let img = currentImage
        Task.detached(priority: .userInitiated) {
            let text = ScreenshotManager.recognizeText(in: img)
            await MainActor.run {
                if text.isEmpty {
                    flashStatus("No text detected")
                } else {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                    flashStatus("OCR copied \(text.count) chars")
                }
            }
        }
    }

    // MARK: - Keyboard Shortcuts

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window is ScreenshotEditorPanel else { return event }
            if pendingTextPoint != nil || isTextInputFocused || (event.window?.firstResponder is NSTextView) {
                if event.keyCode == 53 {
                    pendingTextPoint = nil
                    pendingTextValue = ""
                    return nil
                }
                return event
            }

            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard mods.isEmpty || mods == .shift else { return event }

            if event.keyCode == 53 {
                if cropRectNorm != nil {
                    cropRectNorm = nil
                    return nil
                }
                onClose()
                return nil
            }
            if event.keyCode == 36 {
                if selectedTool == .crop, let cr = cropRectNorm, cr.width > 0.03 && cr.height > 0.03 {
                    applyCrop(cr)
                } else {
                    copyNowAndClose()
                }
                return nil
            }
            if (event.keyCode == 51 || event.keyCode == 117), selectedAnnotationID != nil {
                deleteSelectedAnnotation()
                return nil
            }

            guard let ch = event.charactersIgnoringModifiers?.lowercased() else { return event }
            switch ch {
            case "v": selectedTool = .select; return nil
            case "c": selectedTool = .crop; return nil
            case "d", "p": selectedTool = .pen; return nil
            case "h": selectedTool = .highlighter; return nil
            case "a": selectedTool = .arrow; return nil
            case "r": selectedTool = .rectangle; return nil
            case "o": selectedTool = .circle; return nil
            case "t": selectedTool = .text; return nil
            case "g": selectedTool = .triangle; return nil
            case "b": selectedTool = .blur; return nil
            case "n": selectedTool = .counter; return nil
            case "[": strokeWidth = max(2, strokeWidth - 1); return nil
            case "]": strokeWidth = min(14, strokeWidth + 1); return nil
            case "1", "2", "3", "4", "5", "6", "7", "8":
                if let idx = Int(ch), idx >= 1, idx <= AnnotationColor.palette.count {
                    selectedColorID = AnnotationColor.palette[idx - 1].id
                    return nil
                }
            default:
                break
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
    }

    // MARK: - Drawing

    private func normalize(_ pt: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: min(1, max(0, pt.x / max(1, size.width))),
            y: min(1, max(0, pt.y / max(1, size.height)))
        )
    }

    private func aspectFitSize(imageSize: CGSize, in bounds: CGSize) -> CGSize {
        guard imageSize.width > 0 && imageSize.height > 0 else { return bounds }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        return CGSize(width: floor(imageSize.width * scale), height: floor(imageSize.height * scale))
    }

    private func drawCropOverlay(_ norm: CGRect, in ctx: inout GraphicsContext, size: CGSize) {
        let cropRect = CGRect(x: norm.minX * size.width, y: norm.minY * size.height, width: norm.width * size.width, height: norm.height * size.height)
        var outer = Path()
        outer.addRect(CGRect(origin: .zero, size: size))
        outer.addRect(cropRect)
        ctx.fill(outer, with: .color(.black.opacity(0.58)), style: FillStyle(eoFill: true))
        ctx.stroke(Path(cropRect), with: .color(.white), lineWidth: 1.5)
    }

    private func drawAnnotation(_ ann: ScreenshotAnnotation, in ctx: inout GraphicsContext, size: CGSize, isSelected: Bool) {
        let p1 = CGPoint(x: ann.start.x * size.width, y: ann.start.y * size.height)
        let p2 = CGPoint(x: ann.end.x * size.width, y: ann.end.y * size.height)
        let rect = CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
        let stroke = StrokeStyle(lineWidth: ann.strokeWidth, lineCap: .round, lineJoin: .round)

        switch ann.tool {
        case .select, .crop:
            return

        case .pen, .highlighter:
            guard ann.points.count >= 2 else { return }
            var path = Path()
            path.move(to: CGPoint(x: ann.points[0].x * size.width, y: ann.points[0].y * size.height))
            for pt in ann.points.dropFirst() {
                path.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
            }
            if ann.tool == .highlighter {
                let hlStroke = StrokeStyle(lineWidth: ann.strokeWidth * 4.2, lineCap: .round, lineJoin: .round)
                ctx.stroke(path, with: .color(ann.swiftUIColor.opacity(0.36)), style: hlStroke)
            } else {
                ctx.stroke(path, with: .color(ann.swiftUIColor), style: stroke)
            }

        case .rectangle:
            let path = Path(roundedRect: rect, cornerRadius: 5)
            if ann.filled { ctx.fill(path, with: .color(ann.swiftUIColor.opacity(0.28))) }
            ctx.stroke(path, with: .color(ann.swiftUIColor), style: stroke)

        case .circle:
            let path = Path(ellipseIn: rect)
            if ann.filled { ctx.fill(path, with: .color(ann.swiftUIColor.opacity(0.28))) }
            ctx.stroke(path, with: .color(ann.swiftUIColor), style: stroke)

        case .triangle:
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            if ann.filled { ctx.fill(path, with: .color(ann.swiftUIColor.opacity(0.28))) }
            ctx.stroke(path, with: .color(ann.swiftUIColor), style: stroke)

        case .arrow:
            let dx = p2.x - p1.x
            let dy = p2.y - p1.y
            guard hypot(dx, dy) > 2 else { return }
            let angle = atan2(dy, dx)
            let headLen = max(14.0, ann.strokeWidth * 3.8)
            let spread: CGFloat = .pi / 6.5

            let shaftEnd = CGPoint(x: p2.x - cos(angle) * headLen * 0.72, y: p2.y - sin(angle) * headLen * 0.72)
            var shaft = Path()
            shaft.move(to: p1)
            shaft.addLine(to: shaftEnd)
            ctx.stroke(shaft, with: .color(ann.swiftUIColor), style: stroke)

            var head = Path()
            head.move(to: p2)
            head.addLine(to: CGPoint(x: p2.x - headLen * cos(angle - spread), y: p2.y - headLen * sin(angle - spread)))
            head.addLine(to: CGPoint(x: p2.x - headLen * cos(angle + spread), y: p2.y - headLen * sin(angle + spread)))
            head.closeSubpath()
            ctx.fill(head, with: .color(ann.swiftUIColor))

        case .blur:
            let path = Path(roundedRect: rect, cornerRadius: 4)
            ctx.fill(path, with: .color(Color.black.opacity(0.55)))
            let cell: CGFloat = 10
            var gx = rect.minX
            var rowIdx = 0
            while gx < rect.maxX {
                var gy = rect.minY
                var colIdx = 0
                while gy < rect.maxY {
                    if (rowIdx + colIdx) % 2 == 0 {
                        let c = CGRect(x: gx, y: gy, width: min(cell, rect.maxX - gx), height: min(cell, rect.maxY - gy))
                        ctx.fill(Path(c), with: .color(.white.opacity(0.14)))
                    }
                    gy += cell
                    colIdx += 1
                }
                gx += cell
                rowIdx += 1
            }
            ctx.stroke(path, with: .color(Color.white.opacity(0.35)), style: StrokeStyle(lineWidth: 0.8, dash: [4, 3]))

        case .counter:
            let r = max(12.0, ann.strokeWidth * 2.8)
            let cRect = CGRect(x: p1.x - r, y: p1.y - r, width: r * 2, height: r * 2)
            ctx.fill(Path(ellipseIn: cRect), with: .color(ann.swiftUIColor))
            ctx.stroke(Path(ellipseIn: cRect), with: .color(.white.opacity(0.9)), lineWidth: 1.5)
            let num = Text("\(ann.counterNumber)")
                .font(.system(size: r * 1.15, weight: .bold))
                .foregroundStyle(ann.colorID == "white" ? .black : .white)
            ctx.draw(num, at: p1)

        case .text:
            let resolved = Text(ann.text)
                .font(.system(size: max(14, ann.strokeWidth * 3.4), weight: .semibold))
                .foregroundStyle(ann.swiftUIColor)
            ctx.draw(resolved, at: p1, anchor: .topLeading)
        }

        if isSelected {
            let b = ann.boundingNormRect
            let selRect = CGRect(x: b.minX * size.width - 4, y: b.minY * size.height - 4, width: b.width * size.width + 8, height: b.height * size.height + 8)
            ctx.stroke(Path(roundedRect: selRect, cornerRadius: 5), with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
        }
    }
}

// MARK: - Tool-Specific Canvas Cursors

private enum EditorCursors {
    static let pencil: NSCursor = makePencilCursor(isHighlighter: false)
    static let highlighter: NSCursor = makePencilCursor(isHighlighter: true)

    static func cursor(for tool: AnnotationTool) -> NSCursor {
        switch tool {
        case .select:
            return .arrow
        case .pen:
            return pencil
        case .highlighter:
            return highlighter
        case .text:
            return .iBeam
        case .crop, .arrow, .rectangle, .circle, .triangle, .blur, .counter:
            return .crosshair
        }
    }

    private static func makePencilCursor(isHighlighter: Bool) -> NSCursor {
        let size = NSSize(width: 24, height: 24)
        let tip = NSPoint(x: 2, y: 21)
        let img = NSImage(size: size, flipped: true) { _ in
            NSGraphicsContext.current?.imageInterpolation = .high

            if isHighlighter {
                // Angled chisel highlighter icon with nib at (2, 21)
                let body = NSBezierPath()
                body.move(to: NSPoint(x: 2.5, y: 20.5))
                body.line(to: NSPoint(x: 7.5, y: 19.5))
                body.line(to: NSPoint(x: 20.5, y: 6.5))
                body.line(to: NSPoint(x: 16.0, y: 2.0))
                body.line(to: NSPoint(x: 3.0, y: 15.0))
                body.close()

                // Crisp white halo for dark & light backgrounds
                NSColor.white.withAlphaComponent(0.95).setStroke()
                body.lineWidth = 2.6
                body.lineJoinStyle = .round
                body.stroke()

                NSColor(srgbRed: 0.98, green: 0.82, blue: 0.16, alpha: 1).setFill()
                body.fill()

                NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1).setStroke()
                body.lineWidth = 1.2
                body.stroke()

                // Chisel tip accent
                let nib = NSBezierPath()
                nib.move(to: NSPoint(x: 2.5, y: 20.5))
                nib.line(to: NSPoint(x: 6.2, y: 19.6))
                nib.line(to: NSPoint(x: 3.4, y: 16.8))
                nib.close()
                NSColor(srgbRed: 0.15, green: 0.15, blue: 0.18, alpha: 1).setFill()
                nib.fill()
            } else {
                // Crisp angled pencil with graphite tip at (2, 21)
                let outline = NSBezierPath()
                outline.move(to: NSPoint(x: 2.0, y: 21.0))
                outline.line(to: NSPoint(x: 7.4, y: 19.4))
                outline.line(to: NSPoint(x: 20.6, y: 6.2))
                outline.line(to: NSPoint(x: 16.8, y: 2.4))
                outline.line(to: NSPoint(x: 3.6, y: 15.6))
                outline.close()

                // Outer white halo so pencil pops over dark screenshots
                NSColor.white.withAlphaComponent(0.96).setStroke()
                outline.lineWidth = 2.6
                outline.lineJoinStyle = .round
                outline.stroke()

                // Dark graphite body fill
                NSColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 1).setFill()
                outline.fill()

                // Inner shaft highlight
                let shaft = NSBezierPath()
                shaft.move(to: NSPoint(x: 7.2, y: 17.5))
                shaft.line(to: NSPoint(x: 17.2, y: 7.5))
                shaft.line(to: NSPoint(x: 15.5, y: 5.8))
                shaft.line(to: NSPoint(x: 5.5, y: 15.8))
                shaft.close()
                NSColor(srgbRed: 0.94, green: 0.95, blue: 0.98, alpha: 0.92).setFill()
                shaft.fill()

                // Eraser cap
                let cap = NSBezierPath()
                cap.move(to: NSPoint(x: 18.2, y: 6.6))
                cap.line(to: NSPoint(x: 19.8, y: 5.0))
                cap.line(to: NSPoint(x: 17.4, y: 2.6))
                cap.line(to: NSPoint(x: 15.8, y: 4.2))
                cap.close()
                NSColor(srgbRed: 0.96, green: 0.42, blue: 0.42, alpha: 1).setFill()
                cap.fill()

                // Crisp dark outer stroke
                NSColor(srgbRed: 0.10, green: 0.10, blue: 0.12, alpha: 1).setStroke()
                outline.lineWidth = 1.15
                outline.lineJoinStyle = .round
                outline.stroke()
            }
            return true
        }
        return NSCursor(image: img, hotSpot: tip)
    }
}

private struct CanvasCursorView: NSViewRepresentable {
    let cursor: NSCursor

    func makeNSView(context: Context) -> CanvasCursorNSView {
        let v = CanvasCursorNSView()
        v.cursor = cursor
        return v
    }

    func updateNSView(_ nsView: CanvasCursorNSView, context: Context) {
        guard nsView.cursor !== cursor else { return }
        nsView.cursor = cursor
        nsView.window?.invalidateCursorRects(for: nsView)
        if let win = nsView.window {
            let pt = nsView.convert(win.mouseLocationOutsideOfEventStream, from: nil)
            if nsView.bounds.contains(pt) {
                cursor.set()
            }
        }
    }
}

private final class CanvasCursorNSView: NSView {
    var cursor: NSCursor = .arrow

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
