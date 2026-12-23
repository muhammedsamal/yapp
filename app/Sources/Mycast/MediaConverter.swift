import AppKit
import Foundation

enum MediaKind: String {
    case image = "Image"
    case video = "Video"
    case audio = "Audio"

    static func detect(url: URL) -> MediaKind? {
        switch url.pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "bmp", "avif":
            return .image
        case "mp4", "mov", "mkv", "webm", "avi", "m4v", "flv", "wmv", "ts", "gif":
            return .video
        case "mp3", "wav", "flac", "m4a", "aac", "ogg", "opus", "aiff", "aif", "wma":
            return .audio
        default:
            return nil
        }
    }
}

enum MediaOutputFormat: String, CaseIterable, Identifiable {
    // Image
    case jpg = "jpg"
    case png = "png"
    case webp = "webp"
    case heic = "heic"
    case tiff = "tiff"
    // Video
    case mp4H264 = "mp4"
    case mp4HEVC = "mp4_hevc"
    case mov = "mov"
    case webm = "webm"
    case mkv = "mkv"
    case gif = "gif"
    // Audio
    case mp3 = "mp3"
    case m4a = "m4a"
    case wav = "wav"
    case flac = "flac"
    case ogg = "ogg"
    case opus = "opus"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .jpg: return "JPG"
        case .png: return "PNG"
        case .webp: return "WebP"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        case .mp4H264: return "MP4 (H.264)"
        case .mp4HEVC: return "MP4 (HEVC)"
        case .mov: return "MOV"
        case .webm: return "WebM"
        case .mkv: return "MKV"
        case .gif: return "Animated GIF"
        case .mp3: return "MP3"
        case .m4a: return "M4A (AAC)"
        case .wav: return "WAV"
        case .flac: return "FLAC"
        case .ogg: return "OGG"
        case .opus: return "OPUS"
        }
    }

    var fileExtension: String {
        switch self {
        case .mp4HEVC: return "mp4"
        default: return rawValue
        }
    }

    static func formats(for kind: MediaKind) -> [MediaOutputFormat] {
        switch kind {
        case .image: return [.webp, .jpg, .png, .heic, .tiff]
        case .video: return [.mp4H264, .mp4HEVC, .mov, .webm, .mkv, .gif, .mp3, .m4a, .wav]
        case .audio: return [.mp3, .m4a, .wav, .flac, .ogg, .opus]
        }
    }
}

struct MediaPreset: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let kind: MediaKind
    let format: MediaOutputFormat
    let quality: Int
    let scaleWidth: Int
    let audioBitrate: String
    let stripMetadata: Bool
    let normalizeAudio: Bool
}

struct MediaConversionItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let kind: MediaKind
    let sizeText: String
}

/// Native FFmpeg + sips media conversion engine (zero shell interpolation, Apple Silicon hardware accel).
@MainActor
final class MediaConverter: ObservableObject {
    @Published var files: [MediaConversionItem] = []
    @Published var outputFormat: MediaOutputFormat = .mp4H264
    @Published var imageQuality: Int = 82
    @Published var videoQuality: String = "Balanced" // High / Balanced / Compact
    @Published var maxWidth: Int = 0                 // 0 = Original
    @Published var audioBitrate: String = "192k"
    @Published var speedMultiplier: Double = 1.0
    @Published var trimStart: String = ""
    @Published var trimEnd: String = ""
    @Published var stripMetadata: Bool = false
    @Published var muteAudio: Bool = false
    @Published var normalizeLoudness: Bool = false

    @Published var isConverting: Bool = false
    @Published var progressText: String = ""
    @Published var outputs: [URL] = []
    @Published var errorMessage: String?

    static let presets: [MediaPreset] = [
        MediaPreset(id: "web-img", name: "Web Image", subtitle: "WebP 80% · strip EXIF", kind: .image, format: .webp, quality: 80, scaleWidth: 1920, audioBitrate: "192k", stripMetadata: true, normalizeAudio: false),
        MediaPreset(id: "wa-vid", name: "WhatsApp / Email Video", subtitle: "MP4 H.264 · 720p Compact", kind: .video, format: .mp4H264, quality: 70, scaleWidth: 1280, audioBitrate: "128k", stripMetadata: true, normalizeAudio: false),
        MediaPreset(id: "hq-gif", name: "High-Quality GIF", subtitle: "15fps · Palette optimized", kind: .video, format: .gif, quality: 80, scaleWidth: 720, audioBitrate: "128k", stripMetadata: true, normalizeAudio: false),
        MediaPreset(id: "podcast", name: "Extract / Podcast MP3", subtitle: "MP3 192k · Normalize", kind: .audio, format: .mp3, quality: 80, scaleWidth: 0, audioBitrate: "192k", stripMetadata: false, normalizeAudio: true),
        MediaPreset(id: "voicememo", name: "Voice Memo", subtitle: "M4A 96k · Compact", kind: .audio, format: .m4a, quality: 80, scaleWidth: 0, audioBitrate: "96k", stripMetadata: false, normalizeAudio: true),
        MediaPreset(id: "lossless", name: "Lossless Audio", subtitle: "FLAC", kind: .audio, format: .flac, quality: 100, scaleWidth: 0, audioBitrate: "320k", stripMetadata: false, normalizeAudio: false),
    ]

    var primaryKind: MediaKind {
        files.first?.kind ?? .video
    }

    var availableFormats: [MediaOutputFormat] {
        MediaOutputFormat.formats(for: primaryKind)
    }

    var ffmpegPath: String {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) ?? "/opt/homebrew/bin/ffmpeg"
    }

    var isFFmpegInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: ffmpegPath)
    }

    func addFiles(_ urls: [URL]) {
        errorMessage = nil
        outputs = []
        let existing = Set(files.map(\.url))
        for url in urls where !existing.contains(url) {
            guard let kind = MediaKind.detect(url: url) else { continue }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            files.append(MediaConversionItem(url: url, kind: kind, sizeText: Self.formatBytes(size)))
        }
        syncDefaultFormatForCurrentKind()
    }

    func removeFile(_ item: MediaConversionItem) {
        files.removeAll { $0.id == item.id }
        syncDefaultFormatForCurrentKind()
    }

    func clearFiles() {
        files.removeAll()
        outputs.removeAll()
        errorMessage = nil
        progressText = ""
    }

    func pickFilesInteractive() {
        let panel = NSOpenPanel()
        panel.title = "Choose Media Files to Convert"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK else { return }
        addFiles(panel.urls)
    }

    /// Grab currently selected files in Finder via AppleScript (graceful no-op if Finder isn't selecting media).
    func loadFinderSelection() {
        let script = """
        tell application "Finder"
            set sel to selection as alias list
            set out to ""
            repeat with f in sel
                set out to out & POSIX path of f & linefeed
            end repeat
            return out
        end tell
        """
        var err: NSDictionary?
        guard let appleScript = NSAppleScript(source: script),
              let result = appleScript.executeAndReturnError(&err).stringValue else {
            return
        }
        let urls = result
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: $0) }
        if !urls.isEmpty {
            addFiles(urls)
        }
    }

    func applyPreset(_ preset: MediaPreset) {
        outputFormat = preset.format
        imageQuality = preset.quality
        maxWidth = preset.scaleWidth
        audioBitrate = preset.audioBitrate
        stripMetadata = preset.stripMetadata
        normalizeLoudness = preset.normalizeAudio
        videoQuality = (preset.id == "wa-vid") ? "Compact" : "Balanced"
    }

    private func syncDefaultFormatForCurrentKind() {
        let valid = availableFormats
        if !valid.contains(outputFormat), let first = valid.first {
            outputFormat = first
        }
    }

    func convertAll() {
        guard !files.isEmpty, !isConverting else { return }
        guard isFFmpegInstalled || (primaryKind == .image && outputFormat == .heic) else {
            errorMessage = "ffmpeg not found at /opt/homebrew/bin/ffmpeg"
            return
        }

        isConverting = true
        errorMessage = nil
        outputs = []

        let items = files
        let cfg = ConversionConfig(
            ffmpeg: ffmpegPath,
            format: outputFormat,
            imageQuality: imageQuality,
            videoQuality: videoQuality,
            maxWidth: maxWidth,
            audioBitrate: audioBitrate,
            speed: speedMultiplier,
            trimStart: trimStart.trimmingCharacters(in: .whitespaces),
            trimEnd: trimEnd.trimmingCharacters(in: .whitespaces),
            stripMetadata: stripMetadata,
            muteAudio: muteAudio,
            normalizeLoudness: normalizeLoudness
        )

        Task.detached(priority: .userInitiated) { [weak self] in
            var produced: [URL] = []
            var firstErr: String?

            for (idx, item) in items.enumerated() {
                await MainActor.run { [weak self] in
                    self?.progressText = "Converting \(idx + 1)/\(items.count): \(item.url.lastPathComponent)…"
                }
                let outURL = Self.uniqueOutputURL(for: item.url, ext: cfg.format.fileExtension)
                let res = Self.runConversion(input: item.url, inputKind: item.kind, output: outURL, cfg: cfg)
                switch res {
                case .success(let url):
                    produced.append(url)
                case .failure(let err):
                    if firstErr == nil { firstErr = err.localizedDescription }
                }
            }

            let finalOutputs = produced
            let finalErr = firstErr
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isConverting = false
                self.outputs = finalOutputs
                if let err = finalErr {
                    self.errorMessage = err
                    self.progressText = ""
                } else {
                    self.progressText = "Converted \(finalOutputs.count) file\(finalOutputs.count == 1 ? "" : "s")"
                }
            }
        }
    }

    func revealOutputsInFinder() {
        guard !outputs.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(outputs)
    }

    private struct ConversionConfig {
        let ffmpeg: String
        let format: MediaOutputFormat
        let imageQuality: Int
        let videoQuality: String
        let maxWidth: Int
        let audioBitrate: String
        let speed: Double
        let trimStart: String
        let trimEnd: String
        let stripMetadata: Bool
        let muteAudio: Bool
        let normalizeLoudness: Bool
    }

    private nonisolated static func uniqueOutputURL(for input: URL, ext: String) -> URL {
        let dir = input.deletingLastPathComponent()
        let stem = input.deletingPathExtension().lastPathComponent
        var candidate = dir.appendingPathComponent("\(stem).\(ext)")
        if candidate.standardizedFileURL == input.standardizedFileURL || FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem)_converted.\(ext)")
        }
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem)_converted_\(n).\(ext)")
            n += 1
        }
        return candidate
    }

    private nonisolated static func runConversion(
        input: URL,
        inputKind: MediaKind,
        output: URL,
        cfg: ConversionConfig
    ) -> Result<URL, NSError> {
        // Use macOS native sips for HEIC output (built-in hardware Apple HEIF encoder)
        if cfg.format == .heic {
            var args = ["-s", "format", "heic", "-s", "formatOptions", "\(cfg.imageQuality)"]
            if cfg.maxWidth > 0 {
                args += ["--resampleWidth", "\(cfg.maxWidth)"]
            }
            args += [input.path, "--out", output.path]
            return execProcess("/usr/bin/sips", args: args, expectedOutput: output)
        }

        var args: [String] = ["-y", "-hide_banner", "-loglevel", "error"]

        if !cfg.trimStart.isEmpty {
            args += ["-ss", cfg.trimStart]
        }
        if !cfg.trimEnd.isEmpty {
            args += ["-to", cfg.trimEnd]
        }

        args += ["-i", input.path]

        if cfg.stripMetadata {
            args += ["-map_metadata", "-1"]
        }

        switch cfg.format {
        case .jpg, .png, .webp, .tiff, .heic:
            if cfg.maxWidth > 0 {
                args += ["-vf", "scale='min(\(cfg.maxWidth),iw)':-2"]
            }
            if cfg.format == .webp {
                args += ["-c:v", "libwebp", "-quality", "\(cfg.imageQuality)"]
            } else if cfg.format == .jpg {
                let q = max(2, min(31, Int(round(Double(100 - cfg.imageQuality) * 0.29)) + 2))
                args += ["-q:v", "\(q)"]
            }
            args += ["-frames:v", "1"]

        case .gif:
            let w = cfg.maxWidth > 0 ? cfg.maxWidth : 640
            let speedExpr = cfg.speed != 1.0 ? "setpts=\(String(format: "%.3f", 1.0 / cfg.speed))*PTS," : ""
            let filter = "\(speedExpr)fps=15,scale='min(\(w),iw)':-1:flags=lanczos,split[s0][s1];[s0]palettegen[p];[s1][p]paletteuse"
            args += ["-vf", filter, "-loop", "0"]

        case .mp4H264, .mp4HEVC, .mov, .mkv, .webm:
            var vFilters: [String] = []
            if cfg.maxWidth > 0 {
                vFilters.append("scale='min(\(cfg.maxWidth),iw)':-2")
            }
            if cfg.speed != 1.0 {
                vFilters.append(String(format: "setpts=%.3f*PTS", 1.0 / cfg.speed))
            }
            if !vFilters.isEmpty {
                args += ["-vf", vFilters.joined(separator: ",")]
            }

            if cfg.format == .webm {
                let crf = cfg.videoQuality == "High" ? "20" : (cfg.videoQuality == "Compact" ? "34" : "26")
                args += ["-c:v", "libvpx-vp9", "-crf", crf, "-b:v", "0"]
            } else if cfg.format == .mp4HEVC {
                let crf = cfg.videoQuality == "High" ? "18" : (cfg.videoQuality == "Compact" ? "30" : "22")
                args += ["-c:v", "libx265", "-tag:v", "hvc1", "-crf", crf, "-preset", "fast"]
            } else {
                let crf = cfg.videoQuality == "High" ? "16" : (cfg.videoQuality == "Compact" ? "26" : "19")
                args += ["-c:v", "libx264", "-crf", crf, "-preset", "fast", "-pix_fmt", "yuv420p"]
            }

            if cfg.muteAudio {
                args += ["-an"]
            } else {
                if cfg.speed != 1.0 && cfg.speed >= 0.5 && cfg.speed <= 2.0 {
                    args += ["-af", String(format: "atempo=%.2f", cfg.speed)]
                }
                if cfg.format == .webm {
                    args += ["-c:a", "libopus", "-b:a", cfg.audioBitrate]
                } else {
                    args += ["-c:a", "aac", "-b:a", cfg.audioBitrate]
                }
            }
            if cfg.format == .mp4H264 || cfg.format == .mp4HEVC || cfg.format == .mov {
                args += ["-movflags", "+faststart"]
            }

        case .mp3, .m4a, .wav, .flac, .ogg, .opus:
            args += ["-vn"]
            var aFilters: [String] = []
            if cfg.normalizeLoudness {
                aFilters.append("loudnorm")
            }
            if cfg.speed != 1.0 && cfg.speed >= 0.5 && cfg.speed <= 2.0 {
                aFilters.append(String(format: "atempo=%.2f", cfg.speed))
            }
            if !aFilters.isEmpty {
                args += ["-af", aFilters.joined(separator: ",")]
            }
            switch cfg.format {
            case .mp3: args += ["-c:a", "libmp3lame", "-b:a", cfg.audioBitrate]
            case .m4a: args += ["-c:a", "aac", "-b:a", cfg.audioBitrate]
            case .wav: args += ["-c:a", "pcm_s16le"]
            case .flac: args += ["-c:a", "flac"]
            case .ogg: args += ["-c:a", "libvorbis", "-b:a", cfg.audioBitrate]
            case .opus: args += ["-c:a", "libopus", "-b:a", cfg.audioBitrate]
            default: break
            }
        }

        args.append(output.path)
        return execProcess(cfg.ffmpeg, args: args, expectedOutput: output)
    }

    private nonisolated static func execProcess(_ path: String, args: [String], expectedOutput: URL) -> Result<URL, NSError> {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return .failure(NSError(domain: "MediaConverter", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Failed to launch \(URL(fileURLWithPath: path).lastPathComponent)"
            ]))
        }

        if proc.terminationStatus == 0 && FileManager.default.fileExists(atPath: expectedOutput.path) {
            return .success(expectedOutput)
        }
        let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Conversion failed"
        return .failure(NSError(domain: "MediaConverter", code: Int(proc.terminationStatus), userInfo: [
            NSLocalizedDescriptionKey: String(errStr.prefix(140))
        ]))
    }

    private static func formatBytes(_ bytes: Int) -> String {
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        return String(format: "%.1f MB", kb / 1024.0)
    }
}
