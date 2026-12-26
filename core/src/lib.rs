//! Mycast Core: ultra-fast Rust search, indexing, calculator, snippets, quicklinks & SQLite storage.
#![allow(clippy::missing_safety_doc)]

pub mod calc;
pub mod indexer;
pub mod json;
pub mod matcher;
pub mod sqlite;
pub mod storage;

use std::collections::{HashMap, HashSet};
use std::ffi::{CStr, CString};
use std::fmt::Write;
use std::os::raw::c_char;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, RwLock};
use std::thread;
use std::time::Instant;

use indexer::{AppEntry, FileEntry};
use json::{push_json_str, push_usize_slice, url_encode};
use matcher::{fuzzy_match, quick_subseq_bytes};
use storage::{now_unix, ClipboardEntry, CommandBinding, FrecencyEntry, Quicklink, Snippet, Storage};

#[derive(Debug, Clone, Copy)]
struct WindowAction {
    id: &'static str,
    title: &'static str,
    subtitle: &'static str,
    keywords: &'static str,
}

const BUILTIN_COMMANDS: &[WindowAction] = &[
    WindowAction {
        id: "cmd:screenshot-area",
        title: "Capture Area",
        subtitle: "Screenshot & Annotate (⌘⇧4)",
        keywords: "screenshot capture area cleanshot shottr snip crop annotate draw",
    },
    WindowAction {
        id: "cmd:screenshot-full",
        title: "Capture Fullscreen",
        subtitle: "Screenshot & Annotate (⌘⇧3)",
        keywords: "screenshot capture fullscreen full screen cleanshot annotate",
    },
    WindowAction {
        id: "cmd:screenshot-window",
        title: "Capture Window",
        subtitle: "Screenshot & Annotate (⇧⌘5)",
        keywords: "screenshot capture window app cleanshot annotate",
    },
    WindowAction {
        id: "cmd:screenshot-ocr",
        title: "Capture Text (OCR)",
        subtitle: "Extract text from screen via Vision",
        keywords: "ocr capture text extract copy screen vision cleanshot shottr",
    },
    WindowAction {
        id: "cmd:screen-record",
        title: "Record Screen",
        subtitle: "Record video of area or screen",
        keywords: "record screen video screencast cleanshot movie gif",
    },
    WindowAction {
        id: "cmd:screenshot-annotate-clip",
        title: "Annotate Clipboard Image",
        subtitle: "Open copied image in Screenshot Editor",
        keywords: "annotate edit screenshot clipboard image draw markup",
    },
    WindowAction {
        id: "cmd:convert-media",
        title: "Convert Media",
        subtitle: "Media Converter",
        keywords: "convert media ffmpeg video audio image compress gif webp mp4 mp3 heic png jpg",
    },
    WindowAction {
        id: "mode:sysmon",
        title: "System Monitor",
        subtitle: "CPU, Memory, Disk, Power & Network",
        keywords: "system monitor cpu ram memory disk battery network stats activity",
    },
    WindowAction {
        id: "mode:clipboard",
        title: "Clipboard History",
        subtitle: "Browse copied text and images",
        keywords: "clipboard history paste copy clips images",
    },
];

const WINDOW_ACTIONS: &[WindowAction] = &[
    WindowAction { id: "win:left-half", title: "Left Half", subtitle: "Snap window to left 50%", keywords: "window left half tile split" },
    WindowAction { id: "win:right-half", title: "Right Half", subtitle: "Snap window to right 50%", keywords: "window right half tile split" },
    WindowAction { id: "win:top-half", title: "Top Half", subtitle: "Snap window to top 50%", keywords: "window top up half" },
    WindowAction { id: "win:bottom-half", title: "Bottom Half", subtitle: "Snap window to bottom 50%", keywords: "window bottom down half" },
    WindowAction { id: "win:maximize", title: "Maximize Window", subtitle: "Fill entire visible screen", keywords: "window maximize full fill" },
    WindowAction { id: "win:almost-maximize", title: "Almost Maximize", subtitle: "Center window at 90% screen size", keywords: "window almost maximize large" },
    WindowAction { id: "win:center", title: "Center Window", subtitle: "Center window without resizing", keywords: "window center middle" },
    WindowAction { id: "win:top-left", title: "Top Left Quarter", subtitle: "Snap window to top-left 25%", keywords: "window top left quarter corner" },
    WindowAction { id: "win:top-right", title: "Top Right Quarter", subtitle: "Snap window to top-right 25%", keywords: "window top right quarter corner" },
    WindowAction { id: "win:bottom-left", title: "Bottom Left Quarter", subtitle: "Snap window to bottom-left 25%", keywords: "window bottom left quarter corner" },
    WindowAction { id: "win:bottom-right", title: "Bottom Right Quarter", subtitle: "Snap window to bottom-right 25%", keywords: "window bottom right quarter corner" },
    WindowAction { id: "win:first-third", title: "First Third", subtitle: "Snap window to left third", keywords: "window first left third" },
    WindowAction { id: "win:center-third", title: "Center Third", subtitle: "Snap window to middle third", keywords: "window center middle third" },
    WindowAction { id: "win:last-third", title: "Last Third", subtitle: "Snap window to right third", keywords: "window last right third" },
    WindowAction { id: "win:first-two-thirds", title: "First Two Thirds", subtitle: "Snap window to left 66%", keywords: "window first two thirds" },
    WindowAction { id: "win:last-two-thirds", title: "Last Two Thirds", subtitle: "Snap window to right 66%", keywords: "window last two thirds" },
    WindowAction { id: "win:next-display", title: "Next Display", subtitle: "Move window to next monitor", keywords: "window next monitor screen display" },
    WindowAction { id: "win:restore", title: "Restore Window", subtitle: "Undo last window move/resize", keywords: "window restore undo back" },
];

struct SearchItem {
    id: String,
    kind: &'static str,
    title: String,
    subtitle: String,
    payload: String,
    badge: String,
    score: i32,
    matches: Vec<usize>,
    pinned: bool,
    meta: String,
}

pub struct MycastEngine {
    storage: Storage,
    home_dir: String,
    apps: Arc<RwLock<Vec<AppEntry>>>,
    running_apps: RwLock<HashSet<String>>,
    files: Arc<RwLock<Vec<FileEntry>>>,
    clipboard: RwLock<Vec<ClipboardEntry>>,
    snippets: RwLock<Vec<Snippet>>,
    quicklinks: RwLock<Vec<Quicklink>>,
    frecency: RwLock<HashMap<String, FrecencyEntry>>,
    bindings: RwLock<HashMap<String, CommandBinding>>,
    indexing: Arc<AtomicBool>,
}

impl MycastEngine {
    pub fn new(db_path: &str) -> Result<Self, String> {
        let storage = Storage::open(db_path)?;
        let home_dir = std::env::var("HOME").unwrap_or_default();
        let clipboard = storage.load_clipboard(500).unwrap_or_default();
        let snippets = storage.load_snippets().unwrap_or_default();
        let quicklinks = storage.load_quicklinks().unwrap_or_default();
        let frecency = storage.load_frecency().unwrap_or_default();
        let bindings_map: HashMap<String, CommandBinding> = storage
            .load_command_bindings()
            .unwrap_or_default()
            .into_iter()
            .map(|b| (b.target_id.clone(), b))
            .collect();
        let apps = indexer::scan_applications();

        Ok(Self {
            storage,
            home_dir,
            apps: Arc::new(RwLock::new(apps)),
            running_apps: RwLock::new(HashSet::new()),
            files: Arc::new(RwLock::new(Vec::new())),
            clipboard: RwLock::new(clipboard),
            snippets: RwLock::new(snippets),
            quicklinks: RwLock::new(quicklinks),
            frecency: RwLock::new(frecency),
            bindings: RwLock::new(bindings_map),
            indexing: Arc::new(AtomicBool::new(false)),
        })
    }

    pub fn set_running_apps(&self, paths_newline_sep: &str) {
        let set: HashSet<String> = paths_newline_sep
            .lines()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(String::from)
            .collect();
        if let Ok(mut guard) = self.running_apps.write() {
            *guard = set;
        }
    }

    pub fn start_indexing(&self) {
        if self.indexing.swap(true, Ordering::SeqCst) {
            return;
        }
        let files_arc = Arc::clone(&self.files);
        let apps_arc = Arc::clone(&self.apps);
        let flag = Arc::clone(&self.indexing);
        thread::spawn(move || {
            let apps = indexer::scan_applications();
            if let Ok(mut guard) = apps_arc.write() {
                *guard = apps;
            }
            let files = indexer::scan_user_files();
            if let Ok(mut guard) = files_arc.write() {
                *guard = files;
            }
            flag.store(false, Ordering::SeqCst);
        });
    }

    pub fn refresh_apps(&self) {
        let apps = indexer::scan_applications();
        if let Ok(mut guard) = self.apps.write() {
            *guard = apps;
        }
    }

    #[inline]
    fn frecency_boost_in(map: &HashMap<String, FrecencyEntry>, now: i64, key: &str) -> i32 {
        let Some(entry) = map.get(key) else {
            return 0;
        };
        let age_hours = ((now - entry.last_used).max(0)) / 3600;
        let recency = if age_hours < 4 {
            60
        } else if age_hours < 24 {
            40
        } else if age_hours < 168 {
            20
        } else {
            5
        };
        ((entry.use_count.min(40) as i32) * 8) + recency
    }

    fn frecency_boost(&self, key: &str) -> i32 {
        let Ok(map) = self.frecency.read() else {
            return 0;
        };
        Self::frecency_boost_in(&map, now_unix(), key)
    }

    pub fn search_json(&self, raw_query: &str, mode: u32, limit: usize) -> String {
        let start = Instant::now();
        let limit = limit.clamp(1, 100);

        // Allow prefix shortcuts in All mode: "f ", "cb ", "sn ", "w "
        let (effective_mode, query) = if mode == 0 {
            let trimmed_start = raw_query.trim_start();
            if let Some(rest) = trimmed_start.strip_prefix("f ") {
                (1u32, rest.trim())
            } else if let Some(rest) = trimmed_start.strip_prefix("cb ") {
                (2u32, rest.trim())
            } else if let Some(rest) = trimmed_start.strip_prefix("sn ") {
                (3u32, rest.trim())
            } else if let Some(rest) = trimmed_start.strip_prefix("w ") {
                (4u32, rest.trim())
            } else {
                (0u32, raw_query.trim())
            }
        } else {
            (mode, raw_query.trim())
        };

        let calc_res = if effective_mode == 0 {
            calc::evaluate(query)
        } else {
            None
        };

        let mut results: Vec<SearchItem> = Vec::with_capacity(limit * 2);
        let q_lower = query.to_ascii_lowercase();
        let q_bytes = q_lower.as_bytes();

        match effective_mode {
            0 => {
                // Direct quicklink keyword trigger (e.g. "gh rust" -> GitHub Search for "rust")
                self.collect_quicklink_triggers(query, &mut results);
                self.collect_builtin_commands(query, &mut results);
                self.collect_apps(query, q_bytes, &mut results);
                self.collect_windows(query, &mut results);
                self.collect_snippets(query, &mut results);
                self.collect_quicklinks(query, &mut results);
                if query.len() >= 2 {
                    self.collect_files(query, q_bytes, 25, &mut results);
                    self.collect_clipboard(query, &q_lower, 10, &mut results);
                }
            }
            1 => self.collect_files(query, q_bytes, limit, &mut results),
            2 => self.collect_clipboard(query, &q_lower, limit, &mut results),
            3 => self.collect_snippets(query, &mut results),
            4 => self.collect_windows(query, &mut results),
            5 => self.collect_quicklinks(query, &mut results),
            _ => {}
        }

        // Sort descending by score, then alphabetically by title
        results.sort_by(|a, b| b.score.cmp(&a.score).then_with(|| a.title.cmp(&b.title)));
        results.truncate(limit);

        let elapsed_us = start.elapsed().as_micros();
        let mut out = String::with_capacity(4096);
        let _ = write!(out, "{{\"query_us\":{elapsed_us},\"calc\":");
        if let Some(c) = calc_res {
            out.push_str("{\"expression\":");
            push_json_str(&mut out, &c.expression);
            out.push_str(",\"formatted\":");
            push_json_str(&mut out, &c.formatted);
            let _ = write!(out, ",\"raw\":{}}}", c.raw);
        } else {
            out.push_str("null");
        }
        out.push_str(",\"items\":[");
        for (i, item) in results.iter().enumerate() {
            if i > 0 {
                out.push(',');
            }
            out.push_str("{\"id\":");
            push_json_str(&mut out, &item.id);
            out.push_str(",\"kind\":");
            push_json_str(&mut out, item.kind);
            out.push_str(",\"title\":");
            push_json_str(&mut out, &item.title);
            out.push_str(",\"subtitle\":");
            push_json_str(&mut out, &item.subtitle);
            out.push_str(",\"payload\":");
            push_json_str(&mut out, &item.payload);
            out.push_str(",\"badge\":");
            push_json_str(&mut out, &item.badge);
            let _ = write!(out, ",\"score\":{},\"matches\":", item.score);
            push_usize_slice(&mut out, &item.matches);
            let _ = write!(out, ",\"pinned\":{},\"meta\":", item.pinned);
            push_json_str(&mut out, &item.meta);
            out.push('}');
        }
        out.push_str("]}");
        out
    }

    fn app_priority_boost(app: &AppEntry, is_running: bool) -> i32 {
        let mut boost = if is_running { 240 } else { 0 };
        let path = app.path.as_str();
        if path.starts_with("/Applications/") || path.contains("/Applications/") && !path.starts_with("/System/") {
            boost += 160;
        } else if path.starts_with("/System/Applications/Utilities/")
            || path.starts_with("/System/Library/CoreServices/")
            || app.name == "System Settings"
            || app.name == "Apps"
        {
            boost -= 60;
        } else if path.starts_with("/System/Applications/") {
            boost += 50;
        }
        boost
    }

    fn collect_apps(&self, query: &str, q_bytes: &[u8], out: &mut Vec<SearchItem>) {
        let Ok(apps) = self.apps.read() else { return };
        let running = self.running_apps.read().ok();
        for app in apps.iter() {
            let key = format!("app:{}", app.path);
            let boost = self.frecency_boost(&key);
            let is_running = running.as_ref().is_some_and(|r| r.contains(&app.path));
            let tier = Self::app_priority_boost(app, is_running);
            let meta = if is_running { "running".to_string() } else { String::new() };

            if query.is_empty() {
                out.push(SearchItem {
                    id: key.clone(),
                    kind: "app",
                    title: app.name.clone(),
                    subtitle: app.path.clone(),
                    payload: app.path.clone(),
                    badge: self.binding_badge(&key, "Application"),
                    score: 200 + tier + boost,
                    matches: Vec::new(),
                    pinned: false,
                    meta,
                });
                continue;
            }
            if !quick_subseq_bytes(q_bytes, &app.name_lower) {
                if let Some(alias_score) = self.alias_match_score(&key, query) {
                    out.push(SearchItem {
                        id: key.clone(),
                        kind: "app",
                        title: app.name.clone(),
                        subtitle: app.path.clone(),
                        payload: app.path.clone(),
                        badge: self.binding_badge(&key, "Application"),
                        score: alias_score + tier / 2 + boost,
                        matches: Vec::new(),
                        pinned: false,
                        meta,
                    });
                }
                continue;
            }
            if let Some(m) = fuzzy_match(query, &app.name) {
                let alias_bonus = self.alias_match_score(&key, query).unwrap_or(0);
                let run_bonus = if is_running { 90 } else { 0 };
                let path_bonus = if app.path.starts_with("/Applications/") { 45 } else if tier < 0 { -25 } else { 15 };
                out.push(SearchItem {
                    id: key.clone(),
                    kind: "app",
                    title: app.name.clone(),
                    subtitle: app.path.clone(),
                    payload: app.path.clone(),
                    badge: self.binding_badge(&key, "Application"),
                    score: (m.score + 160 + run_bonus + path_bonus).max(alias_bonus) + boost,
                    matches: m.indices,
                    pinned: false,
                    meta,
                });
            }
        }
    }

    fn collect_files(&self, query: &str, q_bytes: &[u8], cap: usize, out: &mut Vec<SearchItem>) {
        let Ok(files) = self.files.read() else { return };
        let frecency = self.frecency.read().ok();
        let now = now_unix();

        if query.is_empty() {
            let mut key_buf = String::with_capacity(128);
            for f in files.iter().take(cap) {
                key_buf.clear();
                key_buf.push_str("file:");
                key_buf.push_str(&f.path);
                let boost = frecency
                    .as_deref()
                    .map_or(0, |m| Self::frecency_boost_in(m, now, &key_buf));
                out.push(SearchItem {
                    id: key_buf.clone(),
                    kind: "file",
                    title: f.name().to_string(),
                    subtitle: f.dir_display(&self.home_dir),
                    payload: f.path.clone(),
                    badge: if f.is_dir { "Folder" } else { "File" }.to_string(),
                    score: 50 + boost,
                    matches: Vec::new(),
                    pinned: false,
                    meta: if f.is_dir { "dir" } else { "file" }.to_string(),
                });
            }
            return;
        }

        // Fast pass: reject non-matching filenames via raw byte subsequence check,
        // score without cloning any Strings, then select top `cap` before materializing.
        let mut hits: Vec<(i32, usize, Vec<usize>)> = Vec::with_capacity(cap * 2);
        let mut key_buf = String::with_capacity(128);
        for (idx, f) in files.iter().enumerate() {
            if !quick_subseq_bytes(q_bytes, &f.name_lower) {
                continue;
            }
            if let Some(m) = fuzzy_match(query, f.name()) {
                key_buf.clear();
                key_buf.push_str("file:");
                key_buf.push_str(&f.path);
                let boost = frecency
                    .as_deref()
                    .map_or(0, |m| Self::frecency_boost_in(m, now, &key_buf));
                hits.push((m.score + 20 + boost, idx, m.indices));
            }
        }
        if hits.len() > cap {
            hits.select_nth_unstable_by(cap, |a, b| b.0.cmp(&a.0));
            hits.truncate(cap);
        }
        hits.sort_unstable_by_key(|a| std::cmp::Reverse(a.0));
        for (score, idx, matches) in hits {
            let f = &files[idx];
            out.push(SearchItem {
                id: format!("file:{}", f.path),
                kind: "file",
                title: f.name().to_string(),
                subtitle: f.dir_display(&self.home_dir),
                payload: f.path.clone(),
                badge: if f.is_dir { "Folder" } else { "File" }.to_string(),
                score,
                matches,
                pinned: false,
                meta: if f.is_dir { "dir" } else { "file" }.to_string(),
            });
        }
    }

    fn collect_clipboard(&self, query: &str, q_lower: &str, cap: usize, out: &mut Vec<SearchItem>) {
        let Ok(items) = self.clipboard.read() else { return };

        let build_item = |item: &ClipboardEntry, score: i32, matches: Vec<usize>| -> SearchItem {
            let (is_img, preview, payload) = if let Some(rest) = item.content.strip_prefix("__MYCAST_IMG__|") {
                let mut parts = rest.splitn(2, '|');
                let path = parts.next().unwrap_or("").to_string();
                let dims = parts.next().unwrap_or("");
                let title = if dims.is_empty() {
                    "Image".to_string()
                } else {
                    format!("Image ({dims})")
                };
                (true, title, path)
            } else {
                (false, one_line_preview(&item.content, 84), item.content.clone())
            };

            let meta_str = if is_img {
                format!("{}|image", item.id)
            } else {
                item.id.to_string()
            };
            let badge_str = if item.pinned {
                "Pinned"
            } else if is_img {
                "Image"
            } else {
                "Clipboard"
            }
            .to_string();

            SearchItem {
                id: format!("clip:{}", item.id),
                kind: "clipboard",
                title: preview,
                subtitle: format_clip_subtitle(&item.source_app, item.created_at),
                payload,
                badge: badge_str,
                score,
                matches,
                pinned: item.pinned,
                meta: meta_str,
            }
        };

        if query.is_empty() {
            for (idx, item) in items.iter().take(cap).enumerate() {
                let base_score = if item.pinned { 10_000 } else { 5_000 } - (idx as i32);
                out.push(build_item(item, base_score, Vec::new()));
            }
            return;
        }

        // Score borrowed slices first; clone large clipboard payloads only for top `cap` winners.
        let mut hits: Vec<(i32, usize, Vec<usize>)> = Vec::with_capacity(cap.min(items.len()));
        for (idx, item) in items.iter().enumerate() {
            let (sub_pos, fuzzy) = if let Some(rest) = item.content.strip_prefix("__MYCAST_IMG__|") {
                let mut parts = rest.splitn(2, '|');
                let _path = parts.next();
                let dims = parts.next().unwrap_or("");
                let title = if dims.is_empty() {
                    "Image".to_string()
                } else {
                    format!("Image ({dims})")
                };
                let search = format!("image png screenshot {dims} {}", item.source_app).to_lowercase();
                (search.find(q_lower), fuzzy_match(query, &title))
            } else {
                let sub = item.content_lower.find(q_lower);
                let preview = one_line_preview(&item.content, 84);
                (sub, fuzzy_match(query, &preview))
            };

            if sub_pos.is_none() && fuzzy.is_none() {
                continue;
            }
            let (score, matches) = match (sub_pos, fuzzy) {
                (Some(p), Some(m)) => (m.score + 70 - (p as i32).min(40), m.indices),
                (Some(p), None) => (80 - (p as i32).min(40), Vec::new()),
                (None, Some(m)) => (m.score, m.indices),
                (None, None) => unreachable!(),
            };
            let pin_bonus = if item.pinned { 40 } else { 0 };
            hits.push((score + pin_bonus, idx, matches));
        }

        if hits.len() > cap {
            hits.select_nth_unstable_by(cap, |a, b| b.0.cmp(&a.0));
            hits.truncate(cap);
        }
        hits.sort_unstable_by_key(|a| std::cmp::Reverse(a.0));
        for (score, idx, matches) in hits {
            out.push(build_item(&items[idx], score, matches));
        }
    }

    fn collect_snippets(&self, query: &str, out: &mut Vec<SearchItem>) {
        let Ok(snippets) = self.snippets.read() else { return };
        for s in snippets.iter() {
            let key = format!("snip:{}", s.id);
            let boost = self.frecency_boost(&key);
            if query.is_empty() {
                out.push(SearchItem {
                    id: key,
                    kind: "snippet",
                    title: s.name.clone(),
                    subtitle: format!("{}  •  {}", s.keyword, one_line_preview(&s.content, 60)),
                    payload: s.content.clone(),
                    badge: s.keyword.clone(),
                    score: 40 + boost,
                    matches: Vec::new(),
                    pinned: false,
                    meta: s.id.to_string(),
                });
                continue;
            }
            let name_m = fuzzy_match(query, &s.name);
            let kw_m = fuzzy_match(query, &s.keyword);
            let best = match (name_m, kw_m) {
                (Some(a), Some(b)) => {
                    if b.score + 30 > a.score {
                        Some((b.score + 30, Vec::new()))
                    } else {
                        Some((a.score, a.indices))
                    }
                }
                (Some(a), None) => Some((a.score, a.indices)),
                (None, Some(b)) => Some((b.score + 30, Vec::new())),
                (None, None) => None,
            };
            if let Some((score, matches)) = best {
                out.push(SearchItem {
                    id: key,
                    kind: "snippet",
                    title: s.name.clone(),
                    subtitle: format!("{}  •  {}", s.keyword, one_line_preview(&s.content, 60)),
                    payload: s.content.clone(),
                    badge: s.keyword.clone(),
                    score: score + 65 + boost,
                    matches,
                    pinned: false,
                    meta: s.id.to_string(),
                });
            }
        }
    }

    fn collect_quicklink_triggers(&self, query: &str, out: &mut Vec<SearchItem>) {
        let Some((kw, rest)) = query.split_once(' ') else {
            return;
        };
        let rest = rest.trim();
        if rest.is_empty() {
            return;
        }
        let Ok(links) = self.quicklinks.read() else { return };
        for q in links.iter() {
            if q.keyword.eq_ignore_ascii_case(kw) {
                let url = if q.url_template.contains("{query}") {
                    q.url_template.replace("{query}", &url_encode(rest))
                } else {
                    q.url_template.clone()
                };
                out.push(SearchItem {
                    id: format!("qlink:{}", q.id),
                    kind: "quicklink",
                    title: format!("{}: {}", q.name, rest),
                    subtitle: url.clone(),
                    payload: url,
                    badge: format!("Quicklink · {}", q.keyword),
                    score: 1000,
                    matches: Vec::new(),
                    pinned: true,
                    meta: q.id.to_string(),
                });
            }
        }
    }

    fn collect_quicklinks(&self, query: &str, out: &mut Vec<SearchItem>) {
        let Ok(links) = self.quicklinks.read() else { return };
        for q in links.iter() {
            let key = format!("qlink:{}", q.id);
            let boost = self.frecency_boost(&key);
            if query.is_empty() {
                out.push(SearchItem {
                    id: key,
                    kind: "quicklink",
                    title: q.name.clone(),
                    subtitle: format!("Type `{} <query>`  •  {}", q.keyword, q.url_template),
                    payload: q.url_template.clone(),
                    badge: q.keyword.clone(),
                    score: 35 + boost,
                    matches: Vec::new(),
                    pinned: false,
                    meta: q.id.to_string(),
                });
                continue;
            }
            let name_m = fuzzy_match(query, &q.name);
            let kw_exact = q.keyword.eq_ignore_ascii_case(query);
            let (score, matches) = if kw_exact {
                (220, Vec::new())
            } else if let Some(m) = name_m {
                (m.score + 50, m.indices)
            } else {
                continue;
            };
            out.push(SearchItem {
                id: key,
                kind: "quicklink",
                title: q.name.clone(),
                subtitle: format!("Type `{} <query>`  •  {}", q.keyword, q.url_template),
                payload: q.url_template.clone(),
                badge: q.keyword.clone(),
                score: score + boost,
                matches,
                pinned: false,
                meta: q.id.to_string(),
            });
        }
    }

    fn collect_builtin_commands(&self, query: &str, out: &mut Vec<SearchItem>) {
        for cmd in BUILTIN_COMMANDS {
            let boost = self.frecency_boost(cmd.id);
            if query.is_empty() {
                out.push(SearchItem {
                    id: cmd.id.to_string(),
                    kind: "command",
                    title: cmd.title.to_string(),
                    subtitle: cmd.subtitle.to_string(),
                    payload: cmd.id.to_string(),
                    badge: "Command".to_string(),
                    score: 185 + boost,
                    matches: Vec::new(),
                    pinned: false,
                    meta: String::new(),
                });
                continue;
            }
            let title_m = fuzzy_match(query, cmd.title);
            let kw_m = fuzzy_match(query, cmd.keywords);
            let alias_s = self.alias_match_score(cmd.id, query);
            let best = match (title_m, kw_m, alias_s) {
                (_, _, Some(as_score)) => Some((as_score, Vec::new())),
                (Some(a), Some(b), None) => {
                    if a.score >= b.score {
                        Some((a.score + 170, a.indices))
                    } else {
                        Some((b.score + 90, Vec::new()))
                    }
                }
                (Some(a), None, None) => Some((a.score + 170, a.indices)),
                (None, Some(b), None) => Some((b.score + 90, Vec::new())),
                (None, None, None) => None,
            };
            if let Some((score, matches)) = best {
                out.push(SearchItem {
                    id: cmd.id.to_string(),
                    kind: "command",
                    title: cmd.title.to_string(),
                    subtitle: cmd.subtitle.to_string(),
                    payload: cmd.id.to_string(),
                    badge: "Command".to_string(),
                    score: score + boost,
                    matches,
                    pinned: false,
                    meta: String::new(),
                });
            }
        }
    }

    fn collect_windows(&self, query: &str, out: &mut Vec<SearchItem>) {
        for act in WINDOW_ACTIONS {
            let boost = self.frecency_boost(act.id);
            if query.is_empty() {
                out.push(SearchItem {
                    id: act.id.to_string(),
                    kind: "window",
                    title: act.title.to_string(),
                    subtitle: act.subtitle.to_string(),
                    payload: act.id.to_string(),
                    badge: "Command".to_string(),
                    score: 30 + boost,
                    matches: Vec::new(),
                    pinned: false,
                    meta: String::new(),
                });
                continue;
            }
            let title_m = fuzzy_match(query, act.title);
            let kw_m = fuzzy_match(query, act.keywords);
            let alias_s = self.alias_match_score(act.id, query);
            let best = match (title_m, kw_m, alias_s) {
                (_, _, Some(as_score)) => Some((as_score, Vec::new())),
                (Some(a), Some(b), None) => {
                    if a.score >= b.score {
                        Some((a.score + 75, a.indices))
                    } else {
                        Some((b.score + 35, Vec::new()))
                    }
                }
                (Some(a), None, None) => Some((a.score + 75, a.indices)),
                (None, Some(b), None) => Some((b.score + 35, Vec::new())),
                (None, None, None) => None,
            };
            if let Some((score, matches)) = best {
                out.push(SearchItem {
                    id: act.id.to_string(),
                    kind: "window",
                    title: act.title.to_string(),
                    subtitle: act.subtitle.to_string(),
                    payload: act.id.to_string(),
                    badge: self.binding_badge(act.id, "Command"),
                    score: score + boost,
                    matches,
                    pinned: false,
                    meta: String::new(),
                });
            }
        }
    }

    pub fn stats_json(&self) -> String {
        let app_count = self.apps.read().map(|v| v.len()).unwrap_or(0);
        let file_count = self.files.read().map(|v| v.len()).unwrap_or(0);
        let clip_count = self.clipboard.read().map(|v| v.len()).unwrap_or(0);
        let snip_count = self.snippets.read().map(|v| v.len()).unwrap_or(0);
        let ql_count = self.quicklinks.read().map(|v| v.len()).unwrap_or(0);
        let indexing = self.indexing.load(Ordering::Relaxed);
        format!(
            "{{\"app_count\":{app_count},\"file_count\":{file_count},\"clipboard_count\":{clip_count},\"snippet_count\":{snip_count},\"quicklink_count\":{ql_count},\"indexing\":{indexing}}}"
        )
    }

    pub fn record_use(&self, key: &str) {
        if let Ok(entry) = self.storage.record_use(key) {
            if let Ok(mut map) = self.frecency.write() {
                map.insert(key.to_string(), entry);
            }
        }
    }

    pub fn add_clipboard(&self, content: &str, source_app: &str) -> i64 {
        let id = self.storage.add_clipboard(content, source_app).unwrap_or(0);
        if id > 0 {
            if let Ok(mut guard) = self.clipboard.write() {
                let was_pinned = guard
                    .iter()
                    .find(|e| e.id == id)
                    .map(|e| e.pinned)
                    .unwrap_or(false);
                guard.retain(|e| e.id != id);
                let entry = ClipboardEntry {
                    id,
                    content: content.to_string(),
                    content_lower: content.to_lowercase(),
                    source_app: source_app.to_string(),
                    created_at: now_unix(),
                    pinned: was_pinned,
                };
                if was_pinned {
                    guard.insert(0, entry);
                } else {
                    let insert_pos = guard.iter().take_while(|e| e.pinned).count();
                    guard.insert(insert_pos, entry);
                }
                // Keep in-memory unpinned count aligned with 500 cap
                let mut unpinned_seen = 0usize;
                guard.retain(|e| {
                    if e.pinned {
                        true
                    } else {
                        unpinned_seen += 1;
                        unpinned_seen <= 500
                    }
                });
            }
        }
        id
    }

    pub fn toggle_clipboard_pin(&self, id: i64) -> bool {
        let ok = self.storage.toggle_clipboard_pin(id).unwrap_or(false);
        if ok {
            if let Ok(all) = self.storage.load_clipboard(500) {
                if let Ok(mut guard) = self.clipboard.write() {
                    *guard = all;
                }
            }
        }
        ok
    }

    pub fn delete_clipboard(&self, id: i64) -> bool {
        let ok = self.storage.delete_clipboard(id).unwrap_or(false);
        if ok {
            if let Ok(mut guard) = self.clipboard.write() {
                guard.retain(|e| e.id != id);
            }
        }
        ok
    }

    pub fn clear_clipboard(&self, keep_pinned: bool) -> bool {
        let ok = self.storage.clear_clipboard(keep_pinned).unwrap_or(false);
        if ok {
            if let Ok(mut guard) = self.clipboard.write() {
                if keep_pinned {
                    guard.retain(|e| e.pinned);
                } else {
                    guard.clear();
                }
            }
        }
        ok
    }

    pub fn list_snippets_json(&self) -> String {
        let Ok(snips) = self.snippets.read() else {
            return "[]".to_string();
        };
        let mut out = String::from("[");
        for (i, s) in snips.iter().enumerate() {
            if i > 0 { out.push(','); }
            let _ = write!(out, "{{\"id\":{},\"name\":", s.id);
            push_json_str(&mut out, &s.name);
            out.push_str(",\"keyword\":");
            push_json_str(&mut out, &s.keyword);
            out.push_str(",\"content\":");
            push_json_str(&mut out, &s.content);
            let _ = write!(out, ",\"use_count\":{}}}", s.use_count);
        }
        out.push(']');
        out
    }

    pub fn upsert_snippet(&self, id: i64, name: &str, keyword: &str, content: &str) -> i64 {
        let res = self.storage.upsert_snippet(id, name, keyword, content).unwrap_or(0);
        if res > 0 {
            if let Ok(all) = self.storage.load_snippets() {
                if let Ok(mut guard) = self.snippets.write() {
                    *guard = all;
                }
            }
        }
        res
    }

    pub fn delete_snippet(&self, id: i64) -> bool {
        let ok = self.storage.delete_snippet(id).unwrap_or(false);
        if ok {
            if let Ok(mut guard) = self.snippets.write() {
                guard.retain(|s| s.id != id);
            }
        }
        ok
    }

    pub fn match_snippet_suffix_json(&self, buffer: &str, clipboard_text: &str) -> Option<String> {
        let Ok(snips) = self.snippets.read() else { return None };
        for s in snips.iter() {
            if !s.keyword.is_empty() && buffer.ends_with(&s.keyword) {
                let expanded = expand_placeholders(&s.content, clipboard_text);
                let kw_chars = s.keyword.chars().count();
                let mut out = String::new();
                let _ = write!(out, "{{\"id\":{},\"keyword_len\":{},\"expanded\":", s.id, kw_chars);
                push_json_str(&mut out, &expanded);
                out.push('}');
                return Some(out);
            }
        }
        None
    }

    pub fn list_quicklinks_json(&self) -> String {
        let Ok(links) = self.quicklinks.read() else {
            return "[]".to_string();
        };
        let mut out = String::from("[");
        for (i, q) in links.iter().enumerate() {
            if i > 0 { out.push(','); }
            let _ = write!(out, "{{\"id\":{},\"name\":", q.id);
            push_json_str(&mut out, &q.name);
            out.push_str(",\"keyword\":");
            push_json_str(&mut out, &q.keyword);
            out.push_str(",\"url_template\":");
            push_json_str(&mut out, &q.url_template);
            let _ = write!(out, ",\"use_count\":{}}}", q.use_count);
        }
        out.push(']');
        out
    }

    pub fn upsert_quicklink(&self, id: i64, name: &str, keyword: &str, url_template: &str) -> i64 {
        let res = self.storage.upsert_quicklink(id, name, keyword, url_template).unwrap_or(0);
        if res > 0 {
            if let Ok(all) = self.storage.load_quicklinks() {
                if let Ok(mut guard) = self.quicklinks.write() {
                    *guard = all;
                }
            }
        }
        res
    }

    pub fn delete_quicklink(&self, id: i64) -> bool {
        let ok = self.storage.delete_quicklink(id).unwrap_or(false);
        if ok {
            if let Ok(mut guard) = self.quicklinks.write() {
                guard.retain(|q| q.id != id);
            }
        }
        ok
    }

    fn alias_match_score(&self, target_id: &str, query: &str) -> Option<i32> {
        let Ok(map) = self.bindings.read() else { return None };
        let b = map.get(target_id)?;
        if b.alias.is_empty() {
            return None;
        }
        if b.alias.eq_ignore_ascii_case(query) {
            return Some(900);
        }
        if b.alias.to_ascii_lowercase().starts_with(&query.to_ascii_lowercase()) {
            return Some(550);
        }
        None
    }

    fn binding_badge(&self, _target_id: &str, fallback: &str) -> String {
        fallback.to_string()
    }

    pub fn list_command_bindings_json(&self) -> String {
        let Ok(map) = self.bindings.read() else {
            return "[]".to_string();
        };
        let mut items: Vec<&CommandBinding> = map.values().collect();
        items.sort_by(|a, b| a.label.cmp(&b.label).then_with(|| a.target_id.cmp(&b.target_id)));
        let mut out = String::from("[");
        for (i, b) in items.iter().enumerate() {
            if i > 0 { out.push(','); }
            out.push_str("{\"target_id\":");
            push_json_str(&mut out, &b.target_id);
            out.push_str(",\"label\":");
            push_json_str(&mut out, &b.label);
            out.push_str(",\"alias\":");
            push_json_str(&mut out, &b.alias);
            out.push_str(",\"hotkey\":");
            push_json_str(&mut out, &b.hotkey);
            out.push('}');
        }
        out.push(']');
        out
    }

    pub fn upsert_command_binding(
        &self,
        target_id: &str,
        label: &str,
        alias: &str,
        hotkey: &str,
    ) -> bool {
        let ok = self
            .storage
            .upsert_command_binding(target_id, label, alias, hotkey)
            .unwrap_or(false);
        if ok {
            if let Ok(all) = self.storage.load_command_bindings() {
                if let Ok(mut guard) = self.bindings.write() {
                    *guard = all.into_iter().map(|b| (b.target_id.clone(), b)).collect();
                }
            }
        }
        ok
    }

    pub fn delete_command_binding(&self, target_id: &str) -> bool {
        let ok = self.storage.delete_command_binding(target_id).unwrap_or(false);
        if ok {
            if let Ok(mut guard) = self.bindings.write() {
                guard.remove(target_id);
            }
        }
        ok
    }
}

fn one_line_preview(s: &str, max_chars: usize) -> String {
    let mut out = String::with_capacity(max_chars.min(s.len()) + 4);
    let mut count = 0usize;
    let mut prev_space = false;
    for ch in s.trim().chars() {
        if count >= max_chars {
            out.push('…');
            break;
        }
        if ch.is_whitespace() {
            if !prev_space {
                out.push(' ');
                count += 1;
                prev_space = true;
            }
        } else {
            out.push(ch);
            count += 1;
            prev_space = false;
        }
    }
    out
}

fn format_clip_subtitle(source_app: &str, created_at: i64) -> String {
    let diff = (now_unix() - created_at).max(0);
    let ago = if diff < 60 {
        "just now".to_string()
    } else if diff < 3600 {
        format!("{}m ago", diff / 60)
    } else if diff < 86400 {
        format!("{}h ago", diff / 3600)
    } else {
        format!("{}d ago", diff / 86400)
    };
    if source_app.is_empty() {
        ago
    } else {
        format!("{source_app}  •  {ago}")
    }
}

/* -------------------- Local Time & Snippet Placeholders -------------------- */

#[repr(C)]
struct Tm {
    tm_sec: i32,
    tm_min: i32,
    tm_hour: i32,
    tm_mday: i32,
    tm_mon: i32,
    tm_year: i32,
    tm_wday: i32,
    tm_yday: i32,
    tm_isdst: i32,
    tm_gmtoff: isize,
    tm_zone: *const c_char,
}

extern "C" {
    fn time(t: *mut isize) -> isize;
    fn localtime_r(timep: *const isize, result: *mut Tm) -> *mut Tm;
}

fn local_time_parts() -> (String, String) {
    unsafe {
        let now = time(std::ptr::null_mut());
        let mut tm = std::mem::zeroed::<Tm>();
        localtime_r(&now, &mut tm);
        let date = format!("{:04}-{:02}-{:02}", tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday);
        let hm = format!("{:02}:{:02}", tm.tm_hour, tm.tm_min);
        (date, hm)
    }
}

pub fn expand_placeholders(content: &str, clipboard_text: &str) -> String {
    if !content.contains('{') {
        return content.to_string();
    }
    let (date, hm) = local_time_parts();
    let datetime = format!("{date} {hm}");
    content
        .replace("{date}", &date)
        .replace("{time}", &hm)
        .replace("{datetime}", &datetime)
        .replace("{clipboard}", clipboard_text)
}

/* -------------------- C FFI Surface -------------------- */

fn c_to_str<'a>(ptr: *const c_char) -> &'a str {
    if ptr.is_null() {
        return "";
    }
    unsafe { CStr::from_ptr(ptr) }.to_str().unwrap_or("")
}

fn string_to_c(s: String) -> *mut c_char {
    let sanitized = s.replace('\0', "");
    CString::new(sanitized)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn mycast_engine_new(db_path: *const c_char) -> *mut MycastEngine {
    let path = c_to_str(db_path);
    match MycastEngine::new(path) {
        Ok(engine) => Box::into_raw(Box::new(engine)),
        Err(_) => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn mycast_engine_free(engine: *mut MycastEngine) {
    if !engine.is_null() {
        unsafe { drop(Box::from_raw(engine)); }
    }
}

#[no_mangle]
pub unsafe extern "C" fn mycast_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe { drop(CString::from_raw(ptr)); }
    }
}

#[no_mangle]
pub unsafe extern "C" fn mycast_start_indexing(engine: *mut MycastEngine) {
    if let Some(eng) = unsafe { engine.as_ref() } {
        eng.start_indexing();
    }
}

#[no_mangle]
pub unsafe extern "C" fn mycast_refresh_apps(engine: *mut MycastEngine) {
    if let Some(eng) = unsafe { engine.as_ref() } {
        eng.refresh_apps();
    }
}

#[no_mangle]
pub unsafe extern "C" fn mycast_set_running_apps(
    engine: *const MycastEngine,
    paths_newline_sep: *const c_char,
) {
    if let Some(eng) = unsafe { engine.as_ref() } {
        eng.set_running_apps(c_to_str(paths_newline_sep));
    }
}

#[no_mangle]
pub unsafe extern "C" fn mycast_search(
    engine: *const MycastEngine,
    query: *const c_char,
    mode: u32,
    limit: u32,
) -> *mut c_char {
    let Some(eng) = (unsafe { engine.as_ref() }) else {
        return string_to_c("{\"query_us\":0,\"calc\":null,\"items\":[]}".to_string());
    };
    string_to_c(eng.search_json(c_to_str(query), mode, limit as usize))
}

#[no_mangle]
pub unsafe extern "C" fn mycast_stats(engine: *const MycastEngine) -> *mut c_char {
    let Some(eng) = (unsafe { engine.as_ref() }) else {
        return string_to_c("{}".to_string());
    };
    string_to_c(eng.stats_json())
}

#[no_mangle]
pub unsafe extern "C" fn mycast_record_use(engine: *const MycastEngine, item_key: *const c_char) {
    if let Some(eng) = unsafe { engine.as_ref() } {
        eng.record_use(c_to_str(item_key));
    }
}

#[no_mangle]
pub unsafe extern "C" fn mycast_add_clipboard(
    engine: *const MycastEngine,
    content: *const c_char,
    source_app: *const c_char,
) -> i64 {
    let Some(eng) = (unsafe { engine.as_ref() }) else { return 0 };
    eng.add_clipboard(c_to_str(content), c_to_str(source_app))
}

#[no_mangle]
pub unsafe extern "C" fn mycast_toggle_clipboard_pin(engine: *const MycastEngine, id: i64) -> bool {
    let Some(eng) = (unsafe { engine.as_ref() }) else { return false };
    eng.toggle_clipboard_pin(id)
}

#[no_mangle]
pub unsafe extern "C" fn mycast_delete_clipboard(engine: *const MycastEngine, id: i64) -> bool {
    let Some(eng) = (unsafe { engine.as_ref() }) else { return false };
    eng.delete_clipboard(id)
}

#[no_mangle]
pub unsafe extern "C" fn mycast_clear_clipboard(engine: *const MycastEngine, keep_pinned: bool) -> bool {
    let Some(eng) = (unsafe { engine.as_ref() }) else { return false };
    eng.clear_clipboard(keep_pinned)
}

#[no_mangle]
pub unsafe extern "C" fn mycast_list_snippets(engine: *const MycastEngine) -> *mut c_char {
    let Some(eng) = (unsafe { engine.as_ref() }) else {
        return string_to_c("[]".to_string());
    };
    string_to_c(eng.list_snippets_json())
}

#[no_mangle]
pub unsafe extern "C" fn mycast_upsert_snippet(
    engine: *const MycastEngine,
    id: i64,
    name: *const c_char,
    keyword: *const c_char,
    content: *const c_char,
) -> i64 {
    let Some(eng) = (unsafe { engine.as_ref() }) else { return 0 };
    eng.upsert_snippet(id, c_to_str(name), c_to_str(keyword), c_to_str(content))
}

#[no_mangle]
pub unsafe extern "C" fn mycast_delete_snippet(engine: *const MycastEngine, id: i64) -> bool {
    let Some(eng) = (unsafe { engine.as_ref() }) else { return false };
    eng.delete_snippet(id)
}

#[no_mangle]
pub unsafe extern "C" fn mycast_match_snippet_suffix(
    engine: *const MycastEngine,
    buffer: *const c_char,
    clipboard_text: *const c_char,
) -> *mut c_char {
    let Some(eng) = (unsafe { engine.as_ref() }) else { return std::ptr::null_mut() };
    match eng.match_snippet_suffix_json(c_to_str(buffer), c_to_str(clipboard_text)) {
        Some(json) => string_to_c(json),
        None => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn mycast_expand_snippet(
    content: *const c_char,
    clipboard_text: *const c_char,
) -> *mut c_char {
    string_to_c(expand_placeholders(c_to_str(content), c_to_str(clipboard_text)))
}

#[no_mangle]
pub unsafe extern "C" fn mycast_list_quicklinks(engine: *const MycastEngine) -> *mut c_char {
    let Some(eng) = (unsafe { engine.as_ref() }) else {
        return string_to_c("[]".to_string());
    };
    string_to_c(eng.list_quicklinks_json())
}

#[no_mangle]
pub unsafe extern "C" fn mycast_upsert_quicklink(
    engine: *const MycastEngine,
    id: i64,
    name: *const c_char,
    keyword: *const c_char,
    url_template: *const c_char,
) -> i64 {
    let Some(eng) = (unsafe { engine.as_ref() }) else { return 0 };
    eng.upsert_quicklink(id, c_to_str(name), c_to_str(keyword), c_to_str(url_template))
}

#[no_mangle]
pub unsafe extern "C" fn mycast_delete_quicklink(engine: *const MycastEngine, id: i64) -> bool {
    let Some(eng) = (unsafe { engine.as_ref() }) else { return false };
    eng.delete_quicklink(id)
}

#[no_mangle]
pub unsafe extern "C" fn mycast_list_command_bindings(engine: *const MycastEngine) -> *mut c_char {
    let Some(eng) = (unsafe { engine.as_ref() }) else {
        return string_to_c("[]".to_string());
    };
    string_to_c(eng.list_command_bindings_json())
}

#[no_mangle]
pub unsafe extern "C" fn mycast_upsert_command_binding(
    engine: *const MycastEngine,
    target_id: *const c_char,
    label: *const c_char,
    alias: *const c_char,
    hotkey: *const c_char,
) -> bool {
    let Some(eng) = (unsafe { engine.as_ref() }) else { return false };
    eng.upsert_command_binding(
        c_to_str(target_id),
        c_to_str(label),
        c_to_str(alias),
        c_to_str(hotkey),
    )
}

#[no_mangle]
pub unsafe extern "C" fn mycast_delete_command_binding(
    engine: *const MycastEngine,
    target_id: *const c_char,
) -> bool {
    let Some(eng) = (unsafe { engine.as_ref() }) else { return false };
    eng.delete_command_binding(c_to_str(target_id))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn end_to_end_engine_flow() {
        let db = format!("/tmp/mycast_test_{}.db", std::process::id());
        let _ = std::fs::remove_file(&db);
        let eng = MycastEngine::new(&db).expect("engine init");

        // Clipboard add + search
        let cid = eng.add_clipboard("hello rust launcher", "Terminal");
        assert!(cid > 0);
        let clip_json = eng.search_json("launcher", 2, 10);
        assert!(clip_json.contains("hello rust launcher"));

        // Quicklink trigger
        let ql_json = eng.search_json("gh mycast", 0, 10);
        assert!(ql_json.contains("https://github.com/search?q=mycast"));

        // Calculator
        let calc_json = eng.search_json("100 km to mi", 0, 10);
        assert!(calc_json.contains("62.13711922 mi"));

        // Snippet suffix expansion
        let m = eng
            .match_snippet_suffix_json("hi ;mdlink", "https://example.com")
            .expect("snippet match");
        assert!(m.contains("[Link](https://example.com)"));

        let _ = std::fs::remove_file(&db);
    }
}
