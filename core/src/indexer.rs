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

#[derive(Debug, Clone)]
pub struct FileEntry {
    pub name: String,
    pub name_lower: Vec<u8>,
    pub path: String,
    pub dir_display: String,
    pub is_dir: bool,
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
    ".cache",
    "dist",
    "build",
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

/// Parallel directory walker indexing common user folders + top-level macOS folders in milliseconds.
pub fn scan_user_files() -> Vec<FileEntry> {
    let Ok(home) = std::env::var("HOME") else {
        return Vec::new();
    };
    let home_path = PathBuf::from(&home);

    let candidate_roots = [
        "Desktop",
        "Documents",
        "Downloads",
        "Projects",
        "Developer",
        "Code",
        "workspace",
        "Notes",
        "Pictures",
        "Movies",
        "Music",
        "Library/Mobile Documents/com~apple~CloudDocs",
    ];

    // Deduplicate case-insensitively on macOS APFS via canonicalize().
    let mut seen_roots = HashSet::new();
    let mut roots: Vec<PathBuf> = Vec::new();
    for sub in candidate_roots {
        let p = home_path.join(sub);
        if p.is_dir() {
            let canon = fs::canonicalize(&p).unwrap_or(p);
            if seen_roots.insert(canon.clone()) {
                roots.push(canon);
            }
        }
    }

    // Seed top-level key macOS directories so searching "Applications", "Downloads", "Desktop", etc. matches immediately.
    let mut all = Vec::with_capacity(16_384);
    let top_folders: &[(&str, &str, &str)] = &[
        ("Applications", "/Applications", "/"),
        ("Home", &home, "/Users"),
    ];
    for (name, path, parent_disp) in top_folders {
        if Path::new(path).is_dir() {
            all.push(FileEntry {
                name_lower: name.to_ascii_lowercase().into_bytes(),
                name: (*name).to_string(),
                path: (*path).to_string(),
                dir_display: (*parent_disp).to_string(),
                is_dir: true,
            });
        }
    }
    for r in &roots {
        if let Some(fname) = r.file_name().and_then(|n| n.to_str()) {
            let display_name = if fname == "com~apple~CloudDocs" { "iCloud Drive" } else { fname };
            let path_str = r.to_string_lossy().into_owned();
            all.push(FileEntry {
                name_lower: display_name.to_ascii_lowercase().into_bytes(),
                name: display_name.to_string(),
                path: path_str,
                dir_display: "~".to_string(),
                is_dir: true,
            });
        }
    }

    if roots.is_empty() {
        return all;
    }

    let per_root_cap = (MAX_FILES / roots.len().max(1)).max(4_000);
    let mut handles = Vec::with_capacity(roots.len());

    for root in roots {
        let home_prefix = home.clone();
        handles.push(thread::spawn(move || {
            let mut local = Vec::with_capacity(2048);
            walk_dir(&root, 0, per_root_cap, &home_prefix, &mut local);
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
    home_prefix: &str,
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
        if is_dir && (SKIP_DIRS.contains(&fname) || fname.ends_with(".app") || fname.ends_with(".xcodeproj") || fname.ends_with(".xcworkspace") || fname.ends_with(".bundle") || fname.ends_with(".framework")) {
            continue;
        }

        let path_str = path.to_string_lossy().into_owned();
        let parent_str = path
            .parent()
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_default();
        let dir_display = if let Some(stripped) = parent_str.strip_prefix(home_prefix) {
            format!("~{stripped}")
        } else {
            parent_str
        };

        out.push(FileEntry {
            name_lower: fname.to_ascii_lowercase().into_bytes(),
            name: fname.to_string(),
            path: path_str,
            dir_display,
            is_dir,
        });

        if is_dir && depth < MAX_DEPTH {
            subdirs.push(path);
        }
    }

    for sub in subdirs {
        if out.len() >= cap {
            break;
        }
        walk_dir(&sub, depth + 1, cap, home_prefix, out);
    }
}
