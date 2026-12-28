import Foundation
import Security

/// Transcription backend preference: Google Gemini Live (`gemini-transcribe-live-1`) by default,
/// with automatic local Whisper fallback if offline, unconfigured, or on any cloud error.
enum DictationProvider: String, CaseIterable, Identifiable {
    case gemini = "gemini"
    case local = "local"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .local: return "Local Whisper"
        }
    }
}

/// Output formatting mode for `gemini-transcribe-live-1`.
enum GeminiTranscribeMode: String, CaseIterable, Identifiable {
    case smart = "SMART"
    case verbatim = "VERBATIM"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .smart: return "Smart"
        case .verbatim: return "Verbatim"
        }
    }
}

/// Secure macOS Keychain storage for the user's Gemini API key (never written to UserDefaults or git).
enum GeminiAPIKeyStore {
    private static let service = "dev.mycast.app"
    private static let account = "gemini_api_key"

    static func load() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess,
           let data = result as? Data,
           let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !key.isEmpty {
            return key
        }
        if let env = ProcessInfo.processInfo.environment["GEMINI_API_KEY"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        return ""
    }

    static var isStoredInKeychain: Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func save(_ rawKey: String) -> Bool {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            return delete()
        }
        guard let data = key.data(using: .utf8) else { return false }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let updateAttrs: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    @discardableResult
    static func delete() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// Real-time bidirectional WebSocket client for Google's `gemini-transcribe-live-1` (`v1beta` `BidiGenerateContent`).
/// Streams 16 kHz mono 16-bit LE PCM in ~100 ms chunks and emits live interim + finalized transcripts.
final class GeminiLiveTranscriber: @unchecked Sendable {
    static let modelID = "gemini-transcribe-live-1"
    private static let chunkBytes = 3_200 // 100 ms of 16 kHz 16-bit mono PCM

    private static let wsSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 15
        return URLSession(configuration: cfg)
    }()

    private let lock = NSLock()
    private let mode: GeminiTranscribeMode
    private let onUpdate: @Sendable (String) -> Void
    private let onFailure: @Sendable (String) -> Void

    private var wsTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var setupComplete = false
    private var closed = false
    private var failed = false

    private var pendingPCM = Data()
    private var committedText = ""
    private var interimText = ""
    private var hasUnfinalizedSpeech = false
    private var receivedFinalAfterStreamEnd = false
    private var streamEnded = false
    private var finishContinuation: CheckedContinuation<String?, Never>?

    init(
        apiKey: String,
        language: String,
        mode: GeminiTranscribeMode,
        customVocabulary: [String],
        onUpdate: @escaping @Sendable (String) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) {
        self.mode = mode
        self.onUpdate = onUpdate
        self.onFailure = onFailure

        guard let url = Self.makeEndpointURL(apiKey: apiKey) else {
            self.failed = true
            onFailure("Invalid Gemini endpoint")
            return
        }

        let task = Self.wsSession.webSocketTask(with: url)
        self.wsTask = task
        task.resume()

        // Send initial setup payload immediately on connection open
        let setupJSON = Self.buildSetupMessage(
            language: language,
            mode: mode,
            customVocabulary: customVocabulary
        )
        if let setupText = setupJSON {
            task.send(.string(setupText)) { [weak self] err in
                if let err {
                    self?.handleTransportError("Gemini setup failed: \(err.localizedDescription)")
                }
            }
        }

        self.receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task)
        }
    }

    /// Appends raw 16 kHz mono Int16 PCM bytes from the CoreAudio tap and flushes in ~100 ms frames.
    func appendPCM(bytes: UnsafeRawPointer, count: Int, hasSpeech: Bool = true) {
        guard count > 0 else { return }
        var chunksToSend: [Data] = []
        var taskRef: URLSessionWebSocketTask?

        lock.lock()
        guard !closed && !failed && !streamEnded else {
            lock.unlock()
            return
        }
        if hasSpeech {
            hasUnfinalizedSpeech = true
        }
        pendingPCM.append(bytes.assumingMemoryBound(to: UInt8.self), count: count)
        if setupComplete, let ws = wsTask {
            taskRef = ws
            while pendingPCM.count >= Self.chunkBytes {
                chunksToSend.append(Data(pendingPCM.prefix(Self.chunkBytes)))
                pendingPCM.removeFirst(Self.chunkBytes)
            }
        }
        lock.unlock()

        if let ws = taskRef {
            for chunk in chunksToSend {
                sendAudioChunk(chunk, over: ws)
            }
        }
    }

    /// Signals end-of-speech (`audioStreamEnd: true`), returning immediately (~0 ms) if Gemini's VAD
    /// already finalized the last spoken turn with no subsequent speech, or waiting briefly for the final turn.
    func finish(timeoutSeconds: Double = 2.5) async -> String? {
        let state = lock.withLock { () -> (failed: Bool, immediate: String?, remaining: Data, ws: URLSessionWebSocketTask?, effectiveTimeout: Double) in
            let isBad = failed || closed || wsTask == nil
            if isBad { return (true, nil, Data(), nil, timeoutSeconds) }
            streamEnded = true
            let rem = pendingPCM
            pendingPCM.removeAll(keepingCapacity: false)

            let current = currentCombinedTextLocked()
            // Fast path: Gemini already finalized the turn and no speech occurred afterwards -> return in 0 ms!
            if receivedFinalAfterStreamEnd || (!committedText.isEmpty && interimText.isEmpty && !hasUnfinalizedSpeech) {
                return (false, current, Data(), nil, 0)
            }

            // Cap timeout tightly when we already have live text so stop never stalls for 3.5s.
            let cap = current.isEmpty ? timeoutSeconds : min(timeoutSeconds, 1.2)
            return (false, nil, rem, wsTask, cap)
        }

        if state.failed {
            cancel()
            return nil
        }

        if let immediateText = state.immediate {
            cancel()
            return immediateText
        }

        if let ws = state.ws {
            if !state.remaining.isEmpty {
                sendAudioChunk(state.remaining, over: ws)
            }
            let endMsg = #"{"realtimeInput":{"audioStreamEnd":true}}"#
            ws.send(.string(endMsg)) { [weak self] err in
                if let err {
                    self?.handleTransportError("Stream end failed: \(err.localizedDescription)")
                }
            }
        }

        let waitSeconds = state.effectiveTimeout
        let result: String? = await withCheckedContinuation { cont in
            let immediate: (done: Bool, value: String?) = lock.withLock {
                if failed { return (true, nil) }
                if receivedFinalAfterStreamEnd || closed {
                    return (true, currentCombinedTextLocked())
                }
                finishContinuation = cont
                return (false, nil)
            }
            if immediate.done {
                cont.resume(returning: immediate.value)
                return
            }

            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(waitSeconds * 1_000_000_000))
                self?.resolveFinishOnTimeout()
            }
        }

        cancel()
        return result
    }

    func cancel() {
        var contToResume: CheckedContinuation<String?, Never>?
        var wsToClose: URLSessionWebSocketTask?

        lock.lock()
        closed = true
        wsToClose = wsTask
        wsTask = nil
        pendingPCM.removeAll(keepingCapacity: false)
        contToResume = finishContinuation
        finishContinuation = nil
        lock.unlock()

        receiveTask?.cancel()
        receiveTask = nil
        wsToClose?.cancel(with: .normalClosure, reason: nil)
        contToResume?.resume(returning: nil)
    }

    /// Lightweight connectivity & API-key verification against `gemini-transcribe-live-1`.
    static func testConnection(apiKey: String) async -> Result<Void, NSError> {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = makeEndpointURL(apiKey: trimmed) else {
            return .failure(NSError(domain: "MycastGemini", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Enter a valid Gemini API key first"
            ]))
        }

        let task = wsSession.webSocketTask(with: url)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }

        guard let setupText = buildSetupMessage(language: "en", mode: .smart, customVocabulary: []) else {
            return .failure(NSError(domain: "MycastGemini", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Failed to build setup payload"
            ]))
        }

        do {
            try await task.send(.string(setupText))
            let msg = try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
                group.addTask { try await task.receive() }
                group.addTask {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                    throw NSError(domain: "MycastGemini", code: 3, userInfo: [
                        NSLocalizedDescriptionKey: "Connection timed out (5s)"
                    ])
                }
                guard let first = try await group.next() else {
                    throw NSError(domain: "MycastGemini", code: 4, userInfo: [
                        NSLocalizedDescriptionKey: "No response from Gemini"
                    ])
                }
                group.cancelAll()
                return first
            }

            let data: Data
            switch msg {
            case .string(let s): data = Data(s.utf8)
            case .data(let d): data = d
            @unknown default: data = Data()
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               obj["setupComplete"] != nil {
                return .success(())
            }
            let detail = String(data: data, encoding: .utf8) ?? "Unexpected response"
            return .failure(NSError(domain: "MycastGemini", code: 5, userInfo: [
                NSLocalizedDescriptionKey: detail.prefix(120).description
            ]))
        } catch {
            return .failure(NSError(domain: "MycastGemini", code: 6, userInfo: [
                NSLocalizedDescriptionKey: error.localizedDescription
            ]))
        }
    }

    // MARK: - Private WebSocket Internals

    private static func makeEndpointURL(apiKey: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "wss"
        comps.host = "generativelanguage.googleapis.com"
        comps.path = "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        comps.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        return comps.url
    }

    private static func buildSetupMessage(
        language: String,
        mode: GeminiTranscribeMode,
        customVocabulary: [String]
    ) -> String? {
        var transcriptionConfig: [String: Any] = [
            "mode": mode.rawValue,
            "languageCodes": language == "en" ? ["en-US"] : []
        ]
        if !customVocabulary.isEmpty {
            transcriptionConfig["customVocabulary"] = Array(customVocabulary.prefix(1000))
        }
        let payload: [String: Any] = [
            "setup": [
                "model": "models/\(modelID)",
                "generationConfig": [
                    "responseModalities": ["TEXT"]
                ],
                "inputAudioTranscription": transcriptionConfig
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }

    private func sendAudioChunk(_ chunk: Data, over ws: URLSessionWebSocketTask) {
        let b64 = chunk.base64EncodedString()
        let json = #"{"realtimeInput":{"audio":{"data":""# + b64 + #"","mimeType":"audio/pcm;rate=16000"}}}"#
        ws.send(.string(json)) { [weak self] err in
            if let err {
                self?.handleTransportError("Audio send failed: \(err.localizedDescription)")
            }
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                let data: Data
                switch message {
                case .string(let s): data = Data(s.utf8)
                case .data(let d): data = d
                @unknown default: continue
                }
                handleServerJSON(data)
            } catch {
                let outcome = lock.withLock { () -> (closed: Bool, streamEnded: Bool, text: String, cont: CheckedContinuation<String?, Never>?) in
                    let c = closed
                    let s = streamEnded
                    let t = currentCombinedTextLocked()
                    let cont = finishContinuation
                    finishContinuation = nil
                    if !c && !s {
                        failed = true
                    }
                    return (c, s, t, cont)
                }

                if outcome.streamEnded {
                    outcome.cont?.resume(returning: outcome.text.isEmpty ? nil : outcome.text)
                } else if !outcome.closed {
                    outcome.cont?.resume(returning: nil)
                    onFailure(error.localizedDescription)
                }
                return
            }
        }
    }

    private func handleServerJSON(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        if obj["setupComplete"] != nil {
            var bufferedChunks: [Data] = []
            var taskRef: URLSessionWebSocketTask?

            lock.lock()
            setupComplete = true
            taskRef = wsTask
            while pendingPCM.count >= Self.chunkBytes {
                bufferedChunks.append(Data(pendingPCM.prefix(Self.chunkBytes)))
                pendingPCM.removeFirst(Self.chunkBytes)
            }
            lock.unlock()

            if let ws = taskRef {
                for chunk in bufferedChunks {
                    sendAudioChunk(chunk, over: ws)
                }
            }
            return
        }

        guard let sc = obj["serverContent"] as? [String: Any] else { return }

        var displayUpdate: String?
        var finishResult: (CheckedContinuation<String?, Never>, String)?

        lock.lock()
        if let interim = sc["interimInputTranscription"] as? [String: Any],
           let text = interim["text"] as? String {
            interimText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !interimText.isEmpty {
                hasUnfinalizedSpeech = true
            }
            displayUpdate = currentCombinedTextLocked()
        }

        if let finalObj = sc["inputTranscription"] as? [String: Any] {
            let text = (finalObj["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            switch mode {
            case .smart:
                // Per Gemini Live Transcribe docs: SMART returns the full cumulative transcript; replace, don't append.
                committedText = text
            case .verbatim:
                if !text.isEmpty {
                    committedText = committedText.isEmpty ? text : "\(committedText) \(text)"
                }
            }
            interimText = ""
            hasUnfinalizedSpeech = false
            displayUpdate = currentCombinedTextLocked()
            if streamEnded {
                receivedFinalAfterStreamEnd = true
            }
        }

        let turnDone = (sc["turnComplete"] as? Bool == true) || (sc["generationComplete"] as? Bool == true)
        if streamEnded && (receivedFinalAfterStreamEnd || turnDone) {
            receivedFinalAfterStreamEnd = true
            if let cont = finishContinuation {
                finishContinuation = nil
                finishResult = (cont, currentCombinedTextLocked())
            }
        }
        lock.unlock()

        if let displayUpdate, !displayUpdate.isEmpty {
            onUpdate(displayUpdate)
        }
        if let (cont, text) = finishResult {
            cont.resume(returning: text)
        }
    }

    private func handleTransportError(_ reason: String) {
        var contToResume: CheckedContinuation<String?, Never>?
        var shouldNotify = false

        lock.lock()
        if !closed && !failed {
            failed = true
            shouldNotify = true
            contToResume = finishContinuation
            finishContinuation = nil
        }
        lock.unlock()

        contToResume?.resume(returning: nil)
        if shouldNotify {
            onFailure(reason)
        }
    }

    private func resolveFinishOnTimeout() {
        var contToResume: CheckedContinuation<String?, Never>?
        var text = ""

        lock.lock()
        if let cont = finishContinuation {
            finishContinuation = nil
            contToResume = cont
            text = currentCombinedTextLocked()
        }
        lock.unlock()

        if let cont = contToResume {
            cont.resume(returning: text.isEmpty ? nil : text)
        }
    }

    /// Must be called with `lock` held.
    private func currentCombinedTextLocked() -> String {
        let c = committedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let i = interimText.trimmingCharacters(in: .whitespacesAndNewlines)
        if c.isEmpty { return i }
        if i.isEmpty { return c }
        // In SMART mode, interim may occasionally repeat or start with committed text; avoid duplication.
        if i.lowercased().hasPrefix(c.lowercased()) {
            return i
        }
        return "\(c) \(i)"
    }
}
