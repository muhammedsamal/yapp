<p align="center">
  <img src="app/Resources/AppIcon.png" width="120" alt="Mycast App Icon" />
</p>

# Mycast

An ultra-fast, local-first native macOS launcher & productivity suite powered by a **zero-dependency Rust core** (`libmycast_core.a`) and a **native SwiftUI + AppKit UI** with macOS Liquid Glass. Zero telemetry, zero accounts, zero subscriptions.

## Features

- **Sub-Millisecond Fuzzy Search & App Switcher**: Smith-Waterman-style Rust matcher with word/camelCase boundary scoring, frecency ranking, and running-app prioritization.
- **2-Pane Miller-Column Folder Browser**: Preview folder contents inline and drill in/out with `→` / `←` without leaving the launcher.
- **Contextual Actions Popover (`⌘K`)**: Type-to-filter actions for whatever is highlighted — Quit / Force Quit / Uninstall apps (with Trash cleanup), Open in Ghostty (`⌘G`), inline Rename (`⌘R`), Reveal in Finder (`⌘↩`), Copy File/Path, Move to Trash (`⌃X`).
- **Clipboard History (`⌥ Space`)**: Text & Retina PNG image history in SQLite WAL (500 unpinned + unlimited pinned), privacy-aware (skips password managers & concealed types), press `↩` to paste directly into the active input.
- **Screenshots, Studio Editor, OCR & Screen Recording**:
  - `⇧⌘3` Fullscreen · `⇧⌘4` Area · `⇧⌘5` Window · Vision OCR · Native Screen Recording
  - Floating Liquid Glass annotation editor (`V` Select, `C` Crop, `D` Pen, `H` Highlighter, `A` Arrow, `R` Rect, `O` Circle, `G` Triangle, `T` Text, `B` Blur, `N` Step, Beautify gradient backdrops) with tool-specific cursors and automatic Copy & Save to `~/Documents/Screenshots`.
- **MyVoice Offline Dictation (`Right ⌘`)**: Local Metal-accelerated `whisper.cpp` voice-to-text with a minimal floating waveform pill that copies and auto-pastes into the active input box.
- **Live System Monitor (`⌥ M`)**: Real-time Darwin/IOKit CPU (with per-core usage & top processes), Memory, Disk, Power, and Network stats with rolling numeric transitions and a centered bottom HUD capsule.
- **Apple Calendar Integration (`EventKit`)**: Displays your closest active or upcoming meeting above Suggestions with live countdown and one-click Join Meet/Zoom/Teams links (strictly bounded by a configurable lookahead window).
- **Window Management**: Snap, tile, center, cycle displays, and restore windows via native `AXUIElement` APIs.
- **Snippets, Calculator & Quicklinks**: Live `CGEvent` text expansion (`{date}`, `{time}`, `{datetime}`, `{clipboard}`), recursive-descent math/unit/hex/percentage calculator, and keyword quicklinks.
- **Media Converter**: Native `ffmpeg` / `sips` image, video, and audio converter with presets, drag-and-drop, trim, scale, and EXIF stripping.
- **Raycast Importer**: Import snippets, quicklinks, aliases, and hotkeys from an unencrypted `.rayconfig` export.

## Architecture

- **`core/`** — Pure Rust static library (`mycast-core`) with zero crates.io dependencies:
  - `matcher.rs`: Bounded DP + greedy subsequence fuzzy matcher
  - `indexer.rs`: Parallel macOS `.app` and `$HOME` directory walker
  - `calc.rs`: Recursive-descent math & unit conversion engine
  - `sqlite.rs` / `storage.rs`: RAII wrapper over macOS system `libsqlite3` (WAL mode, `0700`/`0600` permissions)
- **`app/`** — Native macOS SwiftUI + AppKit (`NSGlassEffectView` on macOS 26+, `NSVisualEffectView` fallback on macOS 14–15) bridged via C FFI (`core/include/mycast_core.h`).

## Requirements

- macOS 14.0+ (macOS 26+ for native `NSGlassEffectView` Liquid Glass)
- Rust toolchain (`cargo`) & Xcode Command Line Tools (`swift`)
- **Optional (for MyVoice & Media Converter)**:
  ```bash
  brew install whisper-cpp ffmpeg
  ```
  Place a GGML Whisper model (e.g. `ggml-large-v3-turbo.bin`) in `~/Library/Application Support/Mycast/models/`.

## Build & Install

```bash
chmod +x scripts/build.sh
./scripts/build.sh
cp -R build/Mycast.app /Applications/Mycast.app
open /Applications/Mycast.app
```

> **Tip (Persistent macOS Permissions):** Create a self-signed Code Signing certificate named `Mycast Dev` in Keychain Access (`Certificate Assistant → Create a Certificate`). `scripts/build.sh` automatically detects and signs with it so Accessibility, Screen Recording, Calendar, and Microphone permissions persist across rebuilds.

## Default Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘ Space` | Toggle Mycast launcher |
| `⌥ Space` | Clipboard History |
| `⌥ M` | System Monitor |
| `⇧⌘3` / `⇧⌘4` / `⇧⌘5` | Capture Fullscreen / Area / Window |
| `Right ⌘` (tap) | Start / Stop MyVoice offline dictation |
| `⌘ K` | Contextual Actions popover |
| `⌘ ,` | Settings & Hotkeys |
| `→` / `←` | Browse into / out of folders |
| `Tab` | Cycle search modes (All, Files, Clipboard, Snippets, Windows, Quicklinks) |

## License

MIT — see [LICENSE](LICENSE).
