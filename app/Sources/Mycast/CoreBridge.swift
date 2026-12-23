import CMycastCore
import Foundation

enum SearchMode: UInt32, CaseIterable, Identifiable {
    case all = 0
    case files = 1
    case clipboard = 2
    case snippets = 3
    case windows = 4
    case quicklinks = 5

    var id: UInt32 { rawValue }

    var label: String {
        switch self {
        case .all: return "All"
        case .files: return "Files"
        case .clipboard: return "Clipboard"
        case .snippets: return "Snippets"
        case .windows: return "Windows"
        case .quicklinks: return "Links"
        }
    }

    var shortcutHint: String {
        switch self {
        case .all: return ""
        case .files: return "f "
        case .clipboard: return "cb "
        case .snippets: return "sn "
        case .windows: return "w "
        case .quicklinks: return ""
        }
    }
}

struct CalcOutput: Decodable, Equatable {
    let expression: String
    let formatted: String
    let raw: Double
}

struct SearchResultItem: Decodable, Identifiable, Equatable {
    let id: String
    let kind: String
    let title: String
    let subtitle: String
    let payload: String
    let badge: String
    let score: Int
    let matches: [Int]
    let pinned: Bool
    let meta: String

    var isClipboardImage: Bool {
        kind == "clipboard" && meta.hasSuffix("|image")
    }

    var isFolder: Bool {
        kind == "file" && meta == "dir"
    }

    var clipboardID: Int64? {
        guard kind == "clipboard" else { return nil }
        let raw = meta.split(separator: "|").first.map(String.init) ?? meta
        return Int64(raw)
    }
}

struct SearchResponse: Decodable {
    let queryUs: Int
    let calc: CalcOutput?
    let items: [SearchResultItem]

    enum CodingKeys: String, CodingKey {
        case queryUs = "query_us"
        case calc
        case items
    }
}

struct EngineStats: Decodable {
    let appCount: Int
    let fileCount: Int
    let clipboardCount: Int
    let snippetCount: Int
    let quicklinkCount: Int
    let indexing: Bool

    enum CodingKeys: String, CodingKey {
        case appCount = "app_count"
        case fileCount = "file_count"
        case clipboardCount = "clipboard_count"
        case snippetCount = "snippet_count"
        case quicklinkCount = "quicklink_count"
        case indexing
    }

    static let empty = EngineStats(
        appCount: 0, fileCount: 0, clipboardCount: 0,
        snippetCount: 0, quicklinkCount: 0, indexing: false
    )
}

struct SnippetModel: Decodable, Identifiable, Equatable {
    let id: Int64
    let name: String
    let keyword: String
    let content: String
    let useCount: Int64

    enum CodingKeys: String, CodingKey {
        case id, name, keyword, content
        case useCount = "use_count"
    }
}

struct QuicklinkModel: Decodable, Identifiable, Equatable {
    let id: Int64
    let name: String
    let keyword: String
    let urlTemplate: String
    let useCount: Int64

    enum CodingKeys: String, CodingKey {
        case id, name, keyword
        case urlTemplate = "url_template"
        case useCount = "use_count"
    }
}

struct CommandBindingModel: Decodable, Identifiable, Equatable {
    let targetId: String
    let label: String
    let alias: String
    let hotkey: String

    var id: String { targetId }

    enum CodingKeys: String, CodingKey {
        case targetId = "target_id"
        case label, alias, hotkey
    }
}

struct SnippetMatch: Decodable {
    let id: Int64
    let keywordLen: Int
    let expanded: String

    enum CodingKeys: String, CodingKey {
        case id
        case keywordLen = "keyword_len"
        case expanded
    }
}

final class CoreBridge {
    private let engine: OpaquePointer
    private let decoder = JSONDecoder()

    init() {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!
        let dir = appSupport.appendingPathComponent("Mycast", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbPath = dir.appendingPathComponent("mycast.db").path

        guard let ptr = mycast_engine_new(dbPath) else {
            fatalError("Failed to initialize Mycast Rust engine at \(dbPath)")
        }
        self.engine = ptr
    }

    deinit {
        mycast_engine_free(engine)
    }

    func startIndexing() {
        mycast_start_indexing(engine)
    }

    func refreshApps() {
        mycast_refresh_apps(engine)
    }

    func setRunningApps(_ paths: [String]) {
        mycast_set_running_apps(engine, paths.joined(separator: "\n"))
    }

    func search(query: String, mode: SearchMode = .all, limit: UInt32 = 30) -> SearchResponse {
        guard let cstr = mycast_search(engine, query, mode.rawValue, limit) else {
            return SearchResponse(queryUs: 0, calc: nil, items: [])
        }
        defer { mycast_free_string(cstr) }
        let data = Data(String(cString: cstr).utf8)
        return (try? decoder.decode(SearchResponse.self, from: data))
            ?? SearchResponse(queryUs: 0, calc: nil, items: [])
    }

    func stats() -> EngineStats {
        guard let cstr = mycast_stats(engine) else { return .empty }
        defer { mycast_free_string(cstr) }
        let data = Data(String(cString: cstr).utf8)
        return (try? decoder.decode(EngineStats.self, from: data)) ?? .empty
    }

    func recordUse(itemKey: String) {
        mycast_record_use(engine, itemKey)
    }

    @discardableResult
    func addClipboard(content: String, sourceApp: String) -> Int64 {
        mycast_add_clipboard(engine, content, sourceApp)
    }

    @discardableResult
    func toggleClipboardPin(id: Int64) -> Bool {
        mycast_toggle_clipboard_pin(engine, id)
    }

    @discardableResult
    func deleteClipboard(id: Int64) -> Bool {
        mycast_delete_clipboard(engine, id)
    }

    @discardableResult
    func clearClipboard(keepPinned: Bool = true) -> Bool {
        mycast_clear_clipboard(engine, keepPinned)
    }

    func listSnippets() -> [SnippetModel] {
        guard let cstr = mycast_list_snippets(engine) else { return [] }
        defer { mycast_free_string(cstr) }
        let data = Data(String(cString: cstr).utf8)
        return (try? decoder.decode([SnippetModel].self, from: data)) ?? []
    }

    @discardableResult
    func upsertSnippet(id: Int64 = 0, name: String, keyword: String, content: String) -> Int64 {
        mycast_upsert_snippet(engine, id, name, keyword, content)
    }

    @discardableResult
    func deleteSnippet(id: Int64) -> Bool {
        mycast_delete_snippet(engine, id)
    }

    func matchSnippetSuffix(buffer: String, clipboard: String) -> SnippetMatch? {
        guard let cstr = mycast_match_snippet_suffix(engine, buffer, clipboard) else { return nil }
        defer { mycast_free_string(cstr) }
        let data = Data(String(cString: cstr).utf8)
        return try? decoder.decode(SnippetMatch.self, from: data)
    }

    func expandSnippet(content: String, clipboard: String) -> String {
        guard let cstr = mycast_expand_snippet(content, clipboard) else { return content }
        defer { mycast_free_string(cstr) }
        return String(cString: cstr)
    }

    func listQuicklinks() -> [QuicklinkModel] {
        guard let cstr = mycast_list_quicklinks(engine) else { return [] }
        defer { mycast_free_string(cstr) }
        let data = Data(String(cString: cstr).utf8)
        return (try? decoder.decode([QuicklinkModel].self, from: data)) ?? []
    }

    @discardableResult
    func upsertQuicklink(id: Int64 = 0, name: String, keyword: String, urlTemplate: String) -> Int64 {
        mycast_upsert_quicklink(engine, id, name, keyword, urlTemplate)
    }

    @discardableResult
    func deleteQuicklink(id: Int64) -> Bool {
        mycast_delete_quicklink(engine, id)
    }

    func listCommandBindings() -> [CommandBindingModel] {
        guard let cstr = mycast_list_command_bindings(engine) else { return [] }
        defer { mycast_free_string(cstr) }
        let data = Data(String(cString: cstr).utf8)
        return (try? decoder.decode([CommandBindingModel].self, from: data)) ?? []
    }

    @discardableResult
    func upsertCommandBinding(targetId: String, label: String, alias: String, hotkey: String) -> Bool {
        mycast_upsert_command_binding(engine, targetId, label, alias, hotkey)
    }

    @discardableResult
    func deleteCommandBinding(targetId: String) -> Bool {
        mycast_delete_command_binding(engine, targetId)
    }
}
