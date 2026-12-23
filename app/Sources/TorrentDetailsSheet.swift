import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum DetailsTab: String, CaseIterable, Identifiable {
    case files
    case peers
    case trackers

    var id: String { rawValue }
}

struct TorrentDetailsSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var geoIP = GeoIPService.shared
    let torrent: TorrentSnapshot
    var startOnApply: Bool = false

    @State private var tab: DetailsTab = .files
    @State private var details: TorrentDetails?
    @State private var selected: Set<UInt32> = []
    @State private var fileQuery = ""
    @State private var peers: [TorrentPeer] = []
    @State private var prevDownload: [String: UInt64] = [:]
    @State private var prevUpload: [String: UInt64] = [:]
    @State private var downloadDeltas: [String: UInt64] = [:]
    @State private var uploadDeltas: [String: UInt64] = [:]
    @State private var peerTimer: Timer?

    private var filteredFiles: [TorrentFile] {
        guard let details else { return [] }
        let q = fileQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return details.files }
        return details.files.filter { $0.name.lowercased().contains(q) }
    }

    private var visibleIndices: Set<UInt32> {
        Set(filteredFiles.map(\.index))
    }

    private var selectedBytes: UInt64 {
        guard let details else { return 0 }
        return details.files.reduce(0) { $0 + (selected.contains($1.index) ? $1.length : 0) }
    }

    private var totalBytes: UInt64 {
        details?.files.reduce(0) { $0 + $1.length } ?? 0
    }

    private var livePeerCount: Int {
        peers.filter { $0.state == "live" }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 680, height: 560)
        .onAppear {
            load()
            startPeerPolling()
        }
        .onDisappear {
            peerTimer?.invalidate()
            peerTimer = nil
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(details?.name ?? torrent.name)
                        .font(.headline)
                        .lineLimit(2)
                    if let details {
                        Label {
                            Text(details.outputFolder)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } icon: {
                            Image(systemName: "folder")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    store.openFolder(torrent)
                } label: {
                    Image(systemName: "folder")
                }
                .glassButton()
                .help(L("action.show_in_finder"))
            }

            Picker("", selection: $tab) {
                Text(filesTabTitle).tag(DetailsTab.files)
                Text(peersTabTitle).tag(DetailsTab.peers)
                Text(trackersTabTitle).tag(DetailsTab.trackers)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    private var filesTabTitle: String {
        if let count = details?.files.count {
            return String(format: L("details.files"), count)
        }
        return L("details.title")
    }

    private var peersTabTitle: String {
        livePeerCount > 0 ? String(format: L("details.peers_live"), Int(livePeerCount), Int(peers.count)) : String(format: L("details.peers_count"), Int(peers.count))
    }

    private var trackersTabTitle: String {
        String(format: L("details.trackers_count"), Int(details?.trackers.count ?? 0))
    }

    @ViewBuilder
    private var content: some View {
        if let details {
            switch tab {
            case .files:
                filesTab(details)
            case .peers:
                peersTab
            case .trackers:
                trackersTab(details)
            }
        } else {
            Spacer()
            ProgressView()
                .frame(maxWidth: .infinity)
            Spacer()
        }
    }

    private func filesTab(_ details: TorrentDetails) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField(L("search.placeholder"), text: $fileQuery)
                        .textFieldStyle(.plain)
                        .font(.callout)
                    if !fileQuery.isEmpty {
                        Button {
                            fileQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(maxWidth: 260)

                Spacer()

                Button(L("details.all")) {
                    selected.formUnion(visibleIndices)
                }
                .buttonStyle(.link)

                Text("·").foregroundStyle(.tertiary)

                Button(L("details.none")) {
                    selected.subtract(visibleIndices)
                }
                .buttonStyle(.link)

                Text("·").foregroundStyle(.tertiary)

                Button(L("details.invert")) {
                    for idx in visibleIndices {
                        if selected.contains(idx) {
                            selected.remove(idx)
                        } else {
                            selected.insert(idx)
                        }
                    }
                }
                .buttonStyle(.link)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Divider()

            List(filteredFiles, id: \.index) { file in
                FileRow(
                    file: file,
                    outputFolder: details.outputFolder,
                    isSelected: binding(for: file.index)
                )
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
    }

    private var peersTab: some View {
        VStack(spacing: 10) {
            PeerFlowMapView(
                peers: peers,
                locations: geoIP.locations,
                selfLocation: geoIP.selfLocation,
                downloadDeltas: downloadDeltas,
                uploadDeltas: uploadDeltas
            )
            .frame(height: 195)
            .padding(.horizontal, 16)
            .padding(.top, 12)

            if peers.isEmpty {
                ContentUnavailableView(
                    L("details.no_peers.title"),
                    systemImage: "network.slash",
                    description: Text(L("details.no_peers.desc"))
                )
                .frame(maxHeight: .infinity)
            } else {
                List(peers, id: \.addr) { peer in
                    let geo = geoIP.locations[peer.ip]
                    HStack(spacing: 10) {
                        Text(geo?.flag ?? "🌐")
                            .font(.system(size: 15))
                            .frame(width: 22)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(geo?.shortLabel.isEmpty == false ? geo!.shortLabel : peer.ip)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                if peer.state == "live" {
                                    Circle()
                                        .fill(.green)
                                        .frame(width: 6, height: 6)
                                }
                            }
                            HStack(spacing: 6) {
                                Text(peer.addr)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                if let client = peer.clientName, !client.isEmpty {
                                    Text("· \(client)")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                            }
                        }

                        Spacer(minLength: 8)

                        HStack(spacing: 10) {
                            let dlSpeed = downloadDeltas[peer.addr] ?? 0
                            let ulSpeed = uploadDeltas[peer.addr] ?? 0
                            if dlSpeed > 0 {
                                Label(formatSpeed(dlSpeed), systemImage: "arrow.down")
                                    .foregroundStyle(Color.accentColor)
                            } else if peer.downloadedBytes > 0 {
                                Label(formatBytes(peer.downloadedBytes), systemImage: "arrow.down")
                                    .foregroundStyle(.secondary)
                            }
                            if ulSpeed > 0 {
                                Label(formatSpeed(ulSpeed), systemImage: "arrow.up")
                                    .foregroundStyle(.green)
                            } else if peer.uploadedBytes > 0 {
                                Label(formatBytes(peer.uploadedBytes), systemImage: "arrow.up")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption)
                        .monospacedDigit()
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
    }

    private func trackersTab(_ details: TorrentDetails) -> some View {
        Group {
            if details.trackers.isEmpty {
                ContentUnavailableView(
                    L("details.no_trackers.title"),
                    systemImage: "antenna.radiowaves.left.and.right.slash",
                    description: Text(L("details.no_trackers.desc"))
                )
            } else {
                List(details.trackers, id: \.self) { url in
                    HStack(spacing: 10) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .foregroundStyle(.tint)
                        Text(url)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if tab == .files {
                Text(String(format: L("details.selected"), formatBytes(selectedBytes), formatBytes(totalBytes)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else if tab == .peers {
                HStack(spacing: 12) {
                    Label(L("details.legend.peer_to_you"), systemImage: "arrow.down.left.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    Label(L("details.legend.you_to_peer"), systemImage: "arrow.up.right.circle.fill")
                        .foregroundStyle(.green)
                }
                .font(.caption2)
                .imageScale(.small)
            }
            Spacer()
            if !startOnApply {
                Button {
                    store.recheck(torrent)
                    dismiss()
                } label: {
                    Label(L("action.recheck"), systemImage: "checkmark.shield")
                }
                .glassButton()
                .disabled(torrent.state == .initializing)
            }
            Button(startOnApply ? L("confirm.delete.cancel") : L("details.close")) {
                if startOnApply {
                    // Never delete files on disk when cancelling an add flow.
                    store.remove(torrent, deleteFiles: false)
                }
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .glassButton()
            if tab == .files {
                Button(startOnApply ? L("details.download") : L("details.apply")) {
                    store.setIncludedFiles(torrent, indices: selected.sorted(), resumeAfter: startOnApply)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .glassButton(prominent: true)
                .disabled(details == nil || selected.isEmpty)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
    }

    private func load() {
        store.loadDetails(torrent) { loaded in
            guard let loaded else {
                store.errorMessage = L("details.load_failed")
                dismiss()
                return
            }
            details = loaded
            // Newly added torrents/magnets start with only_files = [] to avoid pre-creating
            // files on disk; pre-check everything in the UI so the user unchecks unwanted files.
            if startOnApply && loaded.files.allSatisfy({ !$0.included }) {
                selected = Set(loaded.files.map(\.index))
            } else {
                selected = Set(loaded.files.filter(\.included).map(\.index))
            }
        }
    }

    private func startPeerPolling() {
        geoIP.resolveSelfIfNeeded()
        pollPeers()
        peerTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            pollPeers()
        }
    }

    private func pollPeers() {
        store.loadPeers(torrent) { fetched in
            var newDlDeltas: [String: UInt64] = [:]
            var newUlDeltas: [String: UInt64] = [:]
            var nextPrevDl: [String: UInt64] = [:]
            var nextPrevUl: [String: UInt64] = [:]

            for peer in fetched {
                let oldDl = prevDownload[peer.addr] ?? peer.downloadedBytes
                let oldUl = prevUpload[peer.addr] ?? peer.uploadedBytes
                if peer.downloadedBytes > oldDl {
                    newDlDeltas[peer.addr] = peer.downloadedBytes - oldDl
                }
                if peer.uploadedBytes > oldUl {
                    newUlDeltas[peer.addr] = peer.uploadedBytes - oldUl
                }
                nextPrevDl[peer.addr] = peer.downloadedBytes
                nextPrevUl[peer.addr] = peer.uploadedBytes
            }

            prevDownload = nextPrevDl
            prevUpload = nextPrevUl
            downloadDeltas = newDlDeltas
            uploadDeltas = newUlDeltas
            peers = fetched
            geoIP.resolve(ips: fetched.map(\.ip))
        }
    }

    private func binding(for index: UInt32) -> Binding<Bool> {
        Binding(
            get: { selected.contains(index) },
            set: { isOn in
                if isOn {
                    selected.insert(index)
                } else {
                    selected.remove(index)
                }
            }
        )
    }
}

private struct FileRow: View {
    let file: TorrentFile
    let outputFolder: String
    @Binding var isSelected: Bool

    private var fileURL: URL {
        URL(fileURLWithPath: outputFolder).appendingPathComponent(file.name)
    }

    private var fileExists: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    private var progress: Double {
        guard file.length > 0 else { return 0 }
        return min(1, Double(file.progressBytes) / Double(file.length))
    }

    private var fileIcon: NSImage {
        let ext = (file.name as NSString).pathExtension
        if !ext.isEmpty, let type = UTType(filenameExtension: ext) {
            return NSWorkspace.shared.icon(for: type)
        }
        return NSWorkspace.shared.icon(for: .data)
    }

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: $isSelected) {
                EmptyView()
            }
            .toggleStyle(.checkbox)
            .labelsHidden()

            Image(nsImage: fileIcon)
                .resizable()
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 3) {
                Text(file.name)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(isSelected ? .primary : .secondary)

                if file.included && file.progressBytes > 0 && file.progressBytes < file.length {
                    ProgressView(value: progress)
                        .controlSize(.mini)
                }
            }

            Spacer(minLength: 8)

            if file.included && file.length > 0 {
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(progress >= 1 ? .green : .secondary)
                    .monospacedDigit()
            }

            Text(formatBytes(file.length))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .trailing)

            if fileExists {
                Button {
                    QuickLookPreviewController.shared.preview(url: fileURL)
                } label: {
                    Image(systemName: "eye")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(L("action.quick_look"))
            }
        }
        .padding(.vertical, 2)
    }
}
