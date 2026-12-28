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
- **MyVoice Real-Time Dictation (`Right ⌘`)**: Streams live multi-line text in a floating Liquid Glass card, copies, and auto-pastes into the active input. Supports Google Gemini Live (`gemini-transcribe-live-1`, `SMART` mode + 1,000-term custom vocabulary via your own Keychain-stored API key) with automatic offline fallback to local Metal-accelerated `whisper.cpp`, plus local SQLite interaction logging with JSONL export.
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

## Install

### Option 1: Download Prebuilt App (Apple Silicon)

1. Download **`Mycast-v0.1.0-arm64.zip`** from the [Releases](https://github.com/muhammedsamal/mycast/releases/latest) page.
2. Unzip and drag `Mycast.app` into `/Applications/`.
3. Because this release is not notarized with a paid Apple Developer account, clear macOS Gatekeeper quarantine once before opening:
   ```bash
   xattr -cr /Applications/Mycast.app
   open /Applications/Mycast.app
   ```

### Option 2: Build from Source

**Requirements:**
- macOS 14.0+ (macOS 26+ for native `NSGlassEffectView` Liquid Glass)
- Rust toolchain (`cargo`) & Xcode Command Line Tools (`swift`)
- Optional (for local Whisper backup & Media Converter):
  ```bash
  brew install whisper-cpp ffmpeg
  ```
  Place a GGML Whisper model (e.g. `ggml-large-v3-turbo.bin`) in `~/Library/Application Support/Mycast/models/`.

```bash
chmod +x scripts/build.sh
./scripts/build.sh
cp -R build/Mycast.app /Applications/Mycast.app
open /Applications/Mycast.app
```

> **Tip (Persistent macOS Permissions):** Create a self-signed Code Signing certificate named `Mycast Dev` in Keychain Access (`Certificate Assistant → Create a Certificate`). `scripts/build.sh` automatically detects and signs with it so Accessibility, Screen Recording, Calendar, and Microphone permissions persist across rebuilds.

## Privacy & Permissions

Mycast collects **zero telemetry, zero analytics, and requires no account**. All indexed data, clipboard history, snippets, quicklinks, frecency stats, and MyVoice dictation logs are stored locally in `0600` SQLite WAL databases under `~/Library/Application Support/Mycast/`.

| Permission | What Mycast Reads / Does | Where It Goes |
| --- | --- | --- |
| **Accessibility** | Window bounds (`AXUIElement`) for window tiling, global snippet expansion (`CGEvent`), and `⌘V` auto-paste for clipboard/dictation. | Stays 100% local in memory / local SQLite (`mycast.db`). |
| **Screen Recording** | Captures fullscreen, area, or window pixels when you trigger `⇧⌘3` / `⇧⌘4` / `⇧⌘5`, Vision OCR, or screen recording. | Stays 100% local (clipboard + `~/Documents/Screenshots`). |
| **Calendar** | Reads upcoming events within your configured lookahead window via Apple `EventKit` to show the next meeting banner & Join link. | Read-only in memory; never written to disk or sent anywhere. |
| **Microphone** | Captures 16 kHz audio only while MyVoice (`Right ⌘`) is actively recording. | Stays 100% local with Local Whisper; if you optionally add your own Gemini API key (stored in macOS Keychain), live audio streams directly to Google's `gemini-transcribe-live-1` WebSocket and nowhere else. |
| **Clipboard** | Polls `NSPasteboard` for history; automatically skips password managers (`org.nspasteboard.ConcealedType` / `TransientType`). | Local SQLite (`mycast.db`) and `clipboard_images/`. |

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
