import AppKit
import SwiftUI

struct TorrentRow: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var spaceStore = SpaceStore.shared
    let torrent: TorrentSnapshot
    let onDetails: () -> Void
    @State private var confirmDelete = false
    @State private var hovering = false

    private var progress: Double {
        torrent.totalBytes > 0 ? Double(torrent.progressBytes) / Double(torrent.totalBytes) : 0
    }

    private var tint: Color {
        if torrent.error != nil { return .red }
        if torrent.finished { return .green }
        switch torrent.state {
        case .paused: return .secondary
        case .initializing: return .orange
        default: return .accentColor
        }
    }

    private var stateSymbol: String {
        if torrent.error != nil { return "exclamationmark.triangle.fill" }
        if torrent.finished { return "checkmark.circle.fill" }
        switch torrent.state {
        case .paused: return "pause.circle.fill"
        case .initializing: return "clock.fill"
        default: return "arrow.down.circle.fill"
        }
    }

    private var statusLabel: String? {
        if torrent.error != nil { return nil }
        if torrent.finished { return L("status.completed") }
        switch torrent.state {
        case .paused: return L("status.paused")
        case .initializing: return L("status.initializing")
        default: return nil
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: stateSymbol)
                .font(.system(size: 20, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(torrent.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(tint)
                    .controlSize(.small)

                HStack(spacing: 10) {
                    if let statusLabel {
                        Text(statusLabel)
                            .foregroundStyle(tint)
                    }
                    Text("\(formatBytes(torrent.progressBytes)) / \(formatBytes(torrent.totalBytes))")
                        .foregroundStyle(.secondary)
                    if torrent.uploadedBytes > 0 {
                        let ratio = torrent.totalBytes > 0
                            ? Double(torrent.uploadedBytes) / Double(torrent.totalBytes)
                            : 0
                        Text(String(format: "↑ %@ · %.2f", formatBytes(torrent.uploadedBytes), ratio))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if torrent.downloadSpeed > 0 {
                        speed("arrow.down", torrent.downloadSpeed, .accentColor)
                    }
                    if torrent.uploadSpeed > 0 {
                        speed("arrow.up", torrent.uploadSpeed, .secondary)
                    }
                    let eta = formatETA(torrent.etaSeconds)
                    if !eta.isEmpty {
                        Text(String(format: L("eta.remaining"), eta))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .monospacedDigit()

                if let error = torrent.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }

            HStack(spacing: 2) {
                if !torrent.finished {
                    Button {
                        if torrent.state == .paused {
                            store.resume(torrent)
                        } else {
                            store.pause(torrent)
                        }
                    } label: {
                        Image(systemName: torrent.state == .paused ? "play.circle" : "pause.circle")
                            .font(.system(size: 16))
                            .symbolRenderingMode(.hierarchical)
                            .frame(width: 26, height: 26)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(torrent.state == .paused ? L("action.resume") : L("action.pause"))
                    .accessibilityLabel(torrent.state == .paused ? L("action.resume") : L("action.pause"))
                }

                Button {
                    store.openFolder(torrent)
                } label: {
                    Image(systemName: "magnifyingglass.circle")
                        .font(.system(size: 16))
                        .symbolRenderingMode(.hierarchical)
                        .frame(width: 26, height: 26)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L("action.show_in_finder"))
                .accessibilityLabel(L("action.show_in_finder"))

                menuButton
            }
            .foregroundStyle(hovering ? .primary : .secondary)
            .opacity(hovering ? 1.0 : 0.72)
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { onDetails() }
        .contextMenu { menuItems }
        .confirmationDialog(
            L("confirm.delete.title"),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(L("confirm.delete.confirm"), role: .destructive) {
                store.remove(torrent, deleteFiles: true)
            }
            Button(L("confirm.delete.cancel"), role: .cancel) {}
        } message: {
            Text(String(format: L("confirm.delete.message"), torrent.outputFolder))
        }
    }

    private func speed(_ systemName: String, _ value: UInt64, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemName)
                .font(.system(size: 9, weight: .bold))
            Text(formatSpeed(value))
        }
        .foregroundStyle(color)
    }

    private var menuButton: some View {
        Menu {
            menuItems
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 16))
                .symbolRenderingMode(.hierarchical)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L("action.details"))
    }

    @ViewBuilder
    private var menuItems: some View {
        if torrent.state == .paused {
            Button(L("action.resume")) { store.resume(torrent) }
        } else {
            Button(L("action.pause")) { store.pause(torrent) }
        }
        Button(L("action.details")) { onDetails() }
        Button(L("action.recheck")) { store.recheck(torrent) }
            .disabled(torrent.state == .initializing)
        Button(L("action.show_in_finder")) { store.openFolder(torrent) }
        Button(L("action.copy_magnet")) { store.copyMagnet(torrent) }
        if !spaceStore.spaces.isEmpty {
            Menu(L("space.move_to")) {
                Button {
                    spaceStore.assign(infoHash: torrent.infoHash, to: nil)
                } label: {
                    if spaceStore.spaceID(for: torrent.infoHash) == nil {
                        Label(L("space.none"), systemImage: "checkmark")
                    } else {
                        Text(L("space.none"))
                    }
                }
                Divider()
                ForEach(spaceStore.spaces) { space in
                    Button {
                        spaceStore.assign(infoHash: torrent.infoHash, to: space.id)
                    } label: {
                        if spaceStore.spaceID(for: torrent.infoHash) == space.id {
                            Label(space.name, systemImage: "checkmark")
                        } else {
                            Label(space.name, systemImage: space.symbol)
                        }
                    }
                }
            }
        }
        Divider()
        Button(L("action.remove")) { store.remove(torrent, deleteFiles: false) }
        Button(L("action.delete"), role: .destructive) { confirmDelete = true }
    }
}
