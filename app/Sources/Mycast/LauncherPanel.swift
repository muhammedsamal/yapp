import AppKit
import SwiftUI

/// Floating 1:1 Raycast Tahoe Liquid Glass panel (`NSGlassEffectView` with zero corner artifacts).
final class LauncherPanel: NSPanel {
    var onDismiss: (() -> Void)?
    var shouldKeepVisibleOnResign: (() -> Bool)?

    private static let contentWidth: CGFloat = 750
    private static let contentHeight: CGFloat = 474
    private static let shadowInset: CGFloat = 24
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
            glass.style = .regular
            glass.cornerRadius = Self.radius
            glass.tintColor = NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return isDark
                    ? NSColor(srgbRed: 0.075, green: 0.075, blue: 0.082, alpha: 0.78)
                    : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 0.78)
            }
            glass.contentView = hosting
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
        shadowHost.shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 24
            s.shadowOffset = NSSize(width: 0, height: -10)
            s.shadowColor = NSColor.black.withAlphaComponent(0.48)
            return s
        }()
        surfaceView.frame = shadowHost.bounds
        surfaceView.autoresizingMask = [.width, .height]
        shadowHost.addSubview(surfaceView)
        container.addSubview(shadowHost)

        contentView = container
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        if shouldKeepVisibleOnResign?() == true { return }
        if attachedSheet == nil && isVisible {
            saveCurrentPosition()
            onDismiss?()
        }
    }

    func saveCurrentPosition() {
        guard let screen = self.screen ?? NSScreen.main else { return }
        RaycastImporter.saveWindowOrigin(frame.origin, for: screen)
    }

    func positionOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        guard let screen else { return }
        let sf = screen.visibleFrame

        if let saved = RaycastImporter.savedWindowOrigin(for: screen) {
            let clampedX = min(max(saved.x, sf.minX), sf.maxX - frame.width)
            let clampedY = min(max(saved.y - frame.height, sf.minY), sf.maxY - frame.height)
            let directY = min(max(saved.y, sf.minY), sf.maxY - frame.height)
            let finalY = (saved.y + frame.height > sf.maxY) ? clampedY : directY
            setFrameOrigin(NSPoint(x: round(clampedX), y: round(finalY)))
            return
        }

        let x = sf.midX - frame.width / 2
        let y = sf.maxY - frame.height - max(60, sf.height * 0.12)
        setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }
}
