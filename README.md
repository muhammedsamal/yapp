<p align="center">
  <img src="app/Resources/AppIcon.png" width="110" alt="Yapp App Icon" />
</p>

# Yapp

Local-first native macOS launcher & productivity suite — **self-contained Rust core** + **SwiftUI / AppKit Liquid Glass UI**. Zero telemetry, zero accounts.

## Features

- **Fuzzy Launcher & Folder Browser**: Sub-millisecond Rust search, frecency ranking, 2-pane folder browsing (`→` / `←`), and `⌘K` contextual actions.
- **Clipboard History (`⌥ Space`)**: Text & image history in local SQLite WAL; skips password managers; `↩` pastes into the active input.
- **Screenshots & Annotation Editor**: `⇧⌘3` / `⇧⌘4` / `⇧⌘5`, Vision OCR, screen recording, and a floating studio editor with auto Copy & Save.
- **MyVoice Dictation (`Right ⌘`)**: Real-time dictation with your choice of default engine in Settings: offline TinyASR (default, ~34 MB model download), offline `whisper.cpp`, or Google Gemini Live (`gemini-transcribe-live-1`, your own Keychain API key). Local SQLite logging.
- **System Monitor (`⌥ M`) & Calendar**: Live per-core CPU, memory, disk, power, network HUD, and next upcoming Apple Calendar meeting with one-click Join.
- **Window Tiling, Snippets, Calculator, Quicklinks & Media Converter**: Native `AXUIElement` layouts, live text expansion, unit/math calc, and `ffmpeg`/`sips` media conversion.

## Install

### Quick Install (Apple Silicon)

```bash
curl -fsSL https://raw.githubusercontent.com/muhammedsamal/yapp/main/scripts/install.sh | bash
```

Or download **`Yapp-v0.2.0-arm64.zip`** manually from [Releases](https://github.com/muhammedsamal/yapp/releases/latest), drag `Yapp.app` to `/Applications/`, and run `xattr -cr /Applications/Yapp.app` once (unsigned/not notarized).

### Build from Source

Requires macOS 14+ (26+ for Liquid Glass), Rust 1.85+ (`cargo`), and Xcode CLT (`swift`). Optional: `brew install whisper-cpp ffmpeg`.

```bash
./scripts/build.sh
cp -R build/Yapp.app /Applications/Yapp.app
open /Applications/Yapp.app
```

## Privacy

Zero telemetry or analytics. All data (clipboard, snippets, quicklinks, frecency, dictation log) stays in `0600` local SQLite files under `~/Library/Application Support/Yapp/`.

- **Accessibility** — window tiling, snippet expansion, and `⌘V` auto-paste (local only).
- **Screen Recording** — screenshots, OCR, and recordings (local clipboard + `~/Documents/Screenshots`).
- **Calendar** — read-only upcoming meeting banner in memory via `EventKit`.
- **Microphone** — active only while recording with `Right ⌘`; stays 100% local on TinyASR and Whisper. Audio streams to Google only if you select Gemini and add your own API key.

## Shortcuts

`⌘ Space` Launcher · `⌥ Space` Clipboard · `⌥ M` System Monitor · `⇧⌘3`/`4`/`5` Screenshots · `Right ⌘` MyVoice · `⌘ K` Actions · `⌘ ,` Settings · `Tab` Switch Mode

## License

MIT — see [LICENSE](LICENSE). Bundled [tinyasr](https://github.com/dkaraush/tinyasr) engine and [TelegramMessenger/TinyASR](https://huggingface.co/TelegramMessenger/TinyASR) models are Apache 2.0.
