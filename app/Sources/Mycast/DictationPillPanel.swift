import AppKit
import SwiftUI

/// Ultra-minimal floating Liquid Glass waveform pill (MyVoice) anchored in the bottom-left corner.
/// Non-activating so the active input box never loses cursor focus.
final class DictationPillPanel: NSPanel {
    private static let pillW: CGFloat = 76
    private static let pillH: CGFloat = 28
    private static let pad: CGFloat = 10

    init(manager: DictationManager) {
        let totalW = Self.pillW + Self.pad * 2
        let totalH = Self.pillH + Self.pad * 2

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: totalW, height: totalH),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        animationBehavior = .none
        isMovableByWindowBackground = true

        let container = NSView(frame: NSRect(x: 0, y: 0, width: totalW, height: totalH))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor

        let hosting = NSHostingView(rootView: DictationPillView(manager: manager))
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.cornerRadius = Self.pillH / 2
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true

        let innerFrame = NSRect(x: Self.pad, y: Self.pad, width: Self.pillW, height: Self.pillH)
        let surface: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: innerFrame)
            glass.style = .regular
            glass.cornerRadius = Self.pillH / 2
            glass.tintColor = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 0.82)
            glass.contentView = hosting
            surface = glass
        } else {
            let vfx = NSVisualEffectView(frame: innerFrame)
            vfx.material = .hudWindow
            vfx.blendingMode = .behindWindow
            vfx.state = .active
            vfx.wantsLayer = true
            vfx.layer?.cornerRadius = Self.pillH / 2
            vfx.layer?.masksToBounds = true
            hosting.frame = vfx.bounds
            hosting.autoresizingMask = [.width, .height]
            vfx.addSubview(hosting)
            surface = vfx
        }

        let shadowHost = NSView(frame: innerFrame)
        shadowHost.wantsLayer = true
        shadowHost.layer?.backgroundColor = NSColor.clear.cgColor
        shadowHost.shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 10
            s.shadowOffset = NSSize(width: 0, height: -3)
            s.shadowColor = NSColor.black.withAlphaComponent(0.4)
            return s
        }()
        surface.frame = shadowHost.bounds
        surface.autoresizingMask = [.width, .height]
        shadowHost.addSubview(surface)
        container.addSubview(shadowHost)
        contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func showPill() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        if let sf = screen?.visibleFrame {
            let x = sf.minX + 12 - Self.pad
            let y = sf.minY + 12 - Self.pad
            setFrameOrigin(NSPoint(x: round(x), y: round(y)))
        }
        orderFrontRegardless()
    }

    func hidePill() {
        orderOut(nil)
    }
}

private struct DictationPillView: View {
    @ObservedObject var manager: DictationManager

    var body: some View {
        ZStack {
            switch manager.state {
            case .idle:
                EmptyView()

            case .recording:
                HStack(alignment: .center, spacing: 3) {
                    ForEach(Array(manager.levels.enumerated()), id: \.offset) { _, lvl in
                        Capsule()
                            .fill(Color.white.opacity(0.92))
                            .frame(width: 2.5, height: max(3.5, lvl * 15))
                    }
                }
                .animation(.linear(duration: 0.06), value: manager.levels)

            case .transcribing:
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.65)

            case .copied:
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.green)

            case .error:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }
        }
        .frame(width: 76, height: 28)
        .preferredColorScheme(.dark)
    }
}
