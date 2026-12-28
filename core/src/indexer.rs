//! Fast parallel macOS Application & File indexer in pure Rust.

use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::thread;

#[derive(Debug, Clone)]
pub struct AppEntry {
    pub name: String,
    pub name_lower: Vec<u8>,
    pub path: String,
}

/// Compact file record: stores `path` once and slices `name` zero-copy (~60% less RAM than 4 Strings).
#[derive(Debug, Clone)]
pub struct FileEntry {
    pub path: String,
    pub name_lower: Box<[u8]>,
    name_offset: u16,
    custom_name: Option<Box<str>>,
    pub is_dir: bool,
}

impl FileEntry {
    fn from_path(path: String, is_dir: bool, custom_name: Option<&str>) -> Self {
        let name_offset = path
            .rfind('/')
            .map(|i| (i + 1).min(u16::MAX as usize) as u16)
            .unwrap_or(0);
        let display_name = custom_name.unwrap_or(&path[name_offset as usize..]);
        let name_lower = display_name.to_ascii_lowercase().into_bytes().into_boxed_slice();
        Self {
            path,
            name_lower,
            name_offset,
            custom_name: custom_name.map(|s| s.into()),
            is_dir,
        }
    }

    #[inline]
    pub fn name(&self) -> &str {
        if let Some(ref custom) = self.custom_name {
            custom
        } else {
            let off = self.name_offset as usize;
            if off <= self.path.len() {
                &self.path[off..]
            } else {
                &self.path
            }
        }
    }

    pub fn dir_display(&self, home_prefix: &str) -> String {
        let parent = match self.path.rfind('/') {
            Some(0) => "/",
            Some(i) => &self.path[..i],
            None => "",
        };
        if !home_prefix.is_empty() {
            if parent == home_prefix {
                return "~".to_string();
            }
            if let Some(stripped) = parent.strip_prefix(home_prefix) {
                if stripped.starts_with('/') {
                    return format!("~{stripped}");
                }
            }
        }
        parent.to_string()
    }
}

const SKIP_DIRS: &[&str] = &[
    ".git",
    ".hg",
    ".svn",
    "node_modules",
    "target",
    ".build",
    "DerivedData",
    "Pods",
    ".venv",
    "venv",
    "__pycache__",
    ".next",
    ".nuxt",
    ".svelte-kit",
    ".turbo",
    ".parcel-cache",
    ".cache",
    "coverage",
    "vendor",
    "dist",
    "build",
    "Intermediate",
    "Binaries",
    "Saved",
    ".Trash",
    "Library",
    "Caches",
];

const MAX_FILES: usize = 60_000;
const MAX_DEPTH: usize = 7;

/// Discover macOS `.app` bundles across standard directories.
pub fn scan_applications() -> Vec<AppEntry> {
    let mut roots = vec![
        PathBuf::from("/Applications"),
        PathBuf::from("/System/Applications"),
        PathBuf::from("/System/Applications/Utilities"),
        PathBuf::from("/System/Library/CoreServices/Applications"),
    ];
    if let Ok(home) = std::env::var("HOME") {
        roots.push(PathBuf::from(&home).join("Applications"));
        roots.push(PathBuf::from(&home).join("Applications/Chrome Apps.localized"));
    }

    let mut seen = HashSet::new();
    let mut apps = Vec::with_capacity(128);

    for root in roots {
        scan_apps_in_dir(&root, 0, &mut seen, &mut apps);
    }

    apps.sort_by(|a, b| a.name_lower.cmp(&b.name_lower));
    apps
}

fn scan_apps_in_dir(dir: &Path, depth: usize, seen: &mut HashSet<String>, out: &mut Vec<AppEntry>) {
    if depth > 2 {
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let Some(fname) = path.file_name().and_then(|n| n.to_str()) else {
            continue;
        };
        if fname.starts_with('.') {
            continue;
        }
        if fname.ends_with(".app") {
            let display = fname.trim_end_matches(".app").to_string();
            let path_str = path.to_string_lossy().into_owned();
            if seen.insert(path_str.clone()) {
                out.push(AppEntry {
                    name_lower: display.to_ascii_lowercase().into_bytes(),
                    name: display,
                    path: path_str,
                });
            }
        } else if path.is_dir() && !path.is_symlink() {
            scan_apps_in_dir(&path, depth + 1, seen, out);
        }
    }
}

/// Parallel directory walker dynamically indexing all visible folders & files in `$HOME`
/// (plus iCloud Drive and `/Applications`) so custom folders in `~` are always found.
pub fn scan_user_files() -> Vec<FileEntry> {
    let Ok(home) = std::env::var("HOME") else {
        return Vec::new();
    };
    let home_path = PathBuf::from(&home);

    // Seed top-level key macOS directories so searching "Applications", "Home", etc. matches immediately.
    let mut all = Vec::with_capacity(16_384);
    let top_folders: &[(&str, &str)] = &[
        ("Applications", "/Applications"),
        ("Home", &home),
    ];
    for (name, path) in top_folders {
        if Path::new(path).is_dir() {
            all.push(FileEntry::from_path((*path).to_string(), true, Some(name)));
        }
    }

    // Dynamically discover all non-hidden directories & files directly inside `$HOME`
    // (skipping `Library`, `.app` bundles, and Apple media folders whose contents trigger
    // Music / TV / Photos TCC prompts on first launch), deduplicating case-insensitively on APFS.
    let mut seen_roots = HashSet::new();
    let mut roots: Vec<PathBuf> = Vec::new();
    let home_skip: &[&str] = &["Library", "Applications", "Public", "Music", "Movies", "Pictures"];

    // Add Apple media folders & iCloud Drive as top-level shortcuts without walking inside them
    // (avoids triggering Apple Music, Apple TV, Photos, and iCloud container TCC dialogs).
    let shortcut_only: &[(&str, PathBuf)] = &[
        ("Pictures", home_path.join("Pictures")),
        ("Movies", home_path.join("Movies")),
        ("Music", home_path.join("Music")),
        ("iCloud Drive", home_path.join("Library/Mobile Documents/com~apple~CloudDocs")),
    ];
    for (label, p) in shortcut_only {
        if p.is_dir() {
            all.push(FileEntry::from_path(
                p.to_string_lossy().into_owned(),
                true,
                Some(label),
            ));
        }
    }

    if let Ok(entries) = fs::read_dir(&home_path) {
        for entry in entries.flatten() {
            let Ok(ft) = entry.file_type() else { continue };
            if ft.is_symlink() {
                continue;
            }
            let path = entry.path();
            let Some(fname) = path.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            if fname.starts_with('.') || home_skip.contains(&fname) {
                continue;
            }
            if ft.is_dir() {
                if SKIP_DIRS.contains(&fname) || fname.ends_with(".app") {
                    continue;
                }
                let canon = fs::canonicalize(&path).unwrap_or(path);
                if seen_roots.insert(canon.clone()) {
                    roots.push(canon);
                }
            } else {
                let path_str = path.to_string_lossy().into_owned();
                all.push(FileEntry::from_path(path_str, false, None));
            }
        }
    }

    for r in &roots {
        if let Some(fname) = r.file_name().and_then(|n| n.to_str()) {
            let path_str = r.to_string_lossy().into_owned();
            all.push(FileEntry::from_path(path_str, true, Some(fname)));
        }
    }

    if roots.is_empty() {
        return all;
    }

    let per_root_cap = (MAX_FILES / roots.len().max(1)).max(4_000);
    let mut handles = Vec::with_capacity(roots.len());

    for root in roots {
        handles.push(thread::spawn(move || {
            let mut local = Vec::with_capacity(2048);
            walk_dir(&root, 0, per_root_cap, &mut local);
            local
        }));
    }

    for h in handles {
        if let Ok(mut chunk) = h.join() {
            all.append(&mut chunk);
            if all.len() >= MAX_FILES {
                all.truncate(MAX_FILES);
                break;
            }
        }
    }
    all
}

fn walk_dir(
    dir: &Path,
    depth: usize,
    cap: usize,
    out: &mut Vec<FileEntry>,
) {
    if depth > MAX_DEPTH || out.len() >= cap {
        return;
    }
    let Ok(read_dir) = fs::read_dir(dir) else {
        return;
    };

    let mut subdirs = Vec::new();

    for entry in read_dir.flatten() {
        if out.len() >= cap {
            break;
        }
        let Ok(ft) = entry.file_type() else {
            continue;
        };
        if ft.is_symlink() {
            continue;
        }
        let path = entry.path();
        let Some(fname) = path.file_name().and_then(|n| n.to_str()) else {
            continue;
        };
        if fname.starts_with('.') {
            continue;
        }
        let is_dir = ft.is_dir();
        if is_dir && (SKIP_DIRS.contains(&fname)
            || fname.ends_with(".app")
            || fname.ends_with(".xcodeproj")
            || fname.ends_with(".xcworkspace")
            || fname.ends_with(".bundle")
            || fname.ends_with(".framework")
            || fname.ends_with(".photoslibrary")
            || fname.ends_with(".photolibrary")
            || fname.ends_with(".musiclibrary")
            || fname.ends_with(".tvlibrary")
            || fname.ends_with(".imovielibrary")
            || fname.ends_with(".fcpbundle"))
        {
            continue;
        }

        let path_str = path.to_string_lossy().into_owned();
        out.push(FileEntry::from_path(path_str, is_dir, None));

        if is_dir && depth < MAX_DEPTH {
            subdirs.push(path);
        }
    }

    for sub in subdirs {
        if out.len() >= cap {
            break;
        }
        walk_dir(&sub, depth + 1, cap, out);
    }
}
