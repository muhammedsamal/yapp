<p align="center">
  <img src="app/Resources/AppIcon.png" width="110" alt="Mycast App Icon" />
</p>

# Mycast

Local-first native macOS launcher & productivity suite — **zero-dependency Rust core** + **SwiftUI / AppKit Liquid Glass UI**. Zero telemetry, zero accounts.

## Features

- **Fuzzy Launcher & Folder Browser**: Sub-millisecond Rust search, frecency ranking, 2-pane folder browsing (`→` / `←`), and `⌘K` contextual actions.
- **Clipboard History (`⌥ Space`)**: Text & image history in local SQLite WAL; skips password managers; `↩` pastes into the active input.
- **Screenshots & Annotation Editor**: `⇧⌘3` / `⇧⌘4` / `⇧⌘5`, Vision OCR, screen recording, and a floating studio editor with auto Copy & Save.
- **MyVoice Dictation (`Right ⌘`)**: Real-time streaming dictation via Google Gemini Live (`gemini-transcribe-live-1`, using your own Keychain API key) with automatic local `whisper.cpp` fallback and local SQLite logging.
- **System Monitor (`⌥ M`) & Calendar**: Live per-core CPU, memory, disk, power, network HUD, and next upcoming Apple Calendar meeting with one-click Join.
- **Window Tiling, Snippets, Calculator, Quicklinks & Media Converter**: Native `AXUIElement` layouts, live text expansion, unit/math calc, and `ffmpeg`/`sips` media conversion.

## Install

### Prebuilt (Apple Silicon)

Download **`Mycast-v0.1.0-arm64.zip`** from [Releases](https://github.com/muhammedsamal/mycast/releases/latest), drag `Mycast.app` to `/Applications/`, then clear Gatekeeper quarantine once (not notarized):

```bash
xattr -cr /Applications/Mycast.app
open /Applications/Mycast.app
```

### Build from Source

Requires macOS 14+ (26+ for Liquid Glass), Rust (`cargo`), and Xcode CLT (`swift`). Optional: `brew install whisper-cpp ffmpeg`.

```bash
./scripts/build.sh
cp -R build/Mycast.app /Applications/Mycast.app
open /Applications/Mycast.app
```

## Privacy

Zero telemetry or analytics. All data (clipboard, snippets, quicklinks, frecency, dictation log) stays in `0600` local SQLite files under `~/Library/Application Support/Mycast/`.

- **Accessibility** — window tiling, snippet expansion, and `⌘V` auto-paste (local only).
- **Screen Recording** — screenshots, OCR, and recordings (local clipboard + `~/Documents/Screenshots`).
- **Calendar** — read-only upcoming meeting banner in memory via `EventKit`.
- **Microphone** — active only while recording with `Right ⌘`; stays 100% local on Whisper, or streams directly to Google's `gemini-transcribe-live-1` only if you add your own API key in Keychain.

## Shortcuts

`⌘ Space` Launcher · `⌥ Space` Clipboard · `⌥ M` System Monitor · `⇧⌘3`/`4`/`5` Screenshots · `Right ⌘` MyVoice · `⌘ K` Actions · `⌘ ,` Settings · `Tab` Switch Mode

## License

MIT — see [LICENSE](LICENSE).
