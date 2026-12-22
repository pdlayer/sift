import AppKit
import SwiftUI

struct MenuBarLabel: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.openWindow) private var openWindow

    private var downloadSpeed: UInt64 {
        store.torrents.reduce(0) { $0 + $1.downloadSpeed }
    }

    private static let idleIcon = makeMenuBarIcon(active: false)
    private static let activeIcon = makeMenuBarIcon(active: true)

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: downloadSpeed > 0 ? Self.activeIcon : Self.idleIcon)
            if downloadSpeed > 0 {
                Text(formatSpeed(downloadSpeed))
                    .monospacedDigit()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .siftShowMain)) { _ in
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main")
        }
    }

    // Matches the 3x3 S-mark in app/Resources/icon-source/foreground.svg.
    private static func makeMenuBarIcon(active: Bool) -> NSImage {
        let size: CGFloat = 16
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            let cell: CGFloat = 3.6
            let gap: CGFloat = 1.1
            let grid = cell * 3 + gap * 2
            let origin = (size - grid) / 2
            let radius: CGFloat = 0.85

            let midAlpha: CGFloat = active ? 0.72 : 0.48
            let dimAlpha: CGFloat = active ? 0.30 : 0.18
            let alphas: [CGFloat] = [
                midAlpha, 1.0,      1.0,
                dimAlpha, 1.0,      dimAlpha,
                1.0,      1.0,      midAlpha,
            ]

            for row in 0..<3 {
                for col in 0..<3 {
                    let rect = NSRect(
                        x: origin + CGFloat(col) * (cell + gap),
                        y: origin + CGFloat(row) * (cell + gap),
                        width: cell,
                        height: cell
                    )
                    NSColor.black.withAlphaComponent(alphas[row * 3 + col]).setFill()
                    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct MenuBarMenu: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if store.torrents.isEmpty {
            Text(L("menu.no_torrents"))
        } else {
            let down = store.torrents.reduce(UInt64(0)) { $0 + $1.downloadSpeed }
            let up = store.torrents.reduce(UInt64(0)) { $0 + $1.uploadSpeed }
            Text(String(format: L("menu.speeds"), formatSpeed(down), formatSpeed(up)))
            Divider()
            ForEach(store.torrents.prefix(8), id: \.infoHash) { torrent in
                Menu("\(torrent.name) — \(percent(torrent))%") {
                    if torrent.state == .paused {
                        Button(L("action.resume")) { store.resume(torrent) }
                    } else {
                        Button(L("action.pause")) { store.pause(torrent) }
                    }
                    Button(L("action.details")) { store.showDetails(torrent) }
                    Button(L("action.show_in_finder")) { store.openFolder(torrent) }
                    Button(L("action.copy_magnet")) { store.copyMagnet(torrent) }
                }
            }
            if store.torrents.count > 8 {
                Text(String(format: L("menu.more"), store.torrents.count - 8))
            }
        }
        Divider()
        Toggle(L("menu.launch_at_login"), isOn: Binding(
            get: { store.launchesAtLogin },
            set: { store.setLaunchAtLogin($0) }
        ))
        Divider()
        Button(L("menu.settings")) {
            NSApp.activate()
            openSettings()
        }
        .keyboardShortcut(",", modifiers: .command)
        Divider()
        Button(L("menu.open")) {
            NSApp.activate()
            openWindow(id: "main")
        }
        Button(L("menu.quit")) {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private func percent(_ torrent: TorrentSnapshot) -> Int {
        guard torrent.totalBytes > 0 else { return 0 }
        return Int((Double(torrent.progressBytes) / Double(torrent.totalBytes) * 100).rounded())
    }
}
