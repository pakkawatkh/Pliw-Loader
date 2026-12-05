# PliwLoader

Native macOS high-speed download manager and browser media catcher inspired by IDM.

## Features

- **Multi-Segment File Acceleration:** Splits direct HTTP/HTTPS files into 1–16 parallel byte-range connections with per-segment checkpoint persistence (`.pliwpart` + `.pliwmeta.json`) for reliable pause, resume, and error recovery.
- **Universal Video & Music Support:** Powered by bundled `yt-dlp` + `ffmpeg` to download videos (4K / 1080p / 720p) and extract audio (MP3 / M4A) from YouTube, TikTok, Facebook, X, Instagram, SoundCloud, Vimeo, HLS streams, and general websites.
- **Companion Chromium Extension:** Floating IDM-style download button on web videos, network media sniffer, transient cookie handoff for logged-in pages, and optional browser download interception over `127.0.0.1:47821`.
- **IDM-Style Organization:** Auto-sorts downloads into category subfolders (`Video`, `Music`, `Documents`, `Compressed`, `Programs`, `General`) with a confirmation dialog to pick quality, filename, and destination before starting.
- **Native macOS Experience:** Built with SwiftUI, minimizes to Menu Bar to stay ready in the background, supports Launch at Login, bilingual UI (`th` / `en`), and one-click in-app updates.

## Requirements

- macOS 13.0+ (Apple Silicon & Intel)
- Swift 5.9+ (for building from source)

## Build & Test

```bash
swift test
./scripts/build_app.sh
```

## License

MIT License — see [LICENSE](LICENSE).
