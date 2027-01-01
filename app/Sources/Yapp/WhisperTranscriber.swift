import Darwin
import Foundation

/// Local whisper.cpp engine: a warm `whisper-server` on 127.0.0.1, with `whisper-cli` as its fallback.
@MainActor
final class WhisperTranscriber {
    private let onReadyChange: (Bool) -> Void
    private var serverProcess: Process?
    private var serverHealthTask: Task<Void, Never>?
    private(set) var serverPort: UInt16 = 0
    private(set) var serverReady = false {
        didSet { onReadyChange(serverReady) }
    }

    init(onReadyChange: @escaping (Bool) -> Void) {
        self.onReadyChange = onReadyChange
    }

    var cliBinaryPath: String {
        let candidates = [
            "/opt/homebrew/bin/whisper-cli",
            "/usr/local/bin/whisper-cli"
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) ?? "/opt/homebrew/bin/whisper-cli"
    }

    var serverBinaryPath: String {
        let candidates = [
            "/opt/homebrew/bin/whisper-server",
            "/usr/local/bin/whisper-server"
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) ?? "/opt/homebrew/bin/whisper-server"
    }

    var modelPath: String {
        if let custom = UserDefaults.standard.string(forKey: "yapp.dictation.modelPath"),
           !custom.isEmpty,
           FileManager.default.fileExists(atPath: custom) {
            return custom
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let defaultPath = "\(home)/Library/Application Support/Yapp/models/ggml-large-v3-turbo.bin"
        let candidates = [
            defaultPath,
            "\(home)/Library/Application Support/Yapp/models/ggml-base.en.bin"
        ]
        return candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) ?? defaultPath
    }

    var isInstalled: Bool {
        (FileManager.default.isExecutableFile(atPath: serverBinaryPath)
            || FileManager.default.isExecutableFile(atPath: cliBinaryPath))
            && FileManager.default.fileExists(atPath: modelPath)
    }

    func ensureServerRunning(language: String, prompt: String) {
        guard FileManager.default.isExecutableFile(atPath: serverBinaryPath),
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
        proc.executableURL = URL(fileURLWithPath: serverBinaryPath)
        var args = [
            "-m", modelPath,
            "--host", "127.0.0.1",
            "--port", "\(port)",
            "-l", language,
            "-nt",
            "-sns",
            "-t", "6"
        ]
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

    func stop() {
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

    // MARK: - Inference

    /// Transcribes a finished recording, preferring the warm server when `port` is given.
    nonisolated static func transcribe(
        wavURL: URL,
        port: UInt16?,
        binary: String,
        model: String,
        language: String,
        prompt: String
    ) async -> (result: Result<String, NSError>, engine: String) {
        if let port, let wav = try? Data(contentsOf: wavURL), !wav.isEmpty {
            let res = await transcribeViaServer(port: port, wavData: wav, language: language, prompt: prompt)
            if case .success = res { return (res, "whisper-server") }
        }
        return (
            runWhisperCLI(binary: binary, model: model, wavURL: wavURL, language: language, prompt: prompt),
            "whisper-cli"
        )
    }

    nonisolated static func transcribeViaServer(
        port: UInt16,
        wavData: Data,
        language: String,
        prompt: String
    ) async -> Result<String, NSError> {
        guard let url = URL(string: "http://127.0.0.1:\(port)/inference") else {
            return .failure(NSError(domain: "YappDictation", code: 10, userInfo: [NSLocalizedDescriptionKey: "Invalid server URL"]))
        }

        let boundary = "YappWhisper-\(UUID().uuidString)"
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
                return .failure(NSError(domain: "YappDictation", code: 11, userInfo: [NSLocalizedDescriptionKey: "Whisper server error"]))
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let text = obj["text"] as? String {
                return .success(text)
            }
            if let plain = String(data: data, encoding: .utf8) {
                return .success(plain)
            }
            return .failure(NSError(domain: "YappDictation", code: 12, userInfo: [NSLocalizedDescriptionKey: "Invalid response"]))
        } catch {
            return .failure(NSError(domain: "YappDictation", code: 13, userInfo: [NSLocalizedDescriptionKey: "Server unreachable"]))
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
        proc.standardOutput = stdout
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return .failure(NSError(domain: "YappDictation", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Failed to run whisper-cli"
            ]))
        }

        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        if proc.terminationStatus != 0 && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .failure(NSError(domain: "YappDictation", code: Int(proc.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "Whisper failed (\(proc.terminationStatus))"
            ]))
        }
        return .success(text)
    }

    nonisolated static func cleanTranscript(_ raw: String) -> String {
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
