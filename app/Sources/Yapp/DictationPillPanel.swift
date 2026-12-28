import AppKit
import SwiftUI

/// Floating Liquid Glass live-transcription card (MyVoice) anchored in the bottom-left corner.
/// Wraps text naturally and grows upward from the bottom-left as you speak so the entire transcript stays visible.
final class DictationPillPanel: NSPanel {
    private static let panelW: CGFloat = 390
    private static let panelH: CGFloat = 280
    private static let pad: CGFloat = 10

    init(manager: DictationManager) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelW, height: Self.panelH),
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
        ignoresMouseEvents = true

        let hosting = NSHostingView(rootView: DictationPillView(manager: manager))
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.frame = NSRect(x: 0, y: 0, width: Self.panelW, height: Self.panelH)
        contentView = hosting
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
    @State private var textHeight: CGFloat = 18

    private static let maxTextWidth: CGFloat = 320
    private static let maxTextHeight: CGFloat = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                if manager.state != .idle {
                    cardContent
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomLeading)))
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, 10)
        .padding(.bottom, 10)
        .frame(width: 390, height: 280, alignment: .bottomLeading)
        .animation(.easeOut(duration: 0.14), value: textHeight)
        .animation(.easeOut(duration: 0.16), value: manager.state)
        .onChange(of: manager.liveTranscript.isEmpty) { _, isEmpty in
            if isEmpty { textHeight = 18 }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var cardContent: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        let inner = HStack(alignment: .top, spacing: 8) {
            switch manager.state {
            case .idle:
                EmptyView()

            case .recording:
                Circle()
                    .fill(manager.isSpeaking ? Color(red: 0.35, green: 0.90, blue: 0.56) : Color.white.opacity(0.45))
                    .frame(width: 6.5, height: 6.5)
                    .scaleEffect(manager.isSpeaking ? 1.2 : 0.9)
                    .padding(.top, 5)
                    .animation(.easeInOut(duration: 0.18), value: manager.isSpeaking)

                if manager.liveTranscript.isEmpty {
                    Text("Listening…")
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                } else {
                    transcriptTextView(manager.liveTranscript, opacity: 0.94)
                }

            case .transcribing:
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.65)
                    .frame(width: 12, height: 12)
                    .padding(.top, 2)
                if !manager.liveTranscript.isEmpty {
                    transcriptTextView(manager.liveTranscript, opacity: 0.78)
                }

            case .copied:
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 0.35, green: 0.90, blue: 0.56))
                    .padding(.top, 3)
                if !manager.liveTranscript.isEmpty {
                    transcriptTextView(manager.liveTranscript, opacity: 0.88)
                }

            case .error(let msg):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .padding(.top, 2)
                Text(msg)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.white.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 360, alignment: .leading)

        if #available(macOS 26.0, *) {
            inner
                .background(Color.black.opacity(0.36), in: shape)
                .glassEffect(.regular, in: shape)
                .shadow(color: .black.opacity(0.40), radius: 12, y: 4)
        } else {
            inner
                .background(.ultraThickMaterial, in: shape)
                .overlay(shape.stroke(Color.white.opacity(0.16), lineWidth: 0.6))
                .shadow(color: .black.opacity(0.40), radius: 12, y: 4)
        }
    }

    @ViewBuilder
    private func transcriptTextView(_ text: String, opacity: Double) -> some View {
        let clampedHeight = min(max(textHeight, 18), Self.maxTextHeight)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(text)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineSpacing(2.5)
                        .foregroundStyle(.white.opacity(opacity))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: Self.maxTextWidth, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { geo in
                            ceil(geo.size.height)
                        } action: { newHeight in
                            if abs(newHeight - textHeight) >= 1 {
                                textHeight = newHeight
                            }
                        }
                    Color.clear.frame(height: 1).id("dictation-bottom")
                }
                .frame(maxWidth: Self.maxTextWidth, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .scrollDisabled(textHeight <= Self.maxTextHeight)
            .frame(maxWidth: Self.maxTextWidth, alignment: .leading)
            .frame(height: clampedHeight, alignment: .top)
            .onChange(of: text) { _, _ in
                if textHeight > Self.maxTextHeight {
                    proxy.scrollTo("dictation-bottom", anchor: .bottom)
                }
            }
            .onChange(of: textHeight) { _, h in
                if h > Self.maxTextHeight {
                    proxy.scrollTo("dictation-bottom", anchor: .bottom)
                }
            }
        }
    }
}
