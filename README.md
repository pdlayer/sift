<p align="left">
  <img src="docs/logo.svg" width="210" alt="Sift" />
</p>

A native macOS BitTorrent client: SwiftUI on top of [rqbit](https://github.com/ikatson/rqbit) through UniFFI.

No settings tree. On first launch Sift offers two choices: just download (an auto-profile tuned for this Mac), or a short four-step setup. Everything can be changed later in Settings or reset to the auto-profile there.

## Features

- Add `.torrent` files and magnet links: Spotlight-style quick-add (`⌘N`), open dialog (`⌘O`), drag and drop, clipboard, `magnet:` URLs and file associations.
- **Pre-download file selection** for both `.torrent` files and magnet links, with search, bulk select/invert, native file icons, per-file progress, and **Quick Look** preview.
- **Arc-style Spaces** in the sidebar to group torrents into custom color-coded folders.
- Live list with progress, speeds, uploaded stats & share ratio, ETA, status, search, status filters, sorting, and keyboard shortcuts (`Space`, `Return`, `⌘⌫`, `⌘⇧R`).
- **100% offline peer map** (Natural Earth 110m + bundled IPv4/IPv6 country lookup, zero third-party network requests) with animated data-flow arcs, hover tooltips, live per-peer speeds, and a Trackers tab.
- Pause, resume, pause/resume all, remove, delete with files, copy magnet, show in Finder.
- Menu bar extra with total speed, quick per-torrent actions and launch-at-login.
- Smart auto-profile checking RAM, network type (Wi-Fi / Ethernet / metered) and macOS Application Firewall state, with configurable download folder and Diagnostics hints.
- Completion notifications and 16 UI languages.
- Liquid Glass & layered `Assets.car` app icon on macOS 26 (`Default / Dark / Clear / Tinted`); materials fallback on macOS 14–25.

## Build

Requires Rust (stable) and macOS 14+ (Swift 5.9+). Xcode is not required: the app is compiled with `swiftc` and bundled by `build.sh`.

```sh
./build.sh
```

The script builds the Rust engine, generates Swift bindings with UniFFI, compiles `Sift.app`, ad-hoc signs it and installs to `~/Applications/Sift.app`.

Other modes:

```sh
./build.sh --no-install      # just build into ./build/Sift.app
./build.sh --release         # optimized engine and app
./build.sh --universal       # universal app (Intel + Apple silicon)
```

`--universal` needs both Rust targets: `rustup target add x86_64-apple-darwin aarch64-apple-darwin`. It can be combined with `--release`.

The app icon is generated from `scripts/make-icon.swift` (checked-in `AppIcon.icns` is already bundled).

## Layout

```
engine/     Rust crate: rqbit session + UniFFI exports
app/        SwiftUI sources and Resources (Info.plist, AppIcon.icns, 16 locales)
bindings/   generated UniFFI Swift bindings (gitignored)
scripts/    icon generator
build.sh    engine -> bindings -> Sift.app
```

## Engine API

`Engine(config: EngineConfig) -> Engine`:

- `EngineConfig`: `downloadDir`, `stateDir`, `listenPort?`, `downloadLimitKbps?`, `uploadLimitKbps?`, `disableDht`, `disableTrackers`, `disableLsd`, `enableUpnp`
- `snapshot() -> [TorrentSnapshot]` — polled every 500 ms
- `addMagnet(uri:)`, `addTorrentFile(bytes:)`
- `pause(id:)`, `resume(id:)`, `delete(id:deleteFiles:)`
- `details(id:)`, `setIncludedFiles(id:indices:)`
- `engineVersion()`, `diagnostics() -> EngineDiagnostics`

State lives in `~/Library/Application Support/Sift/state` (fastresume + session persistence + `dht.json`), downloads go to `~/Downloads/Sift`.

## Localization

UI strings live in `app/Resources/<lang>.lproj/Localizable.strings`.
Included: English (base), Russian, Spanish, French, German, Italian, Portuguese (Brazil), Dutch, Polish, Ukrainian, Turkish, Arabic, Hindi, Chinese (Simplified), Japanese, Korean.

## Known gaps

- BEP-52 (BitTorrent v2): rqbit cannot download v2-only torrents yet. Hybrid torrents work via v1. Sift detects v2-only magnets and `.torrent` files and explains this instead of hanging.
- I2P and super-seeding are not supported by rqbit.
- Notarized DMG, Sparkle updates and Homebrew cask are not set up yet.

## License

BSD 3-Clause Clear. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES).
