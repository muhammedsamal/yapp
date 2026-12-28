import AppKit
import SwiftUI

enum LauncherGlassStyle: String, CaseIterable, Identifiable {
    case regular = "Liquid Glass"
    case clear = "Clear Glass"

    var id: String { rawValue }
}

enum LauncherAppearanceMode: String, CaseIterable, Identifiable {
    case auto = "Auto"
    case dark = "Dark"
    case light = "Light"

    var id: String { rawValue }

    var nsAppearance: NSAppearance? {
        switch self {
        case .auto: return nil
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

/// Floating macOS Tahoe Liquid Glass panel (`NSGlassEffectView` with crisp fluorescent specular edges and zero corner artifacts).
final class LauncherPanel: NSPanel {
    var onDismiss: (() -> Void)?
    var shouldKeepVisibleOnResign: (() -> Bool)?
    private var glassSurface: AnyObject?

    private static let contentWidth: CGFloat = 750
    private static let contentHeight: CGFloat = 474
    private static let shadowInset: CGFloat = 56
    private static let radius: CGFloat = 24

    init<Content: View>(rootView: Content) {
        let totalW = Self.contentWidth + Self.shadowInset * 2
        let totalH = Self.contentHeight + Self.shadowInset * 2

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: totalW, height: totalH),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        animationBehavior = .none

        let container = NSView(frame: NSRect(x: 0, y: 0, width: totalW, height: totalH))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor

        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.cornerRadius = Self.radius
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true

        let innerFrame = NSRect(
            x: Self.shadowInset,
            y: Self.shadowInset,
            width: Self.contentWidth,
            height: Self.contentHeight
        )

        let surfaceView: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: innerFrame)
            glass.style = .clear
            glass.cornerRadius = Self.radius
            glass.tintColor = nil
            glass.contentView = hosting
            self.glassSurface = glass
            surfaceView = glass
        } else {
            let visualEffect = NSVisualEffectView(frame: innerFrame)
            visualEffect.material = .hudWindow
            visualEffect.blendingMode = .behindWindow
            visualEffect.state = .active
            visualEffect.wantsLayer = true
            visualEffect.layer?.cornerRadius = Self.radius
            visualEffect.layer?.cornerCurve = .continuous
            visualEffect.layer?.masksToBounds = true
            visualEffect.layer?.borderWidth = 0.75
            visualEffect.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

            hosting.translatesAutoresizingMaskIntoConstraints = false
            visualEffect.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: visualEffect.topAnchor),
                hosting.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor)
            ])
            surfaceView = visualEffect
        }

        let shadowHost = NSView(frame: innerFrame)
        shadowHost.wantsLayer = true
        shadowHost.layer?.backgroundColor = NSColor.clear.cgColor
        shadowHost.layer?.masksToBounds = false
        shadowHost.layer?.shadowColor = NSColor.black.cgColor
        shadowHost.layer?.shadowOpacity = 0.42
        shadowHost.layer?.shadowRadius = 16
        shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -8)
        shadowHost.layer?.shadowPath = CGPath(
            roundedRect: shadowHost.bounds,
            cornerWidth: Self.radius,
            cornerHeight: Self.radius,
            transform: nil
        )
        surfaceView.frame = shadowHost.bounds
        surfaceView.autoresizingMask = [.width, .height]
        shadowHost.addSubview(surfaceView)
        container.addSubview(shadowHost)

        contentView = container
    }

    func applyGlassStyle(_ style: LauncherGlassStyle, appearance mode: LauncherAppearanceMode) {
        self.appearance = mode.nsAppearance
        if #available(macOS 26.0, *), let glass = glassSurface as? NSGlassEffectView {
            glass.tintColor = nil
            switch style {
            case .regular:
                glass.style = .regular
            case .clear:
                glass.style = .clear
            }
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        if shouldKeepVisibleOnResign?() == true { return }
        if attachedSheet == nil && isVisible {
            onDismiss?()
        }
    }

    func positionOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        guard let screen else { return }
        let sf = screen.visibleFrame

        let x = sf.midX - frame.width / 2
        let y = sf.midY - frame.height / 2
        setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }

    /// Explicitly assigns AppKit first responder to the search `NSTextField` so typing works
    /// immediately on every open without clicking (avoids `.nonactivatingPanel` + `@FocusState` desync).
    func focusSearchField() {
        guard let root = contentView else { return }
        if let field = Self.findEditableTextField(in: root) {
            if firstResponder !== field.currentEditor() {
                makeFirstResponder(field)
            }
            if let editor = firstResponder as? NSTextView {
                let len = (editor.string as NSString).length
                editor.setSelectedRange(NSRange(location: len, length: 0))
            }
        }
    }

    private static func findEditableTextField(in view: NSView) -> NSTextField? {
        if let tf = view as? NSTextField, tf.isEditable, tf.isEnabled, !tf.isHiddenOrHasHiddenAncestor {
            return tf
        }
        for sub in view.subviews {
            if let found = findEditableTextField(in: sub) {
                return found
            }
        }
        return nil
    }
}
