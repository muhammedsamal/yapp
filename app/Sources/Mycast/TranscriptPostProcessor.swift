import Foundation

struct DictationReplacementRule: Identifiable, Codable, Equatable {
    let id: UUID
    var from: String
    var to: String

    init(id: UUID = UUID(), from: String, to: String) {
        self.id = id
        self.from = from
        self.to = to
    }
}

/// Fast (<0.2ms) local post-transcription processor that applies:
/// 1. User-defined exact/phrase replacements
/// 2. Built-in software-engineering phonetic ASR fixes (e.g. "cube control" -> "kubectl", "sequel lite" -> "SQLite")
/// 3. Canonical developer casing (~200 curated SWE terms + user Custom Dictionary exact casing)
///
/// Works alongside Whisper's 224-token `--prompt` limit so thousands of technical terms can be normalized accurately.
enum TranscriptPostProcessor {
    private struct CompiledRule: Sendable {
        let regex: NSRegularExpression
        let replacement: String
    }

    private struct CustomCacheKey: Equatable {
        let customVocabulary: String
        let customReplacements: [DictationReplacementRule]
    }

    private struct CompiledCustomSet {
        let replacementRules: [CompiledRule]
        let phraseRules: [CompiledRule]
        let tokenOverrides: [String: String]
    }

    private final class CustomRuleCache: @unchecked Sendable {
        private let lock = NSLock()
        private var lastKey: CustomCacheKey?
        private var lastCompiled: CompiledCustomSet?

        func get(
            customVocabulary: String,
            customReplacements: [DictationReplacementRule]
        ) -> CompiledCustomSet {
            let key = CustomCacheKey(
                customVocabulary: customVocabulary,
                customReplacements: customReplacements
            )
            lock.lock()
            if key == lastKey, let cached = lastCompiled {
                lock.unlock()
                return cached
            }
            lock.unlock()

            var repRules: [CompiledRule] = []
            repRules.reserveCapacity(customReplacements.count)
            for rule in customReplacements {
                let from = rule.from.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !from.isEmpty else { continue }
                let escaped = NSRegularExpression.escapedPattern(for: from)
                if let rx = try? NSRegularExpression(pattern: #"\b"# + escaped + #"\b"#, options: [.caseInsensitive]) {
                    let template = NSRegularExpression.escapedTemplate(for: rule.to)
                    repRules.append(CompiledRule(regex: rx, replacement: template))
                }
            }

            var phraseRules: [CompiledRule] = []
            var tokenOverrides: [String: String] = [:]
            let customTerms = customVocabulary
                .split(whereSeparator: { $0 == "," || $0 == "\n" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            for term in customTerms {
                if !term.contains(" ") {
                    tokenOverrides[term.lowercased()] = term
                    let splitCamel = TranscriptPostProcessor.splitCamelCase(term)
                    if splitCamel.contains(" ") {
                        let escaped = NSRegularExpression.escapedPattern(for: splitCamel)
                        if let rx = try? NSRegularExpression(pattern: #"\b"# + escaped + #"\b"#, options: [.caseInsensitive]) {
                            let tpl = NSRegularExpression.escapedTemplate(for: term)
                            phraseRules.append(CompiledRule(regex: rx, replacement: tpl))
                        }
                    }
                } else {
                    let escaped = NSRegularExpression.escapedPattern(for: term)
                    if let rx = try? NSRegularExpression(pattern: #"\b"# + escaped + #"\b"#, options: [.caseInsensitive]) {
                        let tpl = NSRegularExpression.escapedTemplate(for: term)
                        phraseRules.append(CompiledRule(regex: rx, replacement: tpl))
                    }
                }
            }

            let compiled = CompiledCustomSet(
                replacementRules: repRules,
                phraseRules: phraseRules,
                tokenOverrides: tokenOverrides
            )
            lock.lock()
            lastKey = key
            lastCompiled = compiled
            lock.unlock()
            return compiled
        }
    }

    private static let customCache = CustomRuleCache()

    /// Built-in phonetic & spacing fixes for common Whisper / macOS ASR mishearings in software engineering.
    private static let builtInPhraseRules: [CompiledRule] = {
        let pairs: [(String, String)] = [
            // Web & JS/TS ecosystem
            (#"\bnext\s*(?:\.|\s+dot\s+)?\s*js\b"#, "Next.js"),
            (#"\bnode\s*(?:\.|\s+dot\s+)?\s*js\b"#, "Node.js"),
            (#"\bthree\s*(?:\.|\s+dot\s+)?\s*js\b"#, "Three.js"),
            (#"\breact\s+js\b"#, "React.js"),
            (#"\bvue\s+js\b"#, "Vue.js"),
            (#"\bnuxt\s+js\b"#, "Nuxt.js"),
            (#"\bexpress\s+js\b"#, "Express.js"),
            (#"\bnest\s+js\b"#, "NestJS"),
            (#"\btype\s+script\b"#, "TypeScript"),
            (#"\bjava\s+script\b"#, "JavaScript"),
            (#"\btailwind\s+css\b"#, "Tailwind CSS"),
            (#"\bshad\s*cn(?:\s+ui)?\b"#, "shadcn/ui"),

            // Apple / Native / Systems
            (#"\bswift\s+ui\b"#, "SwiftUI"),
            (#"\bapp\s+kit\b"#, "AppKit"),
            (#"\bui\s+kit\b"#, "UIKit"),
            (#"\bevent\s+kit\b"#, "EventKit"),
            (#"\bcore\s+ml\b"#, "CoreML"),
            (#"\bmac\s+os\b"#, "macOS"),
            (#"\bmetal\s+gpu\b"#, "Metal GPU"),
            (#"\bx\s+code\b"#, "Xcode"),
            (#"\bhome\s+brew\b"#, "Homebrew"),

            // APIs, Web & Protocols
            (#"\bfast\s+api\b"#, "FastAPI"),
            (#"\bgraph\s+ql\b"#, "GraphQL"),
            (#"\brest\s+api\b"#, "REST API"),
            (#"\bweb\s+sockets\b"#, "WebSockets"),
            (#"\bweb\s+socket\b"#, "WebSocket"),
            (#"\bweb\s+rtc\b"#, "WebRTC"),
            (#"\bweb\s+gl\b"#, "WebGL"),
            (#"\bweb\s+gpu\b"#, "WebGPU"),
            (#"\bweb\s+assembly\b"#, "WebAssembly"),
            (#"\bo\s+auth\b"#, "OAuth"),
            (#"\boh\s+auth\b"#, "OAuth"),
            (#"\bg\s+rpc\b"#, "gRPC"),
            (#"\bt\s+rpc\b"#, "tRPC"),
            (#"\bci\s+cd\b"#, "CI/CD"),
            (#"\bci/cd\b"#, "CI/CD"),

            // Databases & Cloud / DevOps
            (#"\bpost\s*gres\s*ql\b"#, "PostgreSQL"),
            (#"\bpost\s+gress?\b"#, "PostgreSQL"),
            (#"\bsequel\s+lite\b"#, "SQLite"),
            (#"\bsql\s+lite\b"#, "SQLite"),
            (#"\bmy\s+sequel\b"#, "MySQL"),
            (#"\bmy\s+sql\b"#, "MySQL"),
            (#"\bmongo\s+db\b"#, "MongoDB"),
            (#"\bdynamo\s+db\b"#, "DynamoDB"),
            (#"\bduck\s+db\b"#, "DuckDB"),
            (#"\bsupa\s+base\b"#, "Supabase"),
            (#"\bfire\s+base\b"#, "Firebase"),
            (#"\bcloud\s+flare\b"#, "Cloudflare"),
            (#"\bcube\s+(?:ctl|control|cuttle)\b"#, "kubectl"),
            (#"\bkube\s+(?:ctl|control|cuttle)\b"#, "kubectl"),
            (#"\bk\s*8\s*s\b"#, "K8s"),

            // AI / ML / Tools
            (#"\bopen\s+ai\b"#, "OpenAI"),
            (#"\bchat\s+gpt\b"#, "ChatGPT"),
            (#"\bdeep\s+seek\b"#, "DeepSeek"),
            (#"\bhugging\s+face\b"#, "Hugging Face"),
            (#"\blang\s+chain\b"#, "LangChain"),
            (#"\bwhisper\s+(?:dot\s+)?cpp\b"#, "whisper.cpp"),
            (#"\bllama\s+(?:dot\s+)?cpp\b"#, "llama.cpp"),
            (#"\bf\s*f\s*mpeg\b"#, "FFmpeg"),

            // Git / CLI / Dev Jargon
            (#"\b(?:get|git)\s+hub\b"#, "GitHub"),
            (#"\bgit\s+lab\b"#, "GitLab"),
            (#"\bgh\s+cli\b"#, "gh CLI"),
            (#"\bv\s*s\s+code\b"#, "VS Code"),
            (#"\bdev\s+tools\b"#, "DevTools"),
            (#"\basync\s+await\b"#, "async/await"),
            (#"\bmono\s+repo\b"#, "monorepo"),
            (#"\bmicro\s+services\b"#, "microservices"),
            (#"\bmicro\s+service\b"#, "microservice"),
            (#"\bweb\s+hooks\b"#, "webhooks"),
            (#"\bweb\s+hook\b"#, "webhook"),
            (#"\bend\s+points\b"#, "endpoints"),
            (#"\bend\s+point\b"#, "endpoint"),
            (#"\blocal\s+host\b"#, "localhost"),
            (#"\bcode\s+base\b"#, "codebase"),
            (#"\bread\s+me\b"#, "README"),
            (#"\bwhite\s+coded\b"#, "vibe-coded"),
            (#"\bvibe\s+coded\b"#, "vibe-coded"),
            (#"\bwhite\s+coding\b"#, "vibe coding"),
            (#"\bmy\s+cast\b"#, "Mycast"),
            (#"\bray\s+cast\b"#, "Raycast"),
            (#"\bclean\s+shot\b"#, "CleanShot"),
            (#"\bghost\s+tea\b"#, "Ghostty"),
            (#"\btail\s+scale\b"#, "Tailscale"),
            (#"\btl\s+draw\b"#, "tldraw"),
        ]

        return pairs.compactMap { pattern, rep in
            guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                return nil
            }
            return CompiledRule(regex: rx, replacement: rep)
        }
    }()

    /// Single-token canonical developer casing table (inspired by MIT `@cspell/dict-software-terms` & StackOverflow tags).
    /// Contains only unambiguous technical identifiers (never common English words).
    private static let canonicalTokenMap: [String: String] = {
        let terms: [String] = [
            // Languages & Frameworks
            "TypeScript", "JavaScript", "SwiftUI", "AppKit", "UIKit", "EventKit", "CoreML",
            "CoreGraphics", "AVFoundation", "PostgreSQL", "SQLite", "MySQL", "MongoDB",
            "DynamoDB", "DuckDB", "ClickHouse", "Supabase", "Firebase", "Cloudflare",
            "GraphQL", "FastAPI", "NestJS", "NextJS", "NodeJS", "ThreeJS", "TailwindCSS",
            "WebSocket", "WebSockets", "WebRTC", "WebGL", "WebGPU", "WebAssembly", "Wasm",
            "PyTorch", "TensorFlow", "NumPy", "Pandas", "SciPy", "Fastify", "ExpressJS",
            "SvelteKit", "NuxtJS", "Remotion", "tldraw", "ESLint", "Webpack", "esbuild",
            "Turborepo", "pnpm", "npm", "npx", "zsh", "tmux", "Neovim", "DevTools",
            // Formats & Protocols
            "OAuth", "OAuth2", "OpenID", "OIDC", "SAML", "RBAC", "ABAC", "CRUD", "ORM",
            "JSON", "JSONL", "YAML", "TOML", "HTML", "CSS", "SCSS", "SVG", "SQL", "NoSQL",
            "HTTP", "HTTPS", "gRPC", "tRPC", "RPC", "SSH", "TLS", "SSL", "DNS", "CDN",
            "VPC", "IAM", "JWT", "HMAC", "SHA256", "AES", "RSA", "ECDSA", "UTF8", "ASCII",
            "UUID", "ULID", "API", "APIs", "CLI", "SDK", "FFI", "ABI", "AST", "LSP", "MCP",
            "OCR", "SIMD", "GPU", "GPUs", "CPU", "CPUs", "RAM", "SSD", "NVMe", "LLM", "LLMs",
            "RAG", "SFT", "DPO", "GGML", "GGUF", "MLX", "ONNX", "CUDA", "OpenGL", "Vulkan",
            // Cloud & Infra
            "AWS", "GCP", "EKS", "ECS", "EC2", "RDS", "SQS", "SNS", "CDK", "S3", "K8s",
            "kubectl", "Docker", "Dockerfile", "Kubernetes", "Terraform", "Ansible", "Helm",
            "NGINX", "Caddy", "Kafka", "RabbitMQ", "Redis", "Grafana", "Prometheus",
            "Datadog", "Sentry", "Vercel", "Netlify", "Prisma", "Drizzle", "Zod",
            // Platforms & Apps
            "macOS", "iOS", "iPadOS", "visionOS", "watchOS", "Xcode", "Homebrew",
            "GitHub", "GitLab", "Bitbucket", "OpenAI", "ChatGPT", "DeepSeek", "FFmpeg",
            "Mycast", "Raycast", "CleanShot", "Shottr", "Ghostty", "Tailscale", "README",
            "Makefile", "plist", "DMG", "icns", "PNG", "JPEG", "WebP", "AVIF", "HEIC",
            "MP4", "MOV", "MKV", "GIF", "MP3", "WAV", "FLAC",
        ]
        var dict: [String: String] = [:]
        dict.reserveCapacity(terms.count)
        for term in terms {
            dict[term.lowercased()] = term
        }
        return dict
    }()

    private static let tokenWordRegex = try? NSRegularExpression(pattern: #"\b[A-Za-z][A-Za-z0-9]*\b"#, options: [])

    static func process(
        _ input: String,
        devVocabulary: Bool,
        customVocabulary: String,
        customReplacements: [DictationReplacementRule]
    ) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return text }

        let compiledCustom = customCache.get(
            customVocabulary: customVocabulary,
            customReplacements: customReplacements
        )

        // 1. Apply user-defined replacement rules first (highest priority)
        for rule in compiledCustom.replacementRules {
            let nsRange = NSRange(text.startIndex..., in: text)
            text = rule.regex.stringByReplacingMatches(in: text, options: [], range: nsRange, withTemplate: rule.replacement)
        }

        // 2. Apply built-in SWE phonetic/spacing fixes
        if devVocabulary {
            for rule in builtInPhraseRules {
                let nsRange = NSRange(text.startIndex..., in: text)
                text = rule.regex.stringByReplacingMatches(in: text, options: [], range: nsRange, withTemplate: rule.replacement)
            }
        }

        // 3. Apply cached custom multi-word / CamelCase phrase rules
        for rule in compiledCustom.phraseRules {
            let nsRange = NSRange(text.startIndex..., in: text)
            text = rule.regex.stringByReplacingMatches(in: text, options: [], range: nsRange, withTemplate: rule.replacement)
        }

        // 4. Single O(n) token casing pass (without copying canonicalTokenMap)
        if (devVocabulary || !compiledCustom.tokenOverrides.isEmpty), let rx = tokenWordRegex {
            let nsText = text as NSString
            let matches = rx.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
            if !matches.isEmpty {
                let mutable = NSMutableString(string: text)
                for match in matches.reversed() {
                    let word = nsText.substring(with: match.range)
                    let lower = word.lowercased()
                    let canonical = compiledCustom.tokenOverrides[lower]
                        ?? (devVocabulary ? canonicalTokenMap[lower] : nil)
                    if let canonical, canonical != word {
                        mutable.replaceCharacters(in: match.range, with: canonical)
                    }
                }
                text = mutable as String
            }
        }

        return text
    }

    private static func splitCamelCase(_ s: String) -> String {
        var out = ""
        let chars = Array(s)
        for i in 0..<chars.count {
            if i > 0 && chars[i].isUppercase && chars[i - 1].isLowercase {
                out.append(" ")
            }
            out.append(chars[i])
        }
        return out
    }
}
