# Mycast

Ultra-fast native macOS launcher powered by a **zero-dependency Rust core** and a **SwiftUI + AppKit UI**.

## Architecture
- **`core/` (Rust static library `libmycast_core.a`)**:
  - Smith-Waterman-style fuzzy matcher with word/camelCase boundary scoring & match indices
  - Parallel background file & macOS `.app` indexer
  - Recursive-descent calculator (`+ - * / ^ %`, percentages, hex/bin, unit conversions)
  - Zero-dependency RAII wrapper over macOS system `libsqlite3` (WAL mode) for clipboard history, snippets, quicklinks, and frecency
- **`app/` (SwiftUI + AppKit)**:
  - Non-activating floating vibrancy `NSPanel` (`⌥ Space` global hotkey + menu bar icon)
  - `AXUIElement` window manager (halves, quarters, thirds, maximize, center, next display, restore)
  - Privacy-aware clipboard monitor (ignores password managers)
  - Live `CGEvent` snippet text expander (`{date}`, `{time}`, `{datetime}`, `{clipboard}`)

## Build & Run
```bash
chmod +x scripts/build.sh
./scripts/build.sh
open build/Mycast.app
```

## Shortcuts
- `⌥ Space` — Toggle launcher
- `f <query>` / `cb <query>` / `sn <query>` / `w <query>` — Jump straight to Files, Clipboard, Snippets, or Windows
- `g <query>` / `gh <query>` / `yt <query>` / `rs <query>` — Quicklinks
- `Tab` — Cycle modes · `↑`/`↓` — Move · `↩` — Execute · `⌘↩` — Reveal in Finder · `⌘C` — Copy · `⌘P` — Pin clipboard item · `⌘,` — Manage Snippets/Links
