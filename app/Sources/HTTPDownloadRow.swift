import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct HTTPDownloadRow: View {
    @ObservedObject private var http = HTTPDownloadManager.shared
    @ObservedObject private var spaceStore = SpaceStore.shared
    let item: HTTPDownloadItem

    @State private var confirmDelete = false
    @State private var hovering = false

    private var progress: Double {
        item.totalBytes > 0 ? min(1, Double(item.progressBytes) / Double(item.totalBytes)) : 0
    }

    private var tint: Color {
        switch item.state {
        case .error: return .red
        case .completed: return .green
        case .paused: return .secondary
        case .downloading: return .accentColor
        }
    }

    private var fileIcon: NSImage {
        let ext = (item.fileName as NSString).pathExtension
        if !ext.isEmpty, let type = UTType(filenameExtension: ext) {
            return NSWorkspace.shared.icon(for: type)
        }
        return NSWorkspace.shared.icon(for: .data)
    }

    private var fileExists: Bool {
        FileManager.default.fileExists(atPath: item.destinationPath)
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: fileIcon)
                .resizable()
                .frame(width: 24, height: 24)
                .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.fileName)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let host = item.sourceURL?.host, !host.isEmpty {
                        Text(host)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    if item.isYouTube && !item.finished {
                        Text("YT")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.red.opacity(0.14), in: Capsule())
                    } else if item.isHLS && !item.finished {
                        Text("HLS")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.purple)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.purple.opacity(0.14), in: Capsule())
                    } else if let segs = item.segments, segs.count > 1, !item.finished {
                        Text("\(segs.count)×")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                    Spacer(minLength: 8)
                    if item.totalBytes > 0 {
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                if item.isHLS, let totalSegs = item.hlsTotalSegments, totalSegs > 0 {
                    let doneSegs = item.hlsDoneSegments ?? 0
                    ProgressView(value: Double(doneSegs), total: Double(totalSegs))
                        .progressViewStyle(.linear)
                        .tint(tint)
                        .controlSize(.small)
                } else if item.totalBytes > 0 {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(tint)
                        .controlSize(.small)
                } else if item.state == .downloading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                }

                HStack(spacing: 10) {
                    if item.state == .paused {
                        Text(L("status.paused"))
                            .foregroundStyle(.secondary)
                    } else if item.finished {
                        Text(L("status.completed"))
                            .foregroundStyle(.green)
                    }
                    if item.totalBytes > 0 {
                        Text("\(formatBytes(item.progressBytes)) / \(formatBytes(item.totalBytes))")
                            .foregroundStyle(.secondary)
                    } else if item.progressBytes > 0 {
                        Text(formatBytes(item.progressBytes))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if item.downloadSpeed > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 9, weight: .bold))
                            Text(formatSpeed(item.downloadSpeed))
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    let eta = formatETA(item.etaSeconds)
                    if !eta.isEmpty {
                        Text(String(format: L("eta.remaining"), eta))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .monospacedDigit()

                if let error = item.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }

            HStack(spacing: 2) {
                if !item.finished {
                    Button {
                        if item.state == .downloading {
                            http.pause(id: item.id)
                        } else {
                            http.resume(id: item.id)
                        }
                    } label: {
                        Image(systemName: item.state == .downloading ? "pause.circle" : "play.circle")
                            .font(.system(size: 16))
                            .symbolRenderingMode(.hierarchical)
                            .frame(width: 26, height: 26)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(item.state == .downloading ? L("action.pause") : L("action.resume"))
                } else if fileExists {
                    Button {
                        QuickLookPreviewController.shared.preview(url: item.destinationURL)
                    } label: {
                        Image(systemName: "eye.circle")
                            .font(.system(size: 16))
                            .symbolRenderingMode(.hierarchical)
                            .frame(width: 26, height: 26)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Quick Look")
                }

                Button {
                    http.openInFinder(id: item.id)
                } label: {
                    Image(systemName: "magnifyingglass.circle")
                        .font(.system(size: 16))
                        .symbolRenderingMode(.hierarchical)
                        .frame(width: 26, height: 26)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L("action.show_in_finder"))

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
        .onTapGesture(count: 2) {
            if item.finished && fileExists {
                QuickLookPreviewController.shared.preview(url: item.destinationURL)
            } else {
                http.openInFinder(id: item.id)
            }
        }
        .contextMenu { menuItems }
        .confirmationDialog(
            L("confirm.delete_file.title"),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(L("confirm.delete.confirm"), role: .destructive) {
                http.remove(id: item.id, deleteFile: true)
            }
            Button(L("confirm.delete.cancel"), role: .cancel) {}
        } message: {
            Text(String(format: L("confirm.delete_file.message"), item.fileName))
        }
    }

    @ViewBuilder
    private var menuItems: some View {
        if !item.finished {
            if item.state == .downloading {
                Button(L("action.pause")) { http.pause(id: item.id) }
            } else {
                Button(L("action.resume")) { http.resume(id: item.id) }
            }
        } else if fileExists {
            Button("Quick Look") {
                QuickLookPreviewController.shared.preview(url: item.destinationURL)
            }
        }
        Button(L("action.show_in_finder")) { http.openInFinder(id: item.id) }
        Button(L("action.copy_url")) { http.copyURL(id: item.id) }
        if !spaceStore.spaces.isEmpty {
            Menu(L("space.move_to")) {
                Button {
                    spaceStore.assign(infoHash: item.id, to: nil)
                } label: {
                    if spaceStore.spaceID(for: item.id) == nil {
                        Label(L("space.none"), systemImage: "checkmark")
                    } else {
                        Text(L("space.none"))
                    }
                }
                Divider()
                ForEach(spaceStore.spaces) { space in
                    Button {
                        spaceStore.assign(infoHash: item.id, to: space.id)
                    } label: {
                        if spaceStore.spaceID(for: item.id) == space.id {
                            Label(space.name, systemImage: "checkmark")
                        } else {
                            Label(space.name, systemImage: space.symbol)
                        }
                    }
                }
            }
        }
        Divider()
        Button(L("action.remove")) { http.remove(id: item.id, deleteFile: false) }
        Button(L("action.delete_file"), role: .destructive) { confirmDelete = true }
    }
}
