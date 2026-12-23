import AVFoundation
import AppKit
import Foundation

enum DictationState: Equatable {
    case idle
    case recording(elapsed: TimeInterval)
    case transcribing
    case copied(preview: String)
    case error(String)
}

/// Offline local Whisper.cpp (Metal GPU) dictation engine triggered by standalone Right ⌘ tap.
/// Records 16kHz mono PCM WAV via AVAudioEngine and transcribes using whisper-cli.
@MainActor
final class DictationManager: ObservableObject {
    @Published var state: DictationState = .idle
    @Published var levels: [CGFloat] = Array(repeating: 0.12, count: 9)
    @Published var enabled: Bool = UserDefaults.standard.object(forKey: "mycast.dictation.enabled") == nil
        ? true
        : UserDefaults.standard.bool(forKey: "mycast.dictation.enabled")
    @Published var autoPaste: Bool = UserDefaults.standard.object(forKey: "mycast.dictation.autoPaste") == nil
        ? true
        : UserDefaults.standard.bool(forKey: "mycast.dictation.autoPaste")
    @Published var soundEffects: Bool = UserDefaults.standard.object(forKey: "mycast.dictation.sounds") == nil
        ? true
        : UserDefaults.standard.bool(forKey: "mycast.dictation.sounds")
    @Published var language: String = UserDefaults.standard.string(forKey: "mycast.dictation.language") ?? "en"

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

    // Audio capture
    private var audioEngine: AVAudioEngine?
    private var audioFile: AVAudioFile?
    private var recordingURL: URL?
    private var recordingStartTime: CFAbsoluteTime = 0
    private var elapsedTimer: Timer?
    private var dismissTask: Task<Void, Never>?
    private weak var targetAppBeforeDictation: NSRunningApplication?

    // Cached binary + model paths
    var whisperBinaryPath: String {
        let candidates = [
            "/opt/homebrew/bin/whisper-cli",
            "/usr/local/bin/whisper-cli"
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) ?? "/opt/homebrew/bin/whisper-cli"
    }

    var modelPath: String {
        if let custom = UserDefaults.standard.string(forKey: "mycast.dictation.modelPath"),
           !custom.isEmpty,
           FileManager.default.fileExists(atPath: custom) {
            return custom
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/Library/Application Support/Mycast/models/ggml-large-v3-turbo.bin",
            "\(home)/Library/Application Support/superwhisper/ggml-large-v3-turbo.bin",
            "\(home)/superwhisper/models/ggml-large-v3-turbo.bin"
        ]
        return candidates.first(where: { FileManager.default.fileExists(atPath: $0) })
            ?? "\(home)/Library/Application Support/superwhisper/ggml-large-v3-turbo.bin"
    }

    var isReady: Bool {
        FileManager.default.isExecutableFile(atPath: whisperBinaryPath)
            && FileManager.default.fileExists(atPath: modelPath)
    }

    init(clipboardMonitor: ClipboardMonitor) {
        self.clipboardMonitor = clipboardMonitor
        self.pillPanel = DictationPillPanel(manager: self)
        Self.cleanupStaleTempRecordings()
        installRightCommandMonitors()
    }

    func shutdown() {
        cancelRecording()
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

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: "mycast.dictation.enabled")
        if !value { cancelRecording() }
    }

    func setAutoPaste(_ value: Bool) {
        autoPaste = value
        UserDefaults.standard.set(value, forKey: "mycast.dictation.autoPaste")
    }

    func setSoundEffects(_ value: Bool) {
        soundEffects = value
        UserDefaults.standard.set(value, forKey: "mycast.dictation.sounds")
    }

    func setLanguage(_ value: String) {
        language = value
        UserDefaults.standard.set(value, forKey: "mycast.dictation.language")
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
            // Another modifier was pressed while Right ⌘ was held
            rightCmdCancelled = true
        }
    }

    // MARK: - Recording Lifecycle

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

        guard FileManager.default.isExecutableFile(atPath: whisperBinaryPath) else {
            showTransientState(.error("whisper-cli not found"))
            return
        }
        guard FileManager.default.fileExists(atPath: modelPath) else {
            showTransientState(.error("Whisper model missing"))
            return
        }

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

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 && inputFormat.channelCount > 0 else {
            showTransientState(.error("No audio input device"))
            return
        }

        // Whisper expects 16 kHz mono 16-bit signed integer PCM WAV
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

        var lastLevelEmit: CFAbsoluteTime = 0
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            // Compute RMS level for waveform UI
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

            let ratio = 16_000.0 / inputFormat.sampleRate
            let outCap = AVAudioFrameCount(max(1, Int(Double(buffer.frameLength) * ratio) + 64))
            if let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) {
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
                }
            }

            // Throttle MainActor UI dispatches to ~16 Hz to avoid flooding from CoreAudio thread
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastLevelEmit >= 0.06 {
                lastLevelEmit = now
                let normalized = min(1.0, max(0.14, CGFloat(rms * 24.0)))
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    var next = self.levels
                    next.removeFirst()
                    next.append(normalized)
                    self.levels = next
                }
            }
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            cleanupAudio(removeFile: true)
            showTransientState(.error("Mic start failed"))
            return
        }

        if soundEffects {
            NSSound(named: "Tink")?.play()
        }

        recordingStartTime = CFAbsoluteTimeGetCurrent()
        levels = Array(repeating: 0.14, count: 9)
        state = .recording(elapsed: 0)
        pillPanel?.showPill()

        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, case .recording = self.state else { return }
                let dt = CFAbsoluteTimeGetCurrent() - self.recordingStartTime
                self.state = .recording(elapsed: dt)
            }
        }
    }

    func cancelRecording() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        cleanupAudio(removeFile: true)
        state = .idle
        pillPanel?.hidePill()
    }

    func stopAndTranscribe() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        guard let wavURL = recordingURL else {
            cancelRecording()
            return
        }
        cleanupAudio(removeFile: false)

        if soundEffects {
            NSSound(named: "Pop")?.play()
        }

        state = .transcribing
        let bin = whisperBinaryPath
        let model = modelPath
        let lang = language
        let shouldAutoPaste = autoPaste
        let targetApp = targetAppBeforeDictation

        Task.detached(priority: .userInitiated) { [weak self] in
            let result = Self.runWhisperCLI(binary: bin, model: model, wavURL: wavURL, language: lang)
            try? FileManager.default.removeItem(at: wavURL)

            await MainActor.run { [weak self] in
                guard let self else { return }
                switch result {
                case .success(let rawText):
                    let cleaned = Self.cleanTranscript(rawText)
                    if cleaned.isEmpty {
                        self.showTransientState(.error("No speech detected"))
                        return
                    }
                    if shouldAutoPaste {
                        self.clipboardMonitor.writeToPasteboard(cleaned, suppressRecord: false)
                        if let app = targetApp, !app.isActive,
                           app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                            app.activate()
                        }
                        if WindowManager.isAccessibilityTrusted {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                ClipboardMonitor.sendCommandV()
                            }
                        }
                    } else {
                        self.clipboardMonitor.writeToPasteboard(cleaned, suppressRecord: false)
                    }
                    let preview = cleaned.count > 28 ? String(cleaned.prefix(28)) + "…" : cleaned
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
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            self?.state = .idle
            self?.pillPanel?.hidePill()
        }
    }

    private nonisolated static func runWhisperCLI(
        binary: String,
        model: String,
        wavURL: URL,
        language: String
    ) -> Result<String, NSError> {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = [
            "-m", model,
            "-f", wavURL.path,
            "-l", language,
            "-nt",
            "-np",
            "-sns",
            "-t", "6"
        ]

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
        return joined.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
