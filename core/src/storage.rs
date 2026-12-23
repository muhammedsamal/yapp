//! SQLite persistence for clipboard history, snippets, quicklinks, and frecency.

use std::collections::HashMap;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use crate::sqlite::Connection;

#[derive(Debug, Clone)]
pub struct ClipboardEntry {
    pub id: i64,
    pub content: String,
    pub content_lower: String,
    pub source_app: String,
    pub created_at: i64,
    pub pinned: bool,
}

#[derive(Debug, Clone)]
pub struct Snippet {
    pub id: i64,
    pub name: String,
    pub keyword: String,
    pub content: String,
    pub use_count: i64,
}

#[derive(Debug, Clone)]
pub struct Quicklink {
    pub id: i64,
    pub name: String,
    pub keyword: String,
    pub url_template: String,
    pub use_count: i64,
}

#[derive(Debug, Clone, Copy)]
pub struct FrecencyEntry {
    pub use_count: i64,
    pub last_used: i64,
}

#[derive(Debug, Clone)]
pub struct CommandBinding {
    pub target_id: String,
    pub label: String,
    pub alias: String,
    pub hotkey: String,
}

pub struct Storage {
    conn: Mutex<Connection>,
}

pub fn now_unix() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Fast FNV-1a 64-bit hash for clipboard deduplication.
fn hash_content(s: &str) -> String {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for &b in s.as_bytes() {
        h ^= b as u64;
        h = h.wrapping_mul(0x0100_0000_01b3);
    }
    format!("{h:016x}_{}", s.len())
}

impl Storage {
    pub fn open(db_path: &str) -> Result<Self, String> {
        if let Some(parent) = Path::new(db_path).parent() {
            if !parent.as_os_str().is_empty() {
                let _ = std::fs::create_dir_all(parent);
                let _ = std::fs::set_permissions(parent, std::fs::Permissions::from_mode(0o700));
            }
        }
        let conn = Connection::open(db_path)?;
        let _ = std::fs::set_permissions(db_path, std::fs::Permissions::from_mode(0o600));
        conn.exec_batch(
            "CREATE TABLE IF NOT EXISTS clipboard_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                content TEXT NOT NULL,
                content_hash TEXT NOT NULL UNIQUE,
                source_app TEXT NOT NULL DEFAULT '',
                created_at INTEGER NOT NULL,
                pinned INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS idx_clip_order
                ON clipboard_history(pinned DESC, created_at DESC);

            CREATE TABLE IF NOT EXISTS snippets (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                keyword TEXT NOT NULL UNIQUE,
                content TEXT NOT NULL,
                use_count INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS quicklinks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                keyword TEXT NOT NULL UNIQUE,
                url_template TEXT NOT NULL,
                use_count INTEGER NOT NULL DEFAULT 0
            );

            CREATE TABLE IF NOT EXISTS frecency (
                item_key TEXT PRIMARY KEY,
                use_count INTEGER NOT NULL DEFAULT 1,
                last_used INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS command_bindings (
                target_id TEXT PRIMARY KEY,
                label TEXT NOT NULL DEFAULT '',
                alias TEXT NOT NULL DEFAULT '',
                hotkey TEXT NOT NULL DEFAULT ''
            );",
        )?;

        let storage = Self {
            conn: Mutex::new(conn),
        };
        storage.seed_defaults_if_empty()?;
        Ok(storage)
    }

    fn seed_defaults_if_empty(&self) -> Result<(), String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;

        let mut stmt = conn.prepare("SELECT COUNT(*) FROM quicklinks")?;
        let ql_count = if stmt.step_row()? { stmt.col_i64(0) } else { 0 };
        drop(stmt);

        if ql_count == 0 {
            let defaults = [
                ("Google Search", "g", "https://www.google.com/search?q={query}"),
                ("GitHub Search", "gh", "https://github.com/search?q={query}"),
                ("YouTube Search", "yt", "https://www.youtube.com/results?search_query={query}"),
                ("DuckDuckGo", "ddg", "https://duckduckgo.com/?q={query}"),
                ("Rust Docs (docs.rs)", "rs", "https://docs.rs/releases/search?query={query}"),
                ("MDN Web Docs", "mdn", "https://developer.mozilla.org/en-US/search?q={query}"),
            ];
            for (name, kw, url) in defaults {
                let mut s = conn.prepare(
                    "INSERT OR IGNORE INTO quicklinks (name, keyword, url_template) VALUES (?1, ?2, ?3)",
                )?;
                s.bind_str(1, name)?;
                s.bind_str(2, kw)?;
                s.bind_str(3, url)?;
                s.execute()?;
            }
        }

        let mut stmt = conn.prepare("SELECT COUNT(*) FROM snippets")?;
        let sn_count = if stmt.step_row()? { stmt.col_i64(0) } else { 0 };
        drop(stmt);

        if sn_count == 0 {
            let now = now_unix();
            let defaults = [
                ("Today's Date", ";date", "{date}"),
                ("Current Timestamp", ";now", "{datetime}"),
                ("Shrug", ";shrug", "¯\\_(ツ)_/¯"),
                ("Markdown Link from Clipboard", ";mdlink", "[Link]({clipboard})"),
            ];
            for (name, kw, content) in defaults {
                let mut s = conn.prepare(
                    "INSERT OR IGNORE INTO snippets (name, keyword, content, created_at) VALUES (?1, ?2, ?3, ?4)",
                )?;
                s.bind_str(1, name)?;
                s.bind_str(2, kw)?;
                s.bind_str(3, content)?;
                s.bind_i64(4, now)?;
                s.execute()?;
            }
        }

        let mut bstmt = conn.prepare(
            "INSERT OR IGNORE INTO command_bindings (target_id, label, alias, hotkey)
             VALUES ('mode:clipboard', 'Clipboard History', 'cb', 'Option-49')",
        )?;
        bstmt.execute()?;
        drop(bstmt);

        let mut smstmt = conn.prepare(
            "INSERT OR IGNORE INTO command_bindings (target_id, label, alias, hotkey)
             VALUES ('mode:sysmon', 'System Monitor', 'sys', 'Option-46')",
        )?;
        smstmt.execute()?;
        drop(smstmt);

        for (tid, lbl, al, hk) in [
            ("cmd:screenshot-full", "Capture Fullscreen", "ssf", "Command-Shift-20"),
            ("cmd:screenshot-area", "Capture Area", "ss", "Command-Shift-21"),
            ("cmd:screenshot-window", "Capture Window", "ssw", "Command-Shift-23"),
        ] {
            let mut s = conn.prepare(
                "INSERT OR IGNORE INTO command_bindings (target_id, label, alias, hotkey) VALUES (?1, ?2, ?3, ?4)",
            )?;
            s.bind_str(1, tid)?;
            s.bind_str(2, lbl)?;
            s.bind_str(3, al)?;
            s.bind_str(4, hk)?;
            s.execute()?;
        }

        Ok(())
    }

    pub fn load_clipboard(&self, max_items: i64) -> Result<Vec<ClipboardEntry>, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        let mut stmt = conn.prepare(
            "SELECT id, content, source_app, created_at, pinned
             FROM clipboard_history
             ORDER BY pinned DESC, created_at DESC
             LIMIT ?1",
        )?;
        stmt.bind_i64(1, max_items)?;
        let mut out = Vec::new();
        while stmt.step_row()? {
            let content = stmt.col_str(1);
            let content_lower = content.to_lowercase();
            out.push(ClipboardEntry {
                id: stmt.col_i64(0),
                content,
                content_lower,
                source_app: stmt.col_str(2),
                created_at: stmt.col_i64(3),
                pinned: stmt.col_i64(4) != 0,
            });
        }
        Ok(out)
    }

    pub fn add_clipboard(&self, content: &str, source_app: &str) -> Result<i64, String> {
        if content.trim().is_empty() {
            return Ok(0);
        }
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        let hash = hash_content(content);
        let now = now_unix();
        let mut stmt = conn.prepare(
            "INSERT INTO clipboard_history (content, content_hash, source_app, created_at, pinned)
             VALUES (?1, ?2, ?3, ?4, 0)
             ON CONFLICT(content_hash) DO UPDATE SET
                 created_at = excluded.created_at,
                 source_app = excluded.source_app",
        )?;
        stmt.bind_str(1, content)?;
        stmt.bind_str(2, &hash)?;
        stmt.bind_str(3, source_app)?;
        stmt.bind_i64(4, now)?;
        stmt.execute()?;
        drop(stmt);

        // Fetch row id
        let mut q = conn.prepare("SELECT id FROM clipboard_history WHERE content_hash = ?1")?;
        q.bind_str(1, &hash)?;
        let id = if q.step_row()? { q.col_i64(0) } else { conn.last_insert_rowid() };
        drop(q);

        // Clean up disk PNG files for unpinned image clips that will be trimmed beyond 500
        if let Ok(mut old_imgs) = conn.prepare(
            "SELECT content FROM clipboard_history
             WHERE pinned = 0 AND content LIKE '__MYCAST_IMG__|%' AND id NOT IN (
                 SELECT id FROM clipboard_history WHERE pinned = 0 ORDER BY created_at DESC LIMIT 500
             )",
        ) {
            while let Ok(true) = old_imgs.step_row() {
                let content = old_imgs.col_str(0);
                if let Some(rest) = content.strip_prefix("__MYCAST_IMG__|") {
                    if let Some(path) = rest.split('|').next() {
                        let _ = std::fs::remove_file(path);
                    }
                }
            }
        }

        // Trim unpinned history to latest 500 entries to stay fast & lean.
        let _ = conn.exec_batch(
            "DELETE FROM clipboard_history
             WHERE pinned = 0 AND id NOT IN (
                 SELECT id FROM clipboard_history WHERE pinned = 0 ORDER BY created_at DESC LIMIT 500
             );",
        );

        Ok(id)
    }

    pub fn toggle_clipboard_pin(&self, id: i64) -> Result<bool, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        let mut stmt = conn.prepare(
            "UPDATE clipboard_history SET pinned = CASE WHEN pinned = 0 THEN 1 ELSE 0 END WHERE id = ?1",
        )?;
        stmt.bind_i64(1, id)?;
        stmt.execute()?;
        Ok(true)
    }

    pub fn delete_clipboard(&self, id: i64) -> Result<bool, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        let mut stmt = conn.prepare("DELETE FROM clipboard_history WHERE id = ?1")?;
        stmt.bind_i64(1, id)?;
        stmt.execute()?;
        Ok(true)
    }

    pub fn clear_clipboard(&self, keep_pinned: bool) -> Result<bool, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        let sel_sql = if keep_pinned {
            "SELECT content FROM clipboard_history WHERE pinned = 0 AND content LIKE '__MYCAST_IMG__|%'"
        } else {
            "SELECT content FROM clipboard_history WHERE content LIKE '__MYCAST_IMG__|%'"
        };
        if let Ok(mut stmt) = conn.prepare(sel_sql) {
            while let Ok(true) = stmt.step_row() {
                let content = stmt.col_str(0);
                if let Some(rest) = content.strip_prefix("__MYCAST_IMG__|") {
                    if let Some(path) = rest.split('|').next() {
                        let _ = std::fs::remove_file(path);
                    }
                }
            }
        }
        let sql = if keep_pinned {
            "DELETE FROM clipboard_history WHERE pinned = 0"
        } else {
            "DELETE FROM clipboard_history"
        };
        conn.exec_batch(sql)?;
        Ok(true)
    }

    pub fn load_snippets(&self) -> Result<Vec<Snippet>, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        let mut stmt = conn.prepare(
            "SELECT id, name, keyword, content, use_count FROM snippets ORDER BY use_count DESC, name ASC",
        )?;
        let mut out = Vec::new();
        while stmt.step_row()? {
            out.push(Snippet {
                id: stmt.col_i64(0),
                name: stmt.col_str(1),
                keyword: stmt.col_str(2),
                content: stmt.col_str(3),
                use_count: stmt.col_i64(4),
            });
        }
        Ok(out)
    }

    pub fn upsert_snippet(&self, id: i64, name: &str, keyword: &str, content: &str) -> Result<i64, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        if id > 0 {
            let mut stmt = conn.prepare(
                "UPDATE snippets SET name = ?1, keyword = ?2, content = ?3 WHERE id = ?4",
            )?;
            stmt.bind_str(1, name)?;
            stmt.bind_str(2, keyword)?;
            stmt.bind_str(3, content)?;
            stmt.bind_i64(4, id)?;
            stmt.execute()?;
            Ok(id)
        } else {
            let now = now_unix();
            let mut stmt = conn.prepare(
                "INSERT INTO snippets (name, keyword, content, created_at)
                 VALUES (?1, ?2, ?3, ?4)
                 ON CONFLICT(keyword) DO UPDATE SET name = excluded.name, content = excluded.content",
            )?;
            stmt.bind_str(1, name)?;
            stmt.bind_str(2, keyword)?;
            stmt.bind_str(3, content)?;
            stmt.bind_i64(4, now)?;
            stmt.execute()?;
            Ok(conn.last_insert_rowid())
        }
    }

    pub fn delete_snippet(&self, id: i64) -> Result<bool, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        let mut stmt = conn.prepare("DELETE FROM snippets WHERE id = ?1")?;
        stmt.bind_i64(1, id)?;
        stmt.execute()?;
        Ok(true)
    }

    pub fn load_quicklinks(&self) -> Result<Vec<Quicklink>, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        let mut stmt = conn.prepare(
            "SELECT id, name, keyword, url_template, use_count FROM quicklinks ORDER BY use_count DESC, name ASC",
        )?;
        let mut out = Vec::new();
        while stmt.step_row()? {
            out.push(Quicklink {
                id: stmt.col_i64(0),
                name: stmt.col_str(1),
                keyword: stmt.col_str(2),
                url_template: stmt.col_str(3),
                use_count: stmt.col_i64(4),
            });
        }
        Ok(out)
    }

    pub fn upsert_quicklink(
        &self,
        id: i64,
        name: &str,
        keyword: &str,
        url_template: &str,
    ) -> Result<i64, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        if id > 0 {
            let mut stmt = conn.prepare(
                "UPDATE quicklinks SET name = ?1, keyword = ?2, url_template = ?3 WHERE id = ?4",
            )?;
            stmt.bind_str(1, name)?;
            stmt.bind_str(2, keyword)?;
            stmt.bind_str(3, url_template)?;
            stmt.bind_i64(4, id)?;
            stmt.execute()?;
            Ok(id)
        } else {
            let mut stmt = conn.prepare(
                "INSERT INTO quicklinks (name, keyword, url_template)
                 VALUES (?1, ?2, ?3)
                 ON CONFLICT(keyword) DO UPDATE SET name = excluded.name, url_template = excluded.url_template",
            )?;
            stmt.bind_str(1, name)?;
            stmt.bind_str(2, keyword)?;
            stmt.bind_str(3, url_template)?;
            stmt.execute()?;
            Ok(conn.last_insert_rowid())
        }
    }

    pub fn delete_quicklink(&self, id: i64) -> Result<bool, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        let mut stmt = conn.prepare("DELETE FROM quicklinks WHERE id = ?1")?;
        stmt.bind_i64(1, id)?;
        stmt.execute()?;
        Ok(true)
    }

    pub fn load_frecency(&self) -> Result<HashMap<String, FrecencyEntry>, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        let mut stmt = conn.prepare("SELECT item_key, use_count, last_used FROM frecency")?;
        let mut map = HashMap::new();
        while stmt.step_row()? {
            map.insert(
                stmt.col_str(0),
                FrecencyEntry {
                    use_count: stmt.col_i64(1),
                    last_used: stmt.col_i64(2),
                },
            );
        }
        Ok(map)
    }

    pub fn record_use(&self, item_key: &str) -> Result<FrecencyEntry, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        let now = now_unix();
        let mut stmt = conn.prepare(
            "INSERT INTO frecency (item_key, use_count, last_used) VALUES (?1, 1, ?2)
             ON CONFLICT(item_key) DO UPDATE SET
                 use_count = frecency.use_count + 1,
                 last_used = excluded.last_used",
        )?;
        stmt.bind_str(1, item_key)?;
        stmt.bind_i64(2, now)?;
        stmt.execute()?;
        drop(stmt);

        let mut q = conn.prepare("SELECT use_count, last_used FROM frecency WHERE item_key = ?1")?;
        q.bind_str(1, item_key)?;
        if q.step_row()? {
            Ok(FrecencyEntry {
                use_count: q.col_i64(0),
                last_used: q.col_i64(1),
            })
        } else {
            Ok(FrecencyEntry {
                use_count: 1,
                last_used: now,
            })
        }
    }

    pub fn load_command_bindings(&self) -> Result<Vec<CommandBinding>, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        let mut stmt = conn.prepare(
            "SELECT target_id, label, alias, hotkey FROM command_bindings ORDER BY label ASC, target_id ASC",
        )?;
        let mut out = Vec::new();
        while stmt.step_row()? {
            out.push(CommandBinding {
                target_id: stmt.col_str(0),
                label: stmt.col_str(1),
                alias: stmt.col_str(2),
                hotkey: stmt.col_str(3),
            });
        }
        Ok(out)
    }

    pub fn upsert_command_binding(
        &self,
        target_id: &str,
        label: &str,
        alias: &str,
        hotkey: &str,
    ) -> Result<bool, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        if alias.trim().is_empty() && hotkey.trim().is_empty() {
            let mut stmt = conn.prepare("DELETE FROM command_bindings WHERE target_id = ?1")?;
            stmt.bind_str(1, target_id)?;
            stmt.execute()?;
            return Ok(true);
        }
        let mut stmt = conn.prepare(
            "INSERT INTO command_bindings (target_id, label, alias, hotkey)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(target_id) DO UPDATE SET
                 label = CASE WHEN excluded.label != '' THEN excluded.label ELSE command_bindings.label END,
                 alias = excluded.alias,
                 hotkey = excluded.hotkey",
        )?;
        stmt.bind_str(1, target_id)?;
        stmt.bind_str(2, label)?;
        stmt.bind_str(3, alias.trim())?;
        stmt.bind_str(4, hotkey.trim())?;
        stmt.execute()?;
        Ok(true)
    }

    pub fn delete_command_binding(&self, target_id: &str) -> Result<bool, String> {
        let conn = self.conn.lock().map_err(|_| "lock poisoned")?;
        let mut stmt = conn.prepare("DELETE FROM command_bindings WHERE target_id = ?1")?;
        stmt.bind_str(1, target_id)?;
        stmt.execute()?;
        Ok(true)
    }
}
