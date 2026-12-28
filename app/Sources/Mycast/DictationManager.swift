import AVFoundation
import AppKit
import Darwin
import Foundation

enum DictationState: Equatable {
    case idle
    case recording(elapsed: TimeInterval)
    case transcribing
    case copied(preview: String)
    case error(String)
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

/// Real-time dictation engine (MyVoice): Google Gemini Live (`gemini-transcribe-live-1`) by default,
/// with seamless automatic fallback to local Whisper.cpp (`whisper-server` / `whisper-cli`) when offline or unconfigured.
@MainActor
final class DictationManager: ObservableObject {
    private static let enabledKey = "mycast.dictation.enabled"
    private static let autoPasteKey = "mycast.dictation.autoPaste"
    private static let soundsKey = "mycast.dictation.sounds"
    private static let languageKey = "mycast.dictation.language"
    private static let devVocabKey = "mycast.dictation.devVocabulary"
    private static let customVocabKey = "mycast.dictation.customVocab"
    private static let replacementsKey = "mycast.dictation.replacements"
    private static let providerKey = "mycast.dictation.provider"
    private static let geminiModeKey = "mycast.dictation.geminiMode"
    private static let saveHistoryKey = "mycast.dictation.saveHistory"
    private static let saveAudioClipsKey = "mycast.dictation.saveAudioClips"

    /// Natural-prose prompt so Whisper preserves normal sentence casing/punctuation while biasing SWE terms.
    /// (All-caps acronym lists with `--carry-initial-prompt` cause large-v3-turbo to collapse into ALL CAPS on long speech;
    /// `TranscriptPostProcessor` handles canonical casing for ~200+ dev acronyms and custom words locally.)
    static let defaultDevVocabulary = "Software engineering discussion about TypeScript, React, Next.js, Rust, SwiftUI, AppKit, Python, SQLite, PostgreSQL, Docker, Kubernetes, GraphQL, WebSocket, and macOS."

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
        "Mycast", "Raycast", "CleanShot", "Ghostty", "Tailscale", "tldraw", "Remotion", "Prisma", "Drizzle"
    ]

    @Published var state: DictationState = .idle
    @Published var liveTranscript: String = ""
    @Published var isSpeaking: Bool = false
    @Published var serverReady: Bool = false
    @Published var provider: DictationProvider = DictationProvider(
        rawValue: UserDefaults.standard.string(forKey: providerKey) ?? ""
    ) ?? .gemini
    @Published var geminiMode: GeminiTranscribeMode = GeminiTranscribeMode(
        rawValue: UserDefaults.standard.string(forKey: geminiModeKey) ?? ""
    ) ?? .smart
    @Published var hasGeminiAPIKey: Bool = !GeminiAPIKeyStore.load().isEmpty
    @Published var isTestingGemini: Bool = false
    @Published var geminiTestStatus: String? = nil
    @Published var geminiTestSuccess: Bool? = nil
    @Published var usingBackupEngine: Bool = false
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

    // Right Command tap detector
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var rightCmdDown = false
    private var rightCmdCancelled = false
    private var rightCmdDownTime: CFAbsoluteTime = 0

    // Warm whisper-server daemon (loopback 127.0.0.1 only; kept warm when local Whisper is primary)
    private var serverProcess: Process?
    private var serverPort: UInt16 = 0
    private var serverHealthTask: Task<Void, Never>?

    // Real-time Gemini Live WebSocket session
    private var geminiTranscriber: GeminiLiveTranscriber?
    private let historyStore = DictationHistoryStore()

    // Audio capture & live streaming
    private var audioEngine: AVAudioEngine?
    private var audioFile: AVAudioFile?
    private var recordingURL: URL?
    private var recordingStartTime: CFAbsoluteTime = 0
    private var elapsedTimer: Timer?
    private var liveStreamTask: Task<Void, Never>?
    private var dismissTask: Task<Void, Never>?
    private var targetAppBeforeDictation: NSRunningApplication?
    private let livePCMBuffer = LivePCMBuffer()

    var whisperBinaryPath: String {
        let candidates = [
            "/opt/homebrew/bin/whisper-cli",
            "/usr/local/bin/whisper-cli"
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) ?? "/opt/homebrew/bin/whisper-cli"
    }

    var whisperServerBinaryPath: String {
        let candidates = [
            "/opt/homebrew/bin/whisper-server",
            "/usr/local/bin/whisper-server"
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) ?? "/opt/homebrew/bin/whisper-server"
    }

    var modelPath: String {
        if let custom = UserDefaults.standard.string(forKey: "mycast.dictation.modelPath"),
           !custom.isEmpty,
           FileManager.default.fileExists(atPath: custom) {
            return custom
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let defaultPath = "\(home)/Library/Application Support/Mycast/models/ggml-large-v3-turbo.bin"
        let candidates = [
            defaultPath,
            "\(home)/Library/Application Support/Mycast/models/ggml-base.en.bin"
        ]
        return candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) ?? defaultPath
    }

    var isLocalWhisperReady: Bool {
        (FileManager.default.isExecutableFile(atPath: whisperServerBinaryPath)
            || FileManager.default.isExecutableFile(atPath: whisperBinaryPath))
            && FileManager.default.fileExists(atPath: modelPath)
    }

    var canUseGemini: Bool {
        provider == .gemini && hasGeminiAPIKey
    }

    var isReady: Bool {
        canUseGemini || isLocalWhisperReady
    }

    var geminiCustomVocabularyList: [String] {
        var seen = Set<String>()
        var out: [String] = []
        if devVocabulary {
            for term in Self.defaultGeminiVocabTerms {
                let key = term.lowercased()
                if seen.insert(key).inserted {
                    out.append(term)
                }
            }
        }
        let userTerms = customVocabulary
            .split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for term in userTerms {
            let key = term.lowercased()
            if seen.insert(key).inserted {
                out.append(term)
            }
        }
        return Array(out.prefix(1000))
    }

    var activePrompt: String {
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
        syncLocalServerLifecycle()
        refreshHistoryCount()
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
        stopServer()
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
        for url in items where url.lastPathComponent.hasPrefix("mycast_dictation_") && url.pathExtension == "wav" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Keeps `whisper-server` warm only when local Whisper is the active engine (saves ~1.85 GB RAM while Gemini Live is active;
    /// local `whisper-cli` still handles automatic offline/error fallback seamlessly).
    private func syncLocalServerLifecycle() {
        if enabled && !canUseGemini && isLocalWhisperReady {
            ensureServerRunning()
        } else {
            stopServer()
        }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.enabledKey)
        if !value {
            cancelRecording()
        }
        syncLocalServerLifecycle()
    }

    func setProvider(_ next: DictationProvider) {
        provider = next
        UserDefaults.standard.set(next.rawValue, forKey: Self.providerKey)
        syncLocalServerLifecycle()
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
        syncLocalServerLifecycle()
    }

    func clearGeminiAPIKey() {
        _ = GeminiAPIKeyStore.delete()
        hasGeminiAPIKey = !GeminiAPIKeyStore.load().isEmpty
        geminiTestStatus = nil
        geminiTestSuccess = nil
        syncLocalServerLifecycle()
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

    func setLanguage(_ value: String) {
        language = value
        UserDefaults.standard.set(value, forKey: Self.languageKey)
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

    // MARK: - Warm Local whisper-server Daemon (127.0.0.1)

    func ensureServerRunning() {
        guard enabled,
              FileManager.default.isExecutableFile(atPath: whisperServerBinaryPath),
              FileManager.default.fileExists(atPath: modelPath) else {
            return
        }
        if let proc = serverProcess, proc.isRunning {
            return
        }

        let port = Self.pickFreeLocalPort()
        serverPort = port
        serverReady = false

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: whisperServerBinaryPath)
        var args = [
            "-m", modelPath,
            "--host", "127.0.0.1",
            "--port", "\(port)",
            "-l", language,
            "-nt",
            "-sns",
            "-t", "6"
        ]
        let prompt = activePrompt
        if !prompt.isEmpty {
            args.append(contentsOf: ["--prompt", prompt])
        }
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.serverReady = false
                if self.serverProcess === proc {
                    self.serverProcess = nil
                }
            }
        }

        do {
            try proc.run()
            serverProcess = proc
        } catch {
            serverProcess = nil
            serverReady = false
            return
        }

        serverHealthTask?.cancel()
        serverHealthTask = Task { [weak self] in
            for _ in 0..<40 {
                guard !Task.isCancelled else { return }
                if await Self.checkServerHealth(port: port) {
                    await MainActor.run { [weak self] in
                        guard let self, self.serverPort == port, self.serverProcess?.isRunning == true else { return }
                        self.serverReady = true
                    }
                    return
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    func stopServer() {
        serverHealthTask?.cancel()
        serverHealthTask = nil
        serverReady = false
        if let proc = serverProcess {
            proc.terminationHandler = nil
            if proc.isRunning {
                proc.terminate()
            }
            serverProcess = nil
        }
    }

    private static func pickFreeLocalPort() -> UInt16 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return 18177 }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        addr.sin_port = 0

        let bindOK = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard bindOK else { return 18177 }

        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameOK = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len) == 0
            }
        }
        guard nameOK else { return 18177 }
        return UInt16(bigEndian: addr.sin_port)
    }

    private nonisolated static let localSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg)
    }()

    private nonisolated static func checkServerHealth(port: UInt16) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.0
        do {
            let (_, resp) = try await localSession.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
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

        guard isReady else {
            showTransientState(.error("Add Gemini API key or local Whisper model"))
            return
        }
        syncLocalServerLifecycle()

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

    private func beginAudioCapture() {
        targetAppBeforeDictation = NSWorkspace.shared.frontmostApplication
        livePCMBuffer.reset()
        liveTranscript = ""
        isSpeaking = false

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 && inputFormat.channelCount > 0 else {
            showTransientState(.error("No audio input device"))
            return
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            showTransientState(.error("Audio converter init failed"))
            return
        }

        let wavURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycast_dictation_\(UUID().uuidString).wav")

        guard let outFile = try? AVAudioFile(
            forWriting: wavURL,
            settings: targetFormat.settings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        ) else {
            showTransientState(.error("Failed to create audio file"))
            return
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: wavURL.path)

        self.audioEngine = engine
        self.audioFile = outFile
        self.recordingURL = wavURL

        // Start Google Gemini Live streaming session if configured; keep local WAV recording active as automatic backup.
        geminiTranscriber?.cancel()
        geminiTranscriber = nil
        usingBackupEngine = false

        var activeGeminiSession: GeminiLiveTranscriber? = nil
        if canUseGemini {
            let apiKey = GeminiAPIKeyStore.load()
            if !apiKey.isEmpty {
                let vocab = geminiCustomVocabularyList
                let session = GeminiLiveTranscriber(
                    apiKey: apiKey,
                    language: language,
                    mode: geminiMode,
                    customVocabulary: vocab,
                    onUpdate: { [weak self] rawText in
                        Task { @MainActor [weak self] in
                            guard let self, case .recording = self.state else { return }
                            let cleaned = TranscriptPostProcessor.process(
                                Self.cleanTranscript(rawText),
                                devVocabulary: self.devVocabulary,
                                customVocabulary: self.customVocabulary,
                                customReplacements: self.customReplacements
                            )
                            if !cleaned.isEmpty && cleaned != self.liveTranscript {
                                self.liveTranscript = cleaned
                            }
                        }
                    },
                    onFailure: { [weak self] _ in
                        Task { @MainActor [weak self] in
                            guard let self, case .recording = self.state else { return }
                            self.geminiTranscriber = nil
                            self.usingBackupEngine = true
                            if self.isLocalWhisperReady {
                                self.ensureServerRunning()
                                self.startLiveStreamingLoop()
                            }
                        }
                    }
                )
                self.geminiTranscriber = session
                activeGeminiSession = session
            }
        } else if provider == .gemini {
            usingBackupEngine = true
        }

        let pcmAccumulator = livePCMBuffer
        let geminiTapRef = activeGeminiSession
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
                    try? outFile.write(from: outBuf)
                    pcmAccumulator.append(int16Buffer: outBuf)
                    if let geminiTapRef, let ptr = outBuf.int16ChannelData?[0] {
                        let byteCount = Int(outBuf.frameLength) * MemoryLayout<Int16>.size
                        geminiTapRef.appendPCM(bytes: ptr, count: byteCount, hasSpeech: rms > 0.012)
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
            geminiTranscriber?.cancel()
            geminiTranscriber = nil
            cleanupAudio(removeFile: true)
            showTransientState(.error("Mic start failed"))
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

        if activeGeminiSession == nil {
            startLiveStreamingLoop()
        }
    }

    private func startLiveStreamingLoop() {
        liveStreamTask?.cancel()
        let pcm = livePCMBuffer
        let lang = language
        let prompt = activePrompt

        liveStreamTask = Task { [weak self] in
            var lastSampleBytes = 0
            // Brief initial wait for the user to start speaking
            try? await Task.sleep(nanoseconds: 650_000_000)

            while !Task.isCancelled {
                guard let self else { return }
                guard case .recording = self.state else { return }

                let port = self.serverPort
                let ready = self.serverReady
                var audioSeconds: Double = 0
                if ready && port > 0 {
                    let (wav, totalBytes) = pcm.snapshotWAV(maxSeconds: 120)
                    audioSeconds = Double(totalBytes) / 32_000.0
                    // Require at least ~0.55s of audio and ~0.35s of new audio since last pass
                    if totalBytes >= 17_600 && (totalBytes - lastSampleBytes) >= 11_200 {
                        lastSampleBytes = totalBytes
                        if case .success(let raw) = await Self.transcribeViaServer(
                            port: port,
                            wavData: wav,
                            language: lang,
                            prompt: prompt
                        ) {
                            let cleaned = TranscriptPostProcessor.process(
                                Self.cleanTranscript(raw),
                                devVocabulary: self.devVocabulary,
                                customVocabulary: self.customVocabulary,
                                customReplacements: self.customReplacements
                            )
                            guard !Task.isCancelled else { return }
                            if case .recording = self.state, !cleaned.isEmpty, cleaned != self.liveTranscript {
                                self.liveTranscript = cleaned
                            }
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
        usingBackupEngine = false
        targetAppBeforeDictation = nil
        livePCMBuffer.reset()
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

        let activeGemini = geminiTranscriber
        geminiTranscriber = nil

        guard let wavURL = recordingURL else {
            activeGemini?.cancel()
            cancelRecording()
            return
        }
        cleanupAudio(removeFile: false)
        livePCMBuffer.reset()

        if soundEffects {
            NSSound(named: "Pop")?.play()
        }

        state = .transcribing
        let bin = whisperBinaryPath
        let model = modelPath
        let lang = language
        let prompt = activePrompt
        let shouldAutoPaste = autoPaste
        let targetApp = targetAppBeforeDictation
        targetAppBeforeDictation = nil
        let useServer = serverReady && serverPort > 0
        let port = serverPort
        let localReady = isLocalWhisperReady
        let startedAt = recordingStartTime
        let stoppedAt = CFAbsoluteTimeGetCurrent()
        let durationMs = max(0, Int((stoppedAt - startedAt) * 1000.0))
        let requestedProvider = provider
        let activeGeminiMode = geminiMode
        let shouldSaveHistory = saveHistory
        let shouldArchiveAudio = saveHistory && saveAudioClips
        let targetAppName = targetApp?.localizedName ?? ""
        let store = historyStore

        Task.detached(priority: .userInitiated) { [weak self] in
            var result: Result<String, NSError>? = nil
            var engineUsed = ""
            var modeUsed = "local"
            var usedBackup = (requestedProvider == .gemini && activeGemini == nil)

            // 1. Primary: Google Gemini Live (`gemini-transcribe-live-1`)
            if let activeGemini {
                if let geminiText = await activeGemini.finish(timeoutSeconds: 2.5),
                   !geminiText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result = .success(geminiText)
                    engineUsed = GeminiLiveTranscriber.modelID
                    modeUsed = activeGeminiMode.rawValue
                    usedBackup = false
                } else {
                    usedBackup = true
                }
            }

            // 2. Automatic backup: Local Whisper (`whisper-server` or `whisper-cli`) on the locally recorded WAV
            if result == nil {
                if localReady {
                    let wavData = try? Data(contentsOf: wavURL)
                    if useServer, let wavData, !wavData.isEmpty {
                        let serverRes = await Self.transcribeViaServer(
                            port: port,
                            wavData: wavData,
                            language: lang,
                            prompt: prompt
                        )
                        if case .success = serverRes {
                            result = serverRes
                            engineUsed = "whisper-server"
                        } else {
                            result = Self.runWhisperCLI(binary: bin, model: model, wavURL: wavURL, language: lang, prompt: prompt)
                            engineUsed = "whisper-cli"
                        }
                    } else {
                        result = Self.runWhisperCLI(binary: bin, model: model, wavURL: wavURL, language: lang, prompt: prompt)
                        engineUsed = "whisper-cli"
                    }
                    modeUsed = "local"
                } else {
                    result = .failure(NSError(domain: "MycastDictation", code: 20, userInfo: [
                        NSLocalizedDescriptionKey: "Gemini unavailable & no local Whisper backup"
                    ]))
                }
            }

            let latencyMs = max(0, Int((CFAbsoluteTimeGetCurrent() - stoppedAt) * 1000.0))
            let archivedAudioPath: String?
            if shouldArchiveAudio, case .success(let raw) = result, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                archivedAudioPath = DictationHistoryStore.archiveAudioClip(from: wavURL)
            } else {
                archivedAudioPath = nil
                try? FileManager.default.removeItem(at: wavURL)
            }

            let finalResult = result ?? .success("")
            let capturedEngine = engineUsed
            let capturedMode = modeUsed
            let capturedUsedBackup = usedBackup

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.usingBackupEngine = false
                switch finalResult {
                case .success(let rawText):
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
                            engine: capturedEngine,
                            mode: capturedMode,
                            language: lang,
                            usedBackup: capturedUsedBackup,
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
                case .failure(let err):
                    self.showTransientState(.error(err.localizedDescription))
                }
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

    private func showTransientState(_ next: DictationState) {
        state = next
        pillPanel?.showPill()
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 850_000_000)
            guard !Task.isCancelled else { return }
            self?.state = .idle
            self?.liveTranscript = ""
            self?.pillPanel?.hidePill()
        }
    }

    // MARK: - Warm HTTP Server & CLI Fallback Inference

    private nonisolated static func transcribeViaServer(
        port: UInt16,
        wavData: Data,
        language: String,
        prompt: String
    ) async -> Result<String, NSError> {
        guard let url = URL(string: "http://127.0.0.1:\(port)/inference") else {
            return .failure(NSError(domain: "MycastDictation", code: 10, userInfo: [NSLocalizedDescriptionKey: "Invalid server URL"]))
        }

        let boundary = "MycastWhisper-\(UUID().uuidString)"
        var body = Data()

        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("response_format", "json")
        appendField("temperature", "0.0")
        appendField("temperature_inc", "0.2")
        appendField("language", language)
        if !prompt.isEmpty {
            appendField("prompt", prompt)
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wavData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        do {
            let (data, resp) = try await localSession.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                return .failure(NSError(domain: "MycastDictation", code: 11, userInfo: [NSLocalizedDescriptionKey: "Whisper server error"]))
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let text = obj["text"] as? String {
                return .success(text)
            }
            if let plain = String(data: data, encoding: .utf8) {
                return .success(plain)
            }
            return .failure(NSError(domain: "MycastDictation", code: 12, userInfo: [NSLocalizedDescriptionKey: "Invalid response"]))
        } catch {
            return .failure(NSError(domain: "MycastDictation", code: 13, userInfo: [NSLocalizedDescriptionKey: "Server unreachable"]))
        }
    }

    private nonisolated static func runWhisperCLI(
        binary: String,
        model: String,
        wavURL: URL,
        language: String,
        prompt: String
    ) -> Result<String, NSError> {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        var args = [
            "-m", model,
            "-f", wavURL.path,
            "-l", language,
            "-nt",
            "-np",
            "-sns",
            "-t", "6"
        ]
        if !prompt.isEmpty {
            args.append(contentsOf: ["--prompt", prompt])
        }
        proc.arguments = args

        let stdout = Pipe()
        let stderr = Pipe()
        proc.standardOutput = stdout
        proc.standardError = stderr

        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return .failure(NSError(domain: "MycastDictation", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Failed to run whisper-cli"
            ]))
        }

        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        if proc.terminationStatus != 0 && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .failure(NSError(domain: "MycastDictation", code: Int(proc.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "Whisper failed (\(proc.terminationStatus))"
            ]))
        }
        return .success(text)
    }

    private nonisolated static func cleanTranscript(_ raw: String) -> String {
        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                !line.isEmpty
                && line != "[BLANK_AUDIO]"
                && line != "(blank audio)"
                && !(line.hasPrefix("[") && line.hasSuffix("]"))
            }
        var joined = lines.joined(separator: " ")
        while joined.contains("  ") {
            joined = joined.replacingOccurrences(of: "  ", with: " ")
        }
        joined = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizeCapsHallucination(joined)
    }

    /// Guards against Whisper large-v3-turbo occasionally lapsing into ALL-CAPS on long segments.
    /// Restores natural sentence case before `TranscriptPostProcessor` applies canonical dev casing.
    private nonisolated static func normalizeCapsHallucination(_ text: String) -> String {
        var letterCount = 0
        var upperCount = 0
        for ch in text {
            if ch.isLetter {
                letterCount += 1
                if ch.isUppercase { upperCount += 1 }
            }
        }
        guard letterCount >= 20, Double(upperCount) / Double(letterCount) > 0.85 else {
            return text
        }

        let lower = text.lowercased()
        var out = ""
        out.reserveCapacity(lower.count)
        var capitalizeNext = true
        for ch in lower {
            if capitalizeNext && ch.isLetter {
                out.append(contentsOf: ch.uppercased())
                capitalizeNext = false
            } else {
                out.append(ch)
                if ch == "." || ch == "!" || ch == "?" {
                    capitalizeNext = true
                }
            }
        }
        // Restore standalone pronoun "I" and contractions ("I'm", "I've", "I'll", "I'd")
        if let rx = try? NSRegularExpression(pattern: #"\bi(?=(?:\s|$|[.,!?;:]|'(?:m|ve|ll|d)\b))"#, options: []) {
            let range = NSRange(out.startIndex..., in: out)
            out = rx.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: "I")
        }
        return out
    }
}
