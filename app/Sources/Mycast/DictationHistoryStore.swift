import Foundation
import SQLite3

struct DictationInteractionRecord: Codable, Sendable {
    let createdAt: String
    let engine: String
    let mode: String
    let language: String
    let usedBackup: Bool
    let durationMs: Int
    let latencyMs: Int
    let rawTranscript: String
    let finalTranscript: String
    let targetApp: String
    let audioPath: String?
}

/// Lightweight local SQLite WAL log of every MyVoice dictation interaction
/// (`~/Library/Application Support/Mycast/dictation_history.db`) with one-click JSONL export.
final class DictationHistoryStore: @unchecked Sendable {
    static let appSupportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Mycast", isDirectory: true)
    }()

    static let databaseURL: URL = appSupportDir.appendingPathComponent("dictation_history.db")
    static let recordingsDir: URL = appSupportDir.appendingPathComponent("recordings", isDirectory: true)

    private let queue = DispatchQueue(label: "dev.mycast.dictation-history", qos: .utility)
    private var db: OpaquePointer?

    init() {
        queue.sync {
            openAndMigrate()
        }
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private func openAndMigrate() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.appSupportDir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        guard sqlite3_open_v2(
            Self.databaseURL.path,
            &handle,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        ) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return
        }
        self.db = handle
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.databaseURL.path)

        let setupSQL = """
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        CREATE TABLE IF NOT EXISTS dictation_interactions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            created_at TEXT NOT NULL,
            engine TEXT NOT NULL,
            mode TEXT NOT NULL,
            language TEXT NOT NULL,
            used_backup INTEGER NOT NULL DEFAULT 0,
            duration_ms INTEGER NOT NULL DEFAULT 0,
            latency_ms INTEGER NOT NULL DEFAULT 0,
            raw_transcript TEXT NOT NULL,
            final_transcript TEXT NOT NULL,
            target_app TEXT NOT NULL DEFAULT '',
            audio_path TEXT NOT NULL DEFAULT ''
        );
        CREATE INDEX IF NOT EXISTS idx_dictation_created_at ON dictation_interactions(created_at DESC);
        """
        sqlite3_exec(handle, setupSQL, nil, nil, nil)
    }

    /// Appends one interaction asynchronously on a background utility queue (never blocks UI).
    func record(_ entry: DictationInteractionRecord, onSaved: (@Sendable (Int) -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self, let db = self.db else { return }
            let sql = """
            INSERT INTO dictation_interactions
            (created_at, engine, mode, language, used_backup, duration_ms, latency_ms, raw_transcript, final_transcript, target_app, audio_path)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
            defer { sqlite3_finalize(stmt) }

            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, entry.createdAt, -1, transient)
            sqlite3_bind_text(stmt, 2, entry.engine, -1, transient)
            sqlite3_bind_text(stmt, 3, entry.mode, -1, transient)
            sqlite3_bind_text(stmt, 4, entry.language, -1, transient)
            sqlite3_bind_int(stmt, 5, entry.usedBackup ? 1 : 0)
            sqlite3_bind_int(stmt, 6, Int32(clamping: entry.durationMs))
            sqlite3_bind_int(stmt, 7, Int32(clamping: entry.latencyMs))
            sqlite3_bind_text(stmt, 8, entry.rawTranscript, -1, transient)
            sqlite3_bind_text(stmt, 9, entry.finalTranscript, -1, transient)
            sqlite3_bind_text(stmt, 10, entry.targetApp, -1, transient)
            sqlite3_bind_text(stmt, 11, entry.audioPath ?? "", -1, transient)
            sqlite3_step(stmt)

            if let onSaved {
                onSaved(self.countLocked())
            }
        }
    }

    func fetchCount(completion: @escaping @Sendable (Int) -> Void) {
        queue.async { [weak self] in
            let c = self?.countLocked() ?? 0
            completion(c)
        }
    }

    private func countLocked() -> Int {
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM dictation_interactions;", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int64(stmt, 0))
        }
        return 0
    }

    /// Exports all stored interactions as newline-delimited JSON (`.jsonl`) for analysis or fine-tuning.
    func exportJSONL(to destination: URL, completion: @escaping @Sendable (Result<Int, NSError>) -> Void) {
        queue.async { [weak self] in
            guard let self, let db = self.db else {
                completion(.failure(NSError(domain: "MycastHistory", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "History database unavailable"
                ])))
                return
            }

            let sql = """
            SELECT created_at, engine, mode, language, used_backup, duration_ms, latency_ms,
                   raw_transcript, final_transcript, target_app, audio_path
            FROM dictation_interactions
            ORDER BY id ASC;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                completion(.failure(NSError(domain: "MycastHistory", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Failed to query dictation history"
                ])))
                return
            }
            defer { sqlite3_finalize(stmt) }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var out = Data()
            var rows = 0

            while sqlite3_step(stmt) == SQLITE_ROW {
                func col(_ idx: Int32) -> String {
                    guard let cstr = sqlite3_column_text(stmt, idx) else { return "" }
                    return String(cString: cstr)
                }
                let audio = col(10)
                let rec = DictationInteractionRecord(
                    createdAt: col(0),
                    engine: col(1),
                    mode: col(2),
                    language: col(3),
                    usedBackup: sqlite3_column_int(stmt, 4) != 0,
                    durationMs: Int(sqlite3_column_int64(stmt, 5)),
                    latencyMs: Int(sqlite3_column_int64(stmt, 6)),
                    rawTranscript: col(7),
                    finalTranscript: col(8),
                    targetApp: col(9),
                    audioPath: audio.isEmpty ? nil : audio
                )
                if let line = try? encoder.encode(rec) {
                    out.append(line)
                    out.append(0x0A)
                    rows += 1
                }
            }

            do {
                try out.write(to: destination, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                completion(.success(rows))
            } catch {
                completion(.failure(error as NSError))
            }
        }
    }

    /// Moves a temporary recording `.wav` into `~/Library/Application Support/Mycast/recordings/`.
    static func archiveAudioClip(from tempURL: URL) -> String? {
        let fm = FileManager.default
        try? fm.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let dest = recordingsDir.appendingPathComponent("myvoice_\(stamp)_\(UUID().uuidString.prefix(6)).wav")
        do {
            try fm.moveItem(at: tempURL, to: dest)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
            return dest.path
        } catch {
            return nil
        }
    }
}
