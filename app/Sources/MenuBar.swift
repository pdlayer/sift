import AppKit
import SwiftUI

struct MenuBarLabel: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.openWindow) private var openWindow

    private var downloadSpeed: UInt64 {
        store.torrents.reduce(0) { $0 + $1.downloadSpeed }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: downloadSpeed > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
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
