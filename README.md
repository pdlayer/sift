<p align="left">
  <img src="docs/logo.svg" width="210" alt="Sift" />
</p>

A calm, native macOS download manager for files, videos, and torrents. Built with SwiftUI and [rqbit](https://github.com/ikatson/rqbit) — no Electron, no `yt-dlp`, no clutter.

On first launch, Sift tunes itself for your Mac automatically. No walls of settings.

## What it does

- **Files & streams** — multi-connection HTTP/HTTPS downloads with resume, plus HLS (`.m3u8`) streams.
- **Video links** — paste a link from YouTube, Vimeo, Rutube, Dailymotion, Streamable, Coub, Reddit, or X to download directly (with optional YouTube sign-in stored in macOS Keychain).
- **Torrents** — `.torrent` files and magnet links with file selection *before* downloading, Quick Look preview, share ratios, and an offline peer map (no third-party lookup requests).
- **Organized** — group downloads into Arc-style Spaces, filter by status, search, and control everything from the menu bar or keyboard (`⌘N`, `⌘O`, `Space`, `Return`, `⌘⌫`).
- **At home on macOS** — Liquid Glass on macOS 26 (with clean fallback on macOS 14–25), adaptive app icon, completion notifications, and 16 languages.

## Install

Requires macOS 14+ and Rust (Xcode is not needed):

```sh
git clone https://github.com/pdlayer/sift.git
cd sift
./build.sh
```

This installs `Sift.app` into `~/Applications/Sift.app`.

Optional flags: `./build.sh --release`, `./build.sh --universal`, `./build.sh --no-install`.

### First launch (unsigned app)

If macOS blocks Sift on first launch:

- **macOS 15+ (Sequoia / Tahoe):** try to open Sift, click **Done** on the warning, then open **System Settings → Privacy & Security**, scroll to **Security**, click **Open Anyway**, enter your password, and click **Open**.
- **Terminal (all macOS versions):**

```sh
xattr -dr com.apple.quarantine ~/Applications/Sift.app
```

## Limitations

- BitTorrent v2-only torrents are not supported yet (v1 and hybrid work).
- Some long or protected YouTube videos may fail with HTTP 403 due to YouTube stream restrictions.
- Support for additional video platforms (TikTok, Instagram, VK Video, Twitch, etc.) is planned.
- Signed DMG downloads and auto-updates are not set up yet.

## License

Sift is licensed under **BSD 3-Clause Clear** — see [LICENSE](LICENSE).

Third-party components and full license texts are available in [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES) and inside the app under **Settings → Licenses**. Bundled GeoIP tables include GeoLite2 data created by MaxMind (`https://www.maxmind.com`) via `Loyalsoldier/geoip` and are licensed separately under **CC BY-SA 4.0**.
