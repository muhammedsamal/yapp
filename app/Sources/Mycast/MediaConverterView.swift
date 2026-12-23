import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Native Liquid Glass Media Converter view inside Mycast (inspired by leandro.maia/media-converter).
struct MediaConverterView: View {
    @ObservedObject var converter: MediaConverter
    var onBack: () -> Void
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 10) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary.opacity(0.85))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)

                Text("Convert Media")
                    .font(.system(size: 16.5, weight: .semibold))

                Spacer()

                SmallGlassButton("Finder Selection", icon: "folder") {
                    converter.loadFinderSelection()
                }
                SmallGlassButton("Choose Files…", icon: "plus") {
                    converter.pickFilesInteractive()
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.75)

            HStack(spacing: 0) {
                leftFilesAndPresets
                    .frame(width: 295)

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 0.75)
                    .padding(.vertical, 8)

                rightOptionsPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.accentColor, lineWidth: 2)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            if converter.files.isEmpty {
                converter.loadFinderSelection()
            }
        }
    }

    private var leftFilesAndPresets: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Files (\(converter.files.count))")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary.opacity(0.75))
                    Spacer()
                    if !converter.files.isEmpty {
                        Button("Clear") { converter.clearFiles() }
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)

                if converter.files.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 20, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("Drop media files here\nor click Choose Files")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 0.8, dash: [4]))
                            .foregroundStyle(Color.white.opacity(0.14))
                    )
                    .onTapGesture { converter.pickFilesInteractive() }
                } else {
                    VStack(spacing: 3) {
                        ForEach(converter.files) { item in
                            HStack(spacing: 8) {
                                Image(systemName: iconFor(item.kind))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.url.lastPathComponent)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text("\(item.kind.rawValue) · \(item.sizeText)")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                Button {
                                    converter.removeFile(item)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }

                Text("Presets")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.75))
                    .padding(.horizontal, 6)
                    .padding(.top, 4)

                VStack(spacing: 3) {
                    ForEach(MediaConverter.presets) { preset in
                        Button {
                            converter.applyPreset(preset)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: iconFor(preset.kind))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(preset.name)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.primary.opacity(0.92))
                                    Text(preset.subtitle)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(12)
        }
        .scrollIndicators(.hidden)
    }

    private var rightOptionsPane: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    // Format picker
                    optionRow("Output Format") {
                        Picker("", selection: $converter.outputFormat) {
                            ForEach(converter.availableFormats) { fmt in
                                Text(fmt.label).tag(fmt)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 150)
                    }

                    if converter.primaryKind == .image {
                        optionRow("Quality (\(converter.imageQuality)%)") {
                            Slider(value: Binding(
                                get: { Double(converter.imageQuality) },
                                set: { converter.imageQuality = Int($0) }
                            ), in: 10...100, step: 5)
                            .frame(width: 140)
                        }
                        optionRow("Max Width") {
                            Picker("", selection: $converter.maxWidth) {
                                Text("Original").tag(0)
                                Text("1920 px").tag(1920)
                                Text("1280 px").tag(1280)
                                Text("800 px").tag(800)
                            }
                            .labelsHidden()
                            .frame(width: 120)
                        }
                    } else if converter.primaryKind == .video {
                        if [.mp4H264, .mp4HEVC, .mov, .webm, .mkv].contains(converter.outputFormat) {
                            optionRow("Video Quality") {
                                Picker("", selection: $converter.videoQuality) {
                                    Text("High").tag("High")
                                    Text("Balanced").tag("Balanced")
                                    Text("Compact").tag("Compact")
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 210)
                            }
                        }
                        optionRow("Resolution / Width") {
                            Picker("", selection: $converter.maxWidth) {
                                Text("Original").tag(0)
                                Text("1080p (1920)").tag(1920)
                                Text("720p (1280)").tag(1280)
                                Text("480p (854)").tag(854)
                            }
                            .labelsHidden()
                            .frame(width: 140)
                        }
                        optionRow("Speed") {
                            Picker("", selection: $converter.speedMultiplier) {
                                Text("0.5×").tag(0.5)
                                Text("1×").tag(1.0)
                                Text("1.5×").tag(1.5)
                                Text("2×").tag(2.0)
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 190)
                        }
                        optionRow("Trim (Start / End)") {
                            HStack(spacing: 6) {
                                TextField("00:00", text: $converter.trimStart)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 68)
                                TextField("00:10", text: $converter.trimEnd)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 68)
                            }
                        }
                        optionRow("Mute Audio") {
                            Toggle("", isOn: $converter.muteAudio)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                    }

                    if converter.primaryKind == .audio || [.mp3, .m4a, .wav, .flac, .ogg, .opus].contains(converter.outputFormat) {
                        optionRow("Audio Bitrate") {
                            Picker("", selection: $converter.audioBitrate) {
                                Text("96k").tag("96k")
                                Text("128k").tag("128k")
                                Text("192k").tag("192k")
                                Text("320k").tag("320k")
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 210)
                        }
                        optionRow("Normalize Loudness") {
                            Toggle("", isOn: $converter.normalizeLoudness)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                    }

                    optionRow("Strip Metadata (EXIF/GPS)") {
                        Toggle("", isOn: $converter.stripMetadata)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
                .padding(14)
            }
            .scrollIndicators(.hidden)

            // Bottom action bar
            HStack(spacing: 10) {
                if converter.isConverting {
                    ProgressView()
                        .controlSize(.small)
                    Text(converter.progressText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let err = converter.errorMessage {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                } else if !converter.outputs.isEmpty {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(converter.progressText)
                        .font(.system(size: 12, weight: .medium))
                    SmallGlassButton("Reveal in Finder", icon: "magnifyingglass") {
                        converter.revealOutputsInFinder()
                    }
                }

                Spacer()

                Button {
                    converter.convertAll()
                } label: {
                    Text(converter.isConverting ? "Converting…" : "Convert")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(
                            converter.files.isEmpty || converter.isConverting
                                ? Color.white.opacity(0.12)
                                : Color.accentColor.opacity(0.85),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(converter.files.isEmpty || converter.isConverting)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.03))
        }
    }

    private func optionRow<Content: View>(_ label: String, @ViewBuilder control: () -> Content) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundStyle(.primary.opacity(0.88))
            Spacer()
            control()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func iconFor(_ kind: MediaKind) -> String {
        switch kind {
        case .image: return "photo"
        case .video: return "film"
        case .audio: return "waveform"
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var matched = false
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            matched = true
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    Task { @MainActor in converter.addFiles([url]) }
                } else if let url = item as? URL {
                    Task { @MainActor in converter.addFiles([url]) }
                }
            }
        }
        return matched
    }
}

private struct SmallGlassButton: View {
    let title: String
    let icon: String
    let action: () -> Void
    @State private var hovered = false

    init(_ title: String, icon: String, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(.primary.opacity(0.9))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.white.opacity(hovered ? 0.14 : 0.08), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
