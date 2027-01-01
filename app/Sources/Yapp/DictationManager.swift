import AVFoundation
import AppKit
import CYappCore
import Foundation

enum DictationState: Equatable {
    case idle
    case recording(elapsed: TimeInterval)
    case transcribing
    case copied(preview: String)
    case error(String)
}

struct TinyASRLanguage: Identifiable, Equatable {
    let code: String
    let name: String
    let pack: String

    var id: String { code }

    static let all: [TinyASRLanguage] = [
        TinyASRLanguage(code: "en", name: "English", pack: "en-es-it-pt"),
        TinyASRLanguage(code: "es", name: "Spanish", pack: "en-es-it-pt"),
        TinyASRLanguage(code: "it", name: "Italian", pack: "en-es-it-pt"),
        TinyASRLanguage(code: "pt", name: "Portuguese", pack: "en-es-it-pt"),
        TinyASRLanguage(code: "fr", name: "French", pack: "fr-de"),
        TinyASRLanguage(code: "de", name: "German", pack: "fr-de"),
        TinyASRLanguage(code: "ru", name: "Russian", pack: "en-ru-uk"),
        TinyASRLanguage(code: "uk", name: "Ukrainian", pack: "en-ru-uk"),
        TinyASRLanguage(code: "hi", name: "Hindi", pack: "hi-mr-ur"),
        TinyASRLanguage(code: "ja", name: "Japanese", pack: "ja"),
        TinyASRLanguage(code: "ko", name: "Korean", pack: "ko"),
        TinyASRLanguage(code: "zh", name: "Chinese", pack: "zh"),
        TinyASRLanguage(code: "ar", name: "Arabic", pack: "ar"),
        TinyASRLanguage(code: "nl", name: "Dutch", pack: "nl-sv-no-da-is-af"),
        TinyASRLanguage(code: "tr", name: "Turkish", pack: "tr-az"),
        TinyASRLanguage(code: "vi", name: "Vietnamese", pack: "vi"),
        TinyASRLanguage(code: "pl", name: "Polish", pack: "pl-cs-sk")
    ]

    static func resolve(_ code: String) -> TinyASRLanguage {
        all.first(where: { $0.code == code }) ?? all[0]
    }
}

/// Serialized wrapper around the Rust TinyASR FFI handles (`YappAsrModels` & `YappAsrSession`).
private final class TinyASRRuntime: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.yapp.tinyasr", qos: .userInitiated)
    private var modelsPtr: OpaquePointer?
    private var loadedPack: String?
    private var sessionPtr: OpaquePointer?

    deinit {
        if let s = sessionPtr { yapp_asr_session_free(s) }
        if let m = modelsPtr { yapp_asr_free(m) }
    }

    func load(pack: String, asrPath: String, vadPath: String, threads: UInt32 = 4) async -> Result<Void, Error> {
        await withCheckedContinuation { cont in
            queue.async {
                if self.modelsPtr != nil && self.loadedPack == pack {
                    cont.resume(returning: .success(()))
                    return
                }
                if let s = self.sessionPtr {
                    yapp_asr_session_free(s)
                    self.sessionPtr = nil
                }
                if let m = self.modelsPtr {
                    yapp_asr_free(m)
                    self.modelsPtr = nil
                    self.loadedPack = nil
                }
                var errPtr: UnsafeMutablePointer<CChar>?
                let ptr = yapp_asr_load(asrPath, vadPath, nil, threads, &errPtr)
                if let ptr {
                    self.modelsPtr = ptr
                    self.loadedPack = pack
                    cont.resume(returning: .success(()))
                } else {
                    let msg: String
                    if let errPtr {
                        msg = String(cString: errPtr)
                        yapp_free_string(errPtr)
                    } else {
                        msg = "Failed to load TinyASR model"
                    }
                    cont.resume(returning: .failure(NSError(
                        domain: "YappTinyASR",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: msg]
                    )))
                }
            }
        }
    }

    func unload() {
        queue.async {
            if let s = self.sessionPtr {
                yapp_asr_session_free(s)
                self.sessionPtr = nil
            }
            if let m = self.modelsPtr {
                yapp_asr_free(m)
                self.modelsPtr = nil
                self.loadedPack = nil
            }
        }
    }

    func startSession(lang: String, contextPhrases: String) -> String? {
        queue.sync {
            if let s = self.sessionPtr {
                yapp_asr_session_free(s)
                self.sessionPtr = nil
            }
            guard let modelsPtr else { return "TinyASR model not loaded" }
            var errPtr: UnsafeMutablePointer<CChar>?
            let s = contextPhrases.withCString { ctxPtr in
                yapp_asr_session_new(modelsPtr, lang, ctxPtr, &errPtr)
            }
            if let s {
                self.sessionPtr = s
                return nil
            }
            if let errPtr {
                let msg = String(cString: errPtr)
                yapp_free_string(errPtr)
                return msg
            }
            return "Failed to start TinyASR session"
        }
    }

    func pushAsync(_ samples: [Float], onText: @escaping @Sendable (String) -> Void) {
        guard !samples.isEmpty else { return }
        queue.async {
            guard let s = self.sessionPtr else { return }
            let raw = samples.withUnsafeBufferPointer { buf -> UnsafeMutablePointer<CChar>? in
                guard let base = buf.baseAddress else { return nil }
                return yapp_asr_session_push(s, base, buf.count)
            }
            if let raw {
                let text = String(cString: raw)
                yapp_free_string(raw)
                onText(text)
            }
        }
    }

    func finish(trailingSamples: [Float]) async -> String {
        await withCheckedContinuation { cont in
            queue.async {
                guard let s = self.sessionPtr else {
                    cont.resume(returning: "")
                    return
                }
                if !trailingSamples.isEmpty {
                    let raw = trailingSamples.withUnsafeBufferPointer { buf -> UnsafeMutablePointer<CChar>? in
                        guard let base = buf.baseAddress else { return nil }
                        return yapp_asr_session_push(s, base, buf.count)
                    }
                    if let raw { yapp_free_string(raw) }
                }
                let finalPtr = yapp_asr_session_finish(s)
                let text = finalPtr.map { String(cString: $0) } ?? ""
                if let finalPtr { yapp_free_string(finalPtr) }
                yapp_asr_session_free(s)
                self.sessionPtr = nil
                cont.resume(returning: text)
            }
        }
    }

    func cancelSession() {
        queue.async {
            if let s = self.sessionPtr {
                yapp_asr_session_free(s)
                self.sessionPtr = nil
            }
        }
    }
}

/// Thread-safe raw 16kHz mono Int16 PCM accumulator used for real-time live streaming previews.
private final class LivePCMBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()

    func reset() {
        lock.lock()
        bytes.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    func append(int16Buffer: AVAudioPCMBuffer) {
        guard let ptr = int16Buffer.int16ChannelData?[0] else { return }
        let byteCount = Int(int16Buffer.frameLength) * MemoryLayout<Int16>.size
        guard byteCount > 0 else { return }
        lock.lock()
        bytes.append(UnsafeBufferPointer(start: UnsafeRawPointer(ptr).assumingMemoryBound(to: UInt8.self), count: byteCount))
        lock.unlock()
    }

    var data: Data {
        lock.withLock { bytes }
    }

    /// Returns a WAV snapshot (44-byte RIFF header + PCM) of the accumulated audio (capped to the latest 28s for speed).
    func snapshotWAV(maxSeconds: Int = 28) -> (wav: Data, sampleBytes: Int) {
        lock.lock()
        let total = bytes.count
        let maxBytes = maxSeconds * 16_000 * 2
        let slice: Data
        if total > maxBytes {
            slice = Data(bytes.suffix(maxBytes))
        } else {
            slice = bytes
        }
        lock.unlock()

        return (Self.wrapAsWAV(pcmData: slice, sampleRate: 16_000, channels: 1, bitsPerSample: 16), total)
    }

    private static func wrapAsWAV(pcmData: Data, sampleRate: UInt32, channels: UInt16, bitsPerSample: UInt16) -> Data {
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(pcmData.count)
        let riffSize = 36 + dataSize

        var header = Data(capacity: 44 + pcmData.count)
        header.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        var le = riffSize.littleEndian
        header.append(Data(bytes: &le, count: 4))
        header.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        header.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        var fmtSize = UInt32(16).littleEndian
        header.append(Data(bytes: &fmtSize, count: 4))
        var audioFmt = UInt16(1).littleEndian // PCM
        header.append(Data(bytes: &audioFmt, count: 2))
        var ch = channels.littleEndian
        header.append(Data(bytes: &ch, count: 2))
        var sr = sampleRate.littleEndian
        header.append(Data(bytes: &sr, count: 4))
        var br = byteRate.littleEndian
        header.append(Data(bytes: &br, count: 4))
        var ba = blockAlign.littleEndian
        header.append(Data(bytes: &ba, count: 2))
        var bps = bitsPerSample.littleEndian
        header.append(Data(bytes: &bps, count: 2))
        header.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        var ds = dataSize.littleEndian
        header.append(Data(bytes: &ds, count: 4))
        header.append(pcmData)
        return header
    }
}

/// Thread-safe accumulator converting 16 kHz mono Int16 samples into Float32 ~100 ms chunks for TinyASR streaming.
private final class FloatChunkAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: [Float] = []
    private let chunkSize: Int

    init(chunkSize: Int = 1600) {
        self.chunkSize = chunkSize
        self.buffer.reserveCapacity(chunkSize * 2)
    }

    func reset() {
        lock.lock()
        buffer.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    func append(_ ptr: UnsafePointer<Int16>, count: Int) -> [Float]? {
        guard count > 0 else { return nil }
        lock.lock()
        buffer.append(contentsOf: UnsafeBufferPointer(start: ptr, count: count).lazy.map { Float($0) / 32_768 })
        guard buffer.count >= chunkSize else {
            lock.unlock()
            return nil
        }
        let out = buffer
        buffer.removeAll(keepingCapacity: true)
        lock.unlock()
        return out
    }

    func drain() -> [Float] {
        lock.lock()
        let out = buffer
        buffer.removeAll(keepingCapacity: true)
        lock.unlock()
        return out
    }
}

/// Real-time dictation (MyVoice) on the user's chosen engine: TinyASR (default), Whisper, or Google Gemini Live.
/// Gemini falls back to an installed offline engine; offline engines never fall back to the cloud.
@MainActor
final class DictationManager: ObservableObject {
    private static let enabledKey = "yapp.dictation.enabled"
    private static let autoPasteKey = "yapp.dictation.autoPaste"
    private static let soundsKey = "yapp.dictation.sounds"
    private static let languageKey = "yapp.dictation.language"
    private static let devVocabKey = "yapp.dictation.devVocabulary"
    private static let customVocabKey = "yapp.dictation.customVocab"
    private static let replacementsKey = "yapp.dictation.replacements"
    private static let providerKey = "yapp.dictation.provider"
    private static let geminiModeKey = "yapp.dictation.geminiMode"
    private static let saveHistoryKey = "yapp.dictation.saveHistory"
    private static let saveAudioClipsKey = "yapp.dictation.saveAudioClips"

    private static let hfBaseURL = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models"

    private static let defaultDevContextTerms: [String] = [
        "TypeScript", "JavaScript", "React", "Next.js", "Tailwind", "Vite",
        "Node.js", "pnpm", "npm", "npx", "Zod", "Rust", "Cargo", "Swift", "SwiftUI", "AppKit",
        "CoreML", "AVFoundation", "Python", "FastAPI", "SQLite", "PostgreSQL",
        "MongoDB", "DynamoDB", "DuckDB", "Supabase", "Firebase", "Redis", "GraphQL",
        "WebSocket", "WebRTC", "WebAssembly", "OAuth", "JWT", "gRPC", "Docker",
        "Kubernetes", "kubectl", "Terraform", "AWS", "GCP", "Cloudflare", "Vercel",
        "GitHub", "GitLab", "FFI", "MCP", "SDK", "JSON", "YAML", "TOML", "SQL",
        "Metal", "Xcode", "Homebrew", "zsh", "macOS", "FFmpeg", "OCR", "TinyASR",
        "Yapp", "Raycast", "Ghostty", "Tailscale", "tldraw", "Remotion", "Prisma", "Drizzle"
    ]

    /// Natural-prose prompt so Whisper preserves normal sentence casing/punctuation while biasing SWE terms.
    /// (All-caps acronym lists with `--carry-initial-prompt` cause large-v3-turbo to collapse into ALL CAPS on long speech;
    /// `TranscriptPostProcessor` handles canonical casing for ~200+ dev acronyms and custom words locally.)
    private static let defaultDevVocabulary = "Software engineering discussion about TypeScript, React, Next.js, Rust, SwiftUI, AppKit, Python, SQLite, PostgreSQL, Docker, Kubernetes, GraphQL, WebSocket, and macOS."

    /// High-signal software engineering vocabulary passed natively to Gemini Live (`customVocabulary`, up to 1,000 terms).
    private static let defaultGeminiVocabTerms: [String] = [
        "TypeScript", "JavaScript", "React", "Next.js", "Tailwind CSS", "shadcn/ui", "Vite",
        "Node.js", "pnpm", "npm", "npx", "Zod", "Rust", "Cargo", "Swift", "SwiftUI", "AppKit",
        "EventKit", "CoreML", "AVFoundation", "Python", "FastAPI", "SQLite", "PostgreSQL",
        "MySQL", "MongoDB", "DynamoDB", "DuckDB", "Supabase", "Firebase", "Redis", "GraphQL",
        "REST API", "WebSocket", "WebRTC", "WebGL", "WebGPU", "WebAssembly", "OAuth", "JWT",
        "gRPC", "tRPC", "Docker", "Dockerfile", "Kubernetes", "kubectl", "Terraform", "AWS",
        "GCP", "Cloudflare", "Vercel", "GitHub", "GitLab", "gh CLI", "FFI", "MCP", "SDK",
        "JSON", "YAML", "TOML", "SQL", "Three.js", "Metal", "Xcode", "Homebrew", "zsh", "macOS",
        "Liquid Glass", "whisper.cpp", "llama.cpp", "FFmpeg", "OCR", "CI/CD", "async/await",
        "monorepo", "microservices", "localhost", "endpoint", "webhook", "vibe-coded",
        "Yapp", "Raycast", "CleanShot", "Ghostty", "Tailscale", "tldraw", "Remotion", "Prisma", "Drizzle"
    ]

    @Published var state: DictationState = .idle
    @Published var liveTranscript: String = ""
    @Published var isSpeaking: Bool = false
    @Published var provider: DictationProvider = DictationProvider(
        rawValue: UserDefaults.standard.string(forKey: providerKey) ?? ""
    ) ?? .tinyasr
    @Published var geminiMode: GeminiTranscribeMode = GeminiTranscribeMode(
        rawValue: UserDefaults.standard.string(forKey: geminiModeKey) ?? ""
    ) ?? .smart
    @Published var hasGeminiAPIKey: Bool = !GeminiAPIKeyStore.load().isEmpty
    @Published var isTestingGemini: Bool = false
    @Published var geminiTestStatus: String? = nil
    @Published var geminiTestSuccess: Bool? = nil
    @Published var whisperServerReady: Bool = false
    @Published var modelLoaded: Bool = false
    @Published var isDownloadingModel: Bool = false
    @Published var downloadProgress: Double = 0
    @Published var downloadStatus: String? = nil
    @Published var saveHistory: Bool = UserDefaults.standard.object(forKey: saveHistoryKey) == nil
        ? true
        : UserDefaults.standard.bool(forKey: saveHistoryKey)
    @Published var saveAudioClips: Bool = UserDefaults.standard.bool(forKey: saveAudioClipsKey)
    @Published var historyCount: Int = 0
    @Published var historyExportStatus: String? = nil
    @Published var enabled: Bool = UserDefaults.standard.object(forKey: enabledKey) == nil
        ? true
        : UserDefaults.standard.bool(forKey: enabledKey)
    @Published var autoPaste: Bool = UserDefaults.standard.object(forKey: autoPasteKey) == nil
        ? true
        : UserDefaults.standard.bool(forKey: autoPasteKey)
    @Published var soundEffects: Bool = UserDefaults.standard.object(forKey: soundsKey) == nil
        ? true
        : UserDefaults.standard.bool(forKey: soundsKey)
    /// A `TinyASRLanguage` code, or "auto" (Gemini and Whisper only; TinyASR treats it as English).
    @Published var language: String = UserDefaults.standard.string(forKey: languageKey) ?? "en"
    @Published var devVocabulary: Bool = UserDefaults.standard.object(forKey: devVocabKey) == nil
        ? true
        : UserDefaults.standard.bool(forKey: devVocabKey)
    @Published var customVocabulary: String = UserDefaults.standard.string(forKey: customVocabKey) ?? ""
    @Published var customReplacements: [DictationReplacementRule] = {
        guard let data = UserDefaults.standard.data(forKey: replacementsKey),
              let decoded = try? JSONDecoder().decode([DictationReplacementRule].self, from: data) else {
            return []
        }
        return decoded
    }()

    private let clipboardMonitor: ClipboardMonitor
    private var pillPanel: DictationPillPanel?
    private let runtime = TinyASRRuntime()
    private let historyStore = DictationHistoryStore()
    private let chunkAccumulator = FloatChunkAccumulator(chunkSize: 1600)
    private let livePCMBuffer = LivePCMBuffer()
    private lazy var whisper = WhisperTranscriber { [weak self] ready in
        self?.whisperServerReady = ready
    }
    private var geminiTranscriber: GeminiLiveTranscriber?
    private var liveStreamTask: Task<Void, Never>?

    // Engine and language of the recording in progress; Settings can change mid-recording.
    private var recordingProvider: DictationProvider = .tinyasr
    private var recordingLanguage = "en"
    private var recordingStartedAsBackup = false

    // Right Command tap detector
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var rightCmdDown = false
    private var rightCmdCancelled = false
    private var rightCmdDownTime: CFAbsoluteTime = 0

    // Audio capture
    private var audioEngine: AVAudioEngine?
    private var audioFile: AVAudioFile?
    private var recordingURL: URL?
    private var recordingStartTime: CFAbsoluteTime = 0
    private var elapsedTimer: Timer?
    private var dismissTask: Task<Void, Never>?
    private var targetAppBeforeDictation: NSRunningApplication?

    var selectedLanguage: TinyASRLanguage {
        TinyASRLanguage.resolve(language)
    }

    var modelsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Yapp/models/tinyasr", isDirectory: true)
    }

    var asrModelURL: URL {
        modelsDirectory.appendingPathComponent("\(selectedLanguage.pack).tzf")
    }

    var vadModelURL: URL {
        modelsDirectory.appendingPathComponent("silero_vad.onnx")
    }

    var isModelDownloaded: Bool {
        FileManager.default.fileExists(atPath: asrModelURL.path)
            && FileManager.default.fileExists(atPath: vadModelURL.path)
    }

    var isWhisperInstalled: Bool { whisper.isInstalled }
    var whisperModelPath: String { whisper.modelPath }

    var canUseGemini: Bool {
        provider == .gemini && hasGeminiAPIKey
    }

    private var usesTinyASRDirectly: Bool {
        provider == .tinyasr || (provider == .gemini && !hasGeminiAPIKey && !whisper.isInstalled)
    }

    private var isBusy: Bool {
        switch state {
        case .recording, .transcribing: return true
        case .idle, .copied, .error: return false
        }
    }

    private func vocabulary(_ builtIn: [String]) -> [String] {
        let userTerms = customVocabulary
            .split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        return ((devVocabulary ? builtIn : []) + userTerms).filter { seen.insert($0.lowercased()).inserted }
    }

    private var contextPhrasesString: String {
        vocabulary(Self.defaultDevContextTerms).joined(separator: "\n")
    }

    private var whisperPrompt: String {
        var parts: [String] = []
        if devVocabulary {
            parts.append(Self.defaultDevVocabulary)
        }
        let custom = customVocabulary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            let trimmedCustom = custom.count > 260 ? String(custom.prefix(260)) : custom
            parts.append("Terms: \(trimmedCustom).")
        }
        return parts.joined(separator: " ")
    }

    init(clipboardMonitor: ClipboardMonitor) {
        self.clipboardMonitor = clipboardMonitor
        self.pillPanel = DictationPillPanel(manager: self)
        Self.cleanupStaleTempRecordings()
        installRightCommandMonitors()
        refreshHistoryCount()
        syncEngines()
    }

    /// Keeps only the selected engine warm. Skipped mid-dictation so a Settings change can't free the engine in use.
    private func syncEngines() {
        guard !isBusy else { return }
        if enabled && usesTinyASRDirectly {
            if isModelDownloaded {
                Task { [weak self] in
                    await self?.preloadModelIfPresent()
                }
            }
        } else {
            runtime.unload()
            modelLoaded = false
        }
        if enabled && (provider == .whisper || (provider == .gemini && !hasGeminiAPIKey)) && whisper.isInstalled {
            whisper.ensureServerRunning(language: language, prompt: whisperPrompt)
        } else {
            whisper.stop()
        }
    }

    func refreshHistoryCount() {
        historyStore.fetchCount { [weak self] count in
            Task { @MainActor [weak self] in
                self?.historyCount = count
            }
        }
    }

    func setSaveHistory(_ value: Bool) {
        saveHistory = value
        UserDefaults.standard.set(value, forKey: Self.saveHistoryKey)
    }

    func setSaveAudioClips(_ value: Bool) {
        saveAudioClips = value
        UserDefaults.standard.set(value, forKey: Self.saveAudioClipsKey)
    }

    func revealHistoryInFinder() {
        let url = FileManager.default.fileExists(atPath: DictationHistoryStore.databaseURL.path)
            ? DictationHistoryStore.databaseURL
            : DictationHistoryStore.appSupportDir
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func exportHistoryJSONL() {
        let panel = NSSavePanel()
        panel.title = "Export MyVoice Dictation History"
        panel.nameFieldStringValue = "myvoice_history.jsonl"
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            guard response == .OK, let dest = panel.url, let self else { return }
            self.historyStore.exportJSONL(to: dest) { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch result {
                    case .success(let rows):
                        self.historyExportStatus = "Exported \(rows) interactions to \(dest.lastPathComponent)"
                        NSWorkspace.shared.activateFileViewerSelecting([dest])
                    case .failure(let err):
                        self.historyExportStatus = "Export failed: \(err.localizedDescription)"
                    }
                }
            }
        }
    }

    func shutdown() {
        cancelRecording()
        runtime.unload()
        whisper.stop()
        modelLoaded = false
        for m in [globalFlagsMonitor, localFlagsMonitor, globalKeyMonitor, localKeyMonitor].compactMap({ $0 }) {
            NSEvent.removeMonitor(m)
        }
        globalFlagsMonitor = nil
        localFlagsMonitor = nil
        globalKeyMonitor = nil
        localKeyMonitor = nil
    }

    private static func cleanupStaleTempRecordings() {
        let tmp = FileManager.default.temporaryDirectory
        guard let items = try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) else { return }
        for url in items where url.lastPathComponent.hasPrefix("yapp_dictation_") && url.pathExtension == "wav" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.enabledKey)
        if !value {
            cancelRecording()
        }
        syncEngines()
    }

    func setProvider(_ next: DictationProvider) {
        provider = next
        UserDefaults.standard.set(next.rawValue, forKey: Self.providerKey)
        syncEngines()
    }

    func setGeminiMode(_ next: GeminiTranscribeMode) {
        geminiMode = next
        UserDefaults.standard.set(next.rawValue, forKey: Self.geminiModeKey)
    }

    func saveGeminiAPIKey(_ raw: String) {
        _ = GeminiAPIKeyStore.save(raw)
        hasGeminiAPIKey = !GeminiAPIKeyStore.load().isEmpty
        geminiTestStatus = nil
        geminiTestSuccess = nil
        syncEngines()
    }

    func clearGeminiAPIKey() {
        _ = GeminiAPIKeyStore.delete()
        hasGeminiAPIKey = !GeminiAPIKeyStore.load().isEmpty
        geminiTestStatus = nil
        geminiTestSuccess = nil
        syncEngines()
    }

    func testGeminiConnection(draftKey: String? = nil) {
        let candidate = (draftKey?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? GeminiAPIKeyStore.load()
        isTestingGemini = true
        geminiTestStatus = "Testing \(GeminiLiveTranscriber.modelID)…"
        geminiTestSuccess = nil

        Task { [weak self] in
            let res = await GeminiLiveTranscriber.testConnection(apiKey: candidate)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isTestingGemini = false
                switch res {
                case .success:
                    self.geminiTestSuccess = true
                    self.geminiTestStatus = "Connected · \(GeminiLiveTranscriber.modelID)"
                case .failure(let err):
                    self.geminiTestSuccess = false
                    self.geminiTestStatus = err.localizedDescription
                }
            }
        }
    }

    func setAutoPaste(_ value: Bool) {
        autoPaste = value
        UserDefaults.standard.set(value, forKey: Self.autoPasteKey)
    }

    func setSoundEffects(_ value: Bool) {
        soundEffects = value
        UserDefaults.standard.set(value, forKey: Self.soundsKey)
    }

    func setLanguage(_ code: String) {
        language = code
        UserDefaults.standard.set(code, forKey: Self.languageKey)
        modelLoaded = false
        downloadStatus = nil
        syncEngines()
    }

    func setDevVocabulary(_ value: Bool) {
        devVocabulary = value
        UserDefaults.standard.set(value, forKey: Self.devVocabKey)
    }

    func setCustomVocabulary(_ value: String) {
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        customVocabulary = cleaned
        UserDefaults.standard.set(cleaned, forKey: Self.customVocabKey)
    }

    func addReplacementRule(from: String, to: String) {
        let f = from.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !f.isEmpty, !t.isEmpty else { return }
        customReplacements.removeAll { $0.from.caseInsensitiveCompare(f) == .orderedSame }
        customReplacements.append(DictationReplacementRule(from: f, to: t))
        saveReplacements()
    }

    func removeReplacementRule(id: UUID) {
        customReplacements.removeAll { $0.id == id }
        saveReplacements()
    }

    private func saveReplacements() {
        if let data = try? JSONEncoder().encode(customReplacements) {
            UserDefaults.standard.set(data, forKey: Self.replacementsKey)
        }
    }

    // MARK: - TinyASR Model Loading & Auto-Download

    @discardableResult
    func preloadModelIfPresent() async -> Bool {
        guard isModelDownloaded else {
            modelLoaded = false
            return false
        }
        let pack = selectedLanguage.pack
        let res = await runtime.load(pack: pack, asrPath: asrModelURL.path, vadPath: vadModelURL.path, threads: 4)
        // Settings may have changed while loading; that change started its own sync.
        guard enabled, usesTinyASRDirectly, pack == selectedLanguage.pack else { return false }
        switch res {
        case .success:
            modelLoaded = true
            return true
        case .failure(let err):
            modelLoaded = false
            downloadStatus = "Load failed: \(err.localizedDescription)"
            return false
        }
    }

    func downloadSelectedModel() {
        guard !isDownloadingModel else { return }
        let pack = selectedLanguage.pack
        let langName = selectedLanguage.name
        let dir = modelsDirectory
        let vadDest = vadModelURL
        let asrDest = asrModelURL

        isDownloadingModel = true
        downloadProgress = 0
        downloadStatus = "Downloading TinyASR (\(langName))…"

        Task { [weak self] in
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: vadDest.path) {
                    try await Self.downloadAndGunzip(
                        from: "\(Self.hfBaseURL)/silero_vad.onnx.gz",
                        to: vadDest
                    ) { [weak self] frac in
                        Task { @MainActor in
                            self?.downloadProgress = frac * 0.1
                        }
                    }
                }
                if !FileManager.default.fileExists(atPath: asrDest.path) {
                    try await Self.downloadAndGunzip(
                        from: "\(Self.hfBaseURL)/\(pack).tzf.gz",
                        to: asrDest
                    ) { [weak self] frac in
                        Task { @MainActor in
                            self?.downloadProgress = 0.1 + frac * 0.9
                        }
                    }
                }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isDownloadingModel = false
                    self.downloadStatus = "Downloaded · \(pack).tzf"
                    self.syncEngines()
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isDownloadingModel = false
                    self.downloadStatus = "Download failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private nonisolated static func downloadAndGunzip(
        from urlString: String,
        to dest: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard let url = URL(string: urlString) else {
            throw NSError(domain: "YappTinyASR", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid model URL"])
        }
        let (bytes, resp) = try await URLSession.shared.bytes(from: url)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "YappTinyASR", code: 3, userInfo: [NSLocalizedDescriptionKey: "HTTP download error"])
        }
        let total = max(resp.expectedContentLength, 1)
        let gzTmp = dest.deletingLastPathComponent().appendingPathComponent(".\(dest.lastPathComponent).\(UUID().uuidString).gz")
        let outTmp = dest.deletingLastPathComponent().appendingPathComponent(".\(dest.lastPathComponent).\(UUID().uuidString).tmp")
        defer {
            try? FileManager.default.removeItem(at: gzTmp)
            try? FileManager.default.removeItem(at: outTmp)
        }

        FileManager.default.createFile(atPath: gzTmp.path, contents: nil)
        let handle = try FileHandle(forWritingTo: gzTmp)
        var received: Int64 = 0
        var chunk = Data()
        chunk.reserveCapacity(65_536)
        var lastEmit: Double = 0
        for try await byte in bytes {
            chunk.append(byte)
            received += 1
            if chunk.count >= 65_536 {
                try handle.write(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
                let frac = min(1.0, Double(received) / Double(total))
                if frac - lastEmit >= 0.03 {
                    lastEmit = frac
                    onProgress(frac)
                }
            }
        }
        if !chunk.isEmpty {
            try handle.write(contentsOf: chunk)
        }
        try handle.close()
        onProgress(1.0)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        proc.arguments = ["-c", gzTmp.path]
        FileManager.default.createFile(atPath: outTmp.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: outTmp)
        proc.standardOutput = outHandle
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        try outHandle.close()
        guard proc.terminationStatus == 0 else {
            throw NSError(domain: "YappTinyASR", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to decompress model"])
        }
        if FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.moveItem(at: outTmp, to: dest)
    }

    // MARK: - Right Command Tap Detection (keyCode 54)

    private func installRightCommandMonitors() {
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor [weak self] in self?.handleFlagsChanged(event) }
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor [weak self] in self?.handleFlagsChanged(event) }
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor [weak self] in self?.handleAnyKeyDown(event) }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor [weak self] in self?.handleAnyKeyDown(event) }
            return event
        }
    }

    private func handleAnyKeyDown(_ event: NSEvent) {
        if rightCmdDown {
            rightCmdCancelled = true
        }
        if event.keyCode == 53, case .recording = state {
            cancelRecording()
            syncEngines()
        }
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        guard enabled else { return }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == 54 {
            let cmdPressed = mods.contains(.command)
            let otherMods = !mods.subtracting(.command).isEmpty

            if cmdPressed {
                if otherMods {
                    rightCmdDown = false
                    rightCmdCancelled = true
                } else {
                    rightCmdDown = true
                    rightCmdCancelled = false
                    rightCmdDownTime = CFAbsoluteTimeGetCurrent()
                }
            } else if rightCmdDown {
                let held = CFAbsoluteTimeGetCurrent() - rightCmdDownTime
                let wasCancelled = rightCmdCancelled
                rightCmdDown = false
                rightCmdCancelled = false

                // Pure tap of Right ⌘ (not a combo like Right ⌘ + C, and held < 0.65s)
                if !wasCancelled && held < 0.65 {
                    toggleRecording()
                }
            }
        } else if rightCmdDown {
            rightCmdCancelled = true
        }
    }

    // MARK: - Recording & Real-Time Streaming Lifecycle

    func toggleRecording() {
        switch state {
        case .recording:
            stopAndTranscribe()
        case .transcribing:
            break
        case .idle, .copied, .error:
            startRecording()
        }
    }

    func startRecording() {
        dismissTask?.cancel()

        switch provider {
        case .tinyasr:
            if !isModelDownloaded {
                downloadSelectedModel()
                showTransientState(.error("Downloading TinyASR (\(selectedLanguage.name))…"), durationNs: 2_000_000_000)
                return
            }
            if !modelLoaded {
                Task { [weak self] in
                    guard let self else { return }
                    if await self.preloadModelIfPresent() {
                        self.requestMicAndStart()
                    } else {
                        self.showTransientState(.error("TinyASR model load failed"))
                    }
                }
                return
            }
        case .gemini:
            if usesTinyASRDirectly {
                guard isModelDownloaded else {
                    showTransientState(.error("Add a Gemini API key in Settings"))
                    return
                }
                if !modelLoaded {
                    Task { [weak self] in
                        guard let self else { return }
                        if await self.preloadModelIfPresent() {
                            self.requestMicAndStart()
                        } else {
                            self.showTransientState(.error("TinyASR model load failed"))
                        }
                    }
                    return
                }
            } else {
                syncEngines()
            }
        case .whisper:
            guard whisper.isInstalled else {
                showTransientState(.error("Whisper is not installed"))
                return
            }
            syncEngines()
        }

        requestMicAndStart()
    }

    private func requestMicAndStart() {
        let authStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        switch authStatus {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor [weak self] in
                    if granted {
                        self?.beginAudioCapture()
                    } else {
                        self?.showTransientState(.error("Microphone access denied"))
                    }
                }
            }
            return
        case .denied, .restricted:
            showTransientState(.error("Enable Microphone in Settings"))
            return
        case .authorized:
            beginAudioCapture()
        @unknown default:
            beginAudioCapture()
        }
    }

    private func abortCapture(_ message: String) {
        runtime.cancelSession()
        geminiTranscriber?.cancel()
        geminiTranscriber = nil
        cleanupAudio(removeFile: true)
        showTransientState(.error(message))
    }

    private func showLiveText(_ text: String) {
        guard case .recording = state else { return }
        let cleaned = TranscriptPostProcessor.process(
            text,
            devVocabulary: devVocabulary,
            customVocabulary: customVocabulary,
            customReplacements: customReplacements
        )
        if !cleaned.isEmpty && cleaned != liveTranscript {
            liveTranscript = cleaned
        }
    }

    private func beginAudioCapture() {
        guard !isBusy else { return }
        targetAppBeforeDictation = NSWorkspace.shared.frontmostApplication
        chunkAccumulator.reset()
        livePCMBuffer.reset()
        liveTranscript = ""
        isSpeaking = false
        let engineChoice: DictationProvider = usesTinyASRDirectly ? .tinyasr : provider
        recordingProvider = engineChoice
        recordingStartedAsBackup = (provider == .gemini && engineChoice != .gemini)
        recordingLanguage = engineChoice == .tinyasr ? selectedLanguage.code : language

        if engineChoice == .tinyasr,
           let err = runtime.startSession(lang: recordingLanguage, contextPhrases: contextPhrasesString) {
            abortCapture(err)
            return
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 && inputFormat.channelCount > 0 else {
            abortCapture("No audio input device")
            return
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            abortCapture("Audio converter init failed")
            return
        }

        // Whisper reads the recording from disk, also as Gemini's backup; TinyASR only needs it for archiving.
        var outFile: AVAudioFile?
        if engineChoice != .tinyasr || (saveHistory && saveAudioClips) {
            let wavURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("yapp_dictation_\(UUID().uuidString).wav")
            outFile = try? AVAudioFile(
                forWriting: wavURL,
                settings: targetFormat.settings,
                commonFormat: .pcmFormatInt16,
                interleaved: true
            )
            if outFile != nil {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: wavURL.path)
                recordingURL = wavURL
            } else if engineChoice != .tinyasr {
                abortCapture("Failed to create audio file")
                return
            }
        }

        audioEngine = engine
        audioFile = outFile

        if canUseGemini {
            geminiTranscriber = GeminiLiveTranscriber(
                apiKey: GeminiAPIKeyStore.load(),
                language: language,
                mode: geminiMode,
                customVocabulary: vocabulary(Self.defaultGeminiVocabTerms),
                onUpdate: { [weak self] rawText in
                    Task { @MainActor [weak self] in
                        self?.showLiveText(WhisperTranscriber.cleanTranscript(rawText))
                    }
                },
                onFailure: { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, case .recording = self.state else { return }
                        self.geminiTranscriber = nil
                        if self.whisper.isInstalled {
                            self.whisper.ensureServerRunning(language: self.recordingLanguage, prompt: self.whisperPrompt)
                            self.startWhisperPreviewLoop()
                        }
                    }
                }
            )
        }

        let accumulator = chunkAccumulator
        let pcmBuffer = livePCMBuffer
        let gemini = geminiTranscriber
        let asrRuntime = runtime
        let ratio = 16_000.0 / inputFormat.sampleRate
        var reusableOutBuf = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: AVAudioFrameCount(max(512, Int(4096.0 * ratio) + 64))
        )
        var lastSpeakingEmit: CFAbsoluteTime = 0

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            var rms: Float = 0
            if let ch = buffer.floatChannelData?[0] {
                let n = Int(buffer.frameLength)
                var sum: Float = 0
                for i in 0..<n {
                    let s = ch[i]
                    sum += s * s
                }
                if n > 0 { rms = sqrt(sum / Float(n)) }
            }

            let outCap = AVAudioFrameCount(max(1, Int(Double(buffer.frameLength) * ratio) + 64))
            if reusableOutBuf == nil || (reusableOutBuf?.frameCapacity ?? 0) < outCap {
                reusableOutBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap)
            }
            if let outBuf = reusableOutBuf {
                outBuf.frameLength = 0
                var didSupply = false
                var err: NSError?
                converter.convert(to: outBuf, error: &err) { _, outStatus in
                    if didSupply {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    didSupply = true
                    outStatus.pointee = .haveData
                    return buffer
                }
                if outBuf.frameLength > 0 {
                    try? outFile?.write(from: outBuf)
                    if let ptr = outBuf.int16ChannelData?[0] {
                        let frames = Int(outBuf.frameLength)
                        if engineChoice == .tinyasr {
                            if let readyChunk = accumulator.append(ptr, count: frames) {
                                asrRuntime.pushAsync(readyChunk) { [weak self] rawText in
                                    Task { @MainActor in
                                        self?.showLiveText(Self.cleanTranscript(rawText))
                                    }
                                }
                            }
                        } else {
                            pcmBuffer.append(int16Buffer: outBuf)
                            gemini?.appendPCM(bytes: ptr, count: frames * MemoryLayout<Int16>.size, hasSpeech: rms > 0.012)
                        }
                    }
                }
            }

            let now = CFAbsoluteTimeGetCurrent()
            if now - lastSpeakingEmit >= 0.12 {
                lastSpeakingEmit = now
                let active = rms > 0.012
                Task { @MainActor [weak self] in
                    guard let self, self.isSpeaking != active else { return }
                    self.isSpeaking = active
                }
            }
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            abortCapture("Mic start failed")
            return
        }

        if soundEffects {
            NSSound(named: "Tink")?.play()
        }

        recordingStartTime = CFAbsoluteTimeGetCurrent()
        state = .recording(elapsed: 0)
        pillPanel?.showPill()

        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, case .recording = self.state else { return }
                let dt = CFAbsoluteTimeGetCurrent() - self.recordingStartTime
                self.state = .recording(elapsed: dt)
            }
        }

        if engineChoice != .tinyasr && geminiTranscriber == nil && whisper.isInstalled {
            startWhisperPreviewLoop()
        }
    }

    private func startWhisperPreviewLoop() {
        liveStreamTask?.cancel()
        let pcm = livePCMBuffer
        let lang = recordingLanguage
        let prompt = whisperPrompt

        liveStreamTask = Task { [weak self] in
            var lastSampleBytes = 0
            // Brief initial wait for the user to start speaking
            try? await Task.sleep(nanoseconds: 650_000_000)

            while !Task.isCancelled {
                guard let self else { return }
                guard case .recording = self.state else { return }

                let port = self.whisper.serverPort
                let ready = self.whisper.serverReady
                var audioSeconds: Double = 0
                if ready && port > 0 {
                    let (wav, totalBytes) = pcm.snapshotWAV(maxSeconds: 120)
                    audioSeconds = Double(totalBytes) / 32_000.0
                    // Require at least ~0.55s of audio and ~0.35s of new audio since last pass
                    if totalBytes >= 17_600 && (totalBytes - lastSampleBytes) >= 11_200 {
                        lastSampleBytes = totalBytes
                        if case .success(let raw) = await WhisperTranscriber.transcribeViaServer(
                            port: port,
                            wavData: wav,
                            language: lang,
                            prompt: prompt
                        ) {
                            guard !Task.isCancelled else { return }
                            self.showLiveText(WhisperTranscriber.cleanTranscript(raw))
                        }
                    }
                }

                // Adapt polling cadence smoothly as the recording grows so long speeches never backlog the GPU.
                let delayNs: UInt64 = audioSeconds > 35
                    ? 1_150_000_000
                    : (audioSeconds > 15 ? 800_000_000 : 550_000_000)
                try? await Task.sleep(nanoseconds: delayNs)
            }
        }
    }

    func cancelRecording() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        liveStreamTask?.cancel()
        liveStreamTask = nil
        geminiTranscriber?.cancel()
        geminiTranscriber = nil
        runtime.cancelSession()
        targetAppBeforeDictation = nil
        livePCMBuffer.reset()
        chunkAccumulator.reset()
        liveTranscript = ""
        isSpeaking = false
        cleanupAudio(removeFile: true)
        state = .idle
        pillPanel?.hidePill()
    }

    func stopAndTranscribe() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        liveStreamTask?.cancel()
        liveStreamTask = nil
        isSpeaking = false

        let gemini = geminiTranscriber
        geminiTranscriber = nil
        let wavURL = recordingURL
        cleanupAudio(removeFile: false)
        let trailing = chunkAccumulator.drain()
        let recordedPCM = livePCMBuffer.data
        livePCMBuffer.reset()

        if soundEffects {
            NSSound(named: "Pop")?.play()
        }

        state = .transcribing
        let engineChoice = recordingProvider
        let startedAsBackup = recordingStartedAsBackup
        recordingStartedAsBackup = false
        let lang = recordingLanguage
        let tinyLang = TinyASRLanguage.resolve(lang)
        let tinyModelPath = modelsDirectory.appendingPathComponent("\(tinyLang.pack).tzf").path
        let vadPath = vadModelURL.path
        let contextPhrases = contextPhrasesString
        let whisperInstalled = whisper.isInstalled
        let whisperPort = whisper.serverReady ? whisper.serverPort : nil
        let whisperBinary = whisper.cliBinaryPath
        let whisperModel = whisper.modelPath
        let prompt = whisperPrompt
        let geminiModeName = geminiMode.rawValue
        let shouldAutoPaste = autoPaste
        let targetApp = targetAppBeforeDictation
        targetAppBeforeDictation = nil
        let startedAt = recordingStartTime
        let stoppedAt = CFAbsoluteTimeGetCurrent()
        let durationMs = max(0, Int((stoppedAt - startedAt) * 1000.0))
        let shouldSaveHistory = saveHistory
        let shouldArchiveAudio = saveHistory && saveAudioClips
        let targetAppName = targetApp?.localizedName ?? ""
        let store = historyStore
        let asrRuntime = runtime

        Task.detached(priority: .userInitiated) { [weak self] in
            var text: String?
            var failure = engineChoice == .gemini
                ? "Gemini unavailable and no offline engine installed"
                : "Whisper is not installed"
            var engineUsed = "tinyasr-\(tinyLang.pack)"
            var modeUsed = "local"

            switch engineChoice {
            case .tinyasr:
                text = await asrRuntime.finish(trailingSamples: trailing)
            case .gemini:
                if let reply = await gemini?.finish(timeoutSeconds: 2.5),
                   !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    text = WhisperTranscriber.cleanTranscript(reply)
                    engineUsed = GeminiLiveTranscriber.modelID
                    modeUsed = geminiModeName
                }
            case .whisper:
                break
            }
            let usedBackup = startedAsBackup || (engineChoice == .gemini && text == nil)

            if text == nil, whisperInstalled, let wavURL {
                let (result, engine) = await WhisperTranscriber.transcribe(
                    wavURL: wavURL,
                    port: whisperPort,
                    binary: whisperBinary,
                    model: whisperModel,
                    language: lang,
                    prompt: prompt
                )
                switch result {
                case .success(let reply):
                    text = WhisperTranscriber.cleanTranscript(reply)
                    engineUsed = engine
                case .failure(let err):
                    failure = err.localizedDescription
                }
            }

            if text == nil, usedBackup,
               FileManager.default.fileExists(atPath: tinyModelPath),
               FileManager.default.fileExists(atPath: vadPath) {
                let loaded = await asrRuntime.load(pack: tinyLang.pack, asrPath: tinyModelPath, vadPath: vadPath)
                if case .failure(let err) = loaded {
                    failure = err.localizedDescription
                } else if let err = asrRuntime.startSession(lang: tinyLang.code, contextPhrases: contextPhrases) {
                    failure = err
                } else {
                    let samples = recordedPCM.withUnsafeBytes { raw in
                        raw.bindMemory(to: Int16.self).map { Float($0) / 32_768 }
                    }
                    text = await asrRuntime.finish(trailingSamples: samples)
                }
            }

            let rawText = text ?? ""
            let failureMessage = text == nil ? failure : nil
            let engineName = engineUsed
            let modeName = modeUsed
            let latencyMs = max(0, Int((CFAbsoluteTimeGetCurrent() - stoppedAt) * 1000.0))

            let archivedAudioPath: String?
            if let wavURL {
                if shouldArchiveAudio && !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    archivedAudioPath = DictationHistoryStore.archiveAudioClip(from: wavURL)
                } else {
                    archivedAudioPath = nil
                    try? FileManager.default.removeItem(at: wavURL)
                }
            } else {
                archivedAudioPath = nil
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                defer { self.syncEngines() }
                if let failureMessage {
                    self.showTransientState(.error(failureMessage))
                    return
                }
                let rawClean = Self.cleanTranscript(rawText)
                let cleaned = TranscriptPostProcessor.process(
                    rawClean,
                    devVocabulary: self.devVocabulary,
                    customVocabulary: self.customVocabulary,
                    customReplacements: self.customReplacements
                )
                if cleaned.isEmpty {
                    self.liveTranscript = ""
                    self.showTransientState(.error("No speech detected"))
                    return
                }
                if shouldSaveHistory {
                    let entry = DictationInteractionRecord(
                        createdAt: ISO8601DateFormatter().string(from: Date()),
                        engine: engineName,
                        mode: modeName,
                        language: lang,
                        usedBackup: usedBackup,
                        durationMs: durationMs,
                        latencyMs: latencyMs,
                        rawTranscript: rawClean,
                        finalTranscript: cleaned,
                        targetApp: targetAppName,
                        audioPath: archivedAudioPath
                    )
                    store.record(entry) { [weak self] newCount in
                        Task { @MainActor [weak self] in
                            self?.historyCount = newCount
                        }
                    }
                }
                self.liveTranscript = cleaned
                self.clipboardMonitor.writeToPasteboard(cleaned, suppressRecord: false)
                if shouldAutoPaste {
                    if let app = targetApp, !app.isActive,
                       app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                        app.activate()
                    }
                    if WindowManager.isAccessibilityTrusted {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            ClipboardMonitor.sendCommandV()
                        }
                    }
                }
                let preview = cleaned.count > 40 ? String(cleaned.prefix(40)) + "…" : cleaned
                self.showTransientState(.copied(preview: preview))
            }
        }
    }

    private func cleanupAudio(removeFile: Bool) {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        audioFile = nil
        if removeFile, let url = recordingURL {
            try? FileManager.default.removeItem(at: url)
        }
        recordingURL = nil
    }

    private func showTransientState(_ next: DictationState, durationNs: UInt64 = 850_000_000) {
        state = next
        pillPanel?.showPill()
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            self?.state = .idle
            self?.liveTranscript = ""
            self?.pillPanel?.hidePill()
        }
    }

    private nonisolated static func cleanTranscript(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.contains("  ") {
            text = text.replacingOccurrences(of: "  ", with: " ")
        }
        return text
    }
}
