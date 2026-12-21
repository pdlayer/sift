import AppKit
import SwiftUI
import UniformTypeIdentifiers

let torrentType = UTType(filenameExtension: "torrent") ?? .data

enum TorrentFilter: String, CaseIterable, Identifiable {
    case all
    case active
    case completed
    case paused

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return L("filter.all")
        case .active: return L("filter.active")
        case .completed: return L("filter.completed")
        case .paused: return L("filter.paused")
        }
    }

    var icon: String {
        switch self {
        case .all: return "tray.full"
        case .active: return "arrow.down.circle"
        case .completed: return "checkmark.circle"
        case .paused: return "pause.circle"
        }
    }

    func matches(_ torrent: TorrentSnapshot) -> Bool {
        switch self {
        case .all: return true
        case .active: return !torrent.finished && torrent.state != .paused
        case .completed: return torrent.finished
        case .paused: return torrent.state == .paused
        }
    }
}

enum TorrentSort: String, CaseIterable, Identifiable {
    case name
    case progress
    case size
    case speed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: return L("sort.name")
        case .progress: return L("sort.progress")
        case .size: return L("sort.size")
        case .speed: return L("sort.speed")
        }
    }

    var icon: String {
        switch self {
        case .name: return "textformat"
        case .progress: return "chart.bar"
        case .size: return "externaldrive"
        case .speed: return "speedometer"
        }
    }

    var defaultAscending: Bool { self == .name }

    private func progress(_ torrent: TorrentSnapshot) -> Double {
        torrent.totalBytes > 0 ? Double(torrent.progressBytes) / Double(torrent.totalBytes) : 0
    }

    func precedes(_ a: TorrentSnapshot, _ b: TorrentSnapshot, ascending: Bool) -> Bool {
        let cmp: ComparisonResult
        switch self {
        case .name:
            cmp = a.name.localizedCaseInsensitiveCompare(b.name)
        case .progress:
            let x = progress(a), y = progress(b)
            cmp = x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
        case .size:
            cmp = a.totalBytes == b.totalBytes ? .orderedSame : (a.totalBytes < b.totalBytes ? .orderedAscending : .orderedDescending)
        case .speed:
            cmp = a.downloadSpeed == b.downloadSpeed ? .orderedSame : (a.downloadSpeed < b.downloadSpeed ? .orderedAscending : .orderedDescending)
        }
        if cmp == .orderedSame {
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        return ascending ? cmp == .orderedAscending : cmp == .orderedDescending
    }
}

struct ContentView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var spaceStore = SpaceStore.shared
    @ObservedObject private var http = HTTPDownloadManager.shared
    @State private var showSpotlightAdd = false
    @State private var showOpenPanel = false
    @State private var showNewSpace = false
    @State private var editingSpace: TorrentSpace?
    @State private var isDropTargeted = false
    @State private var showOnboarding = false
    @State private var query = ""
    @State private var filter: TorrentFilter = .all
    @State private var selectedSpaceID: UUID?
    @State private var sort: TorrentSort = .name
    @State private var ascending = true
    @State private var selectedID: String?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    private var activeSpace: TorrentSpace? {
        guard let selectedSpaceID else { return nil }
        return spaceStore.spaces.first { $0.id == selectedSpaceID }
    }

    private var filteredTorrents: [TorrentSnapshot] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matched = store.torrents.filter { torrent in
            if let activeSpace {
                guard spaceStore.spaceID(for: torrent.infoHash) == activeSpace.id else { return false }
            } else {
                guard filter.matches(torrent) else { return false }
            }
            guard !needle.isEmpty else { return true }
            return torrent.name.lowercased().contains(needle)
                || torrent.infoHash.lowercased().contains(needle)
        }
        return matched.sorted { sort.precedes($0, $1, ascending: ascending) }
    }

    private func httpMatchesFilter(_ item: HTTPDownloadItem) -> Bool {
        if let activeSpace {
            return spaceStore.spaceID(for: item.id) == activeSpace.id
        }
        switch filter {
        case .all: return true
        case .active: return item.state == .downloading
        case .completed: return item.finished
        case .paused: return item.state == .paused
        }
    }

    private var filteredHTTP: [HTTPDownloadItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return http.items.filter { item in
            guard httpMatchesFilter(item) else { return false }
            guard !needle.isEmpty else { return true }
            return item.fileName.lowercased().contains(needle)
                || item.urlString.lowercased().contains(needle)
        }
    }

    private var hasAnyDownloads: Bool {
        !store.torrents.isEmpty || !store.pending.isEmpty || !http.items.isEmpty
    }

    private var totalDownloadSpeed: UInt64 {
        store.torrents.reduce(0) { $0 + $1.downloadSpeed }
            + http.items.reduce(0) { $0 + $1.downloadSpeed }
    }

    private var totalUploadSpeed: UInt64 {
        store.torrents.reduce(0) { $0 + $1.uploadSpeed }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 250)
        } detail: {
            detailContent
                .navigationTitle(activeSpace?.name ?? filter.title)
                .navigationSubtitle(subtitleText)
                .searchable(text: $query, prompt: L("search.placeholder"))
                .toolbar {
                    toolbarContent
                }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 740, minHeight: 480)
        .overlay {
            ZStack {
                if isDropTargeted {
                    dropOverlay
                }
                if showSpotlightAdd {
                    SpotlightQuickAdd(isPresented: $showSpotlightAdd) {
                        showOpenPanel = true
                    }
                    .environmentObject(store)
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: showSpotlightAdd)
            .animation(.snappy(duration: 0.2), value: isDropTargeted)
        }
        .overlay(alignment: .bottom) {
            errorBanner
                .animation(.snappy(duration: 0.2), value: store.errorMessage)
        }
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $isDropTargeted, perform: handleDrop)
        .onReceive(NotificationCenter.default.publisher(for: .siftAddMagnet)) { _ in
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                showSpotlightAdd = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .siftOpenFile)) { _ in
            showOpenPanel = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .siftPauseAll)) { _ in
            store.torrents.filter { !$0.finished && $0.state != .paused }.forEach { store.pause($0) }
            http.items.filter { $0.state == .downloading }.forEach { http.pause(id: $0.id) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .siftResumeAll)) { _ in
            store.torrents.filter { $0.state == .paused }.forEach { store.resume($0) }
            http.items.filter { $0.state == .paused || $0.state == .error }.forEach { http.resume(id: $0.id) }
        }
        .sheet(isPresented: $showNewSpace) {
            NewSpaceSheet()
        }
        .sheet(item: $editingSpace) { space in
            NewSpaceSheet(editing: space)
        }
        .sheet(item: $store.detailsTarget) { target in
            TorrentDetailsSheet(torrent: target.torrent, startOnApply: target.startOnApply)
                .environmentObject(store)
        }
        .sheet(isPresented: $showOnboarding) {
            OnboardingView()
                .environmentObject(store)
                .environmentObject(settings)
                .interactiveDismissDisabled()
        }
        .onAppear {
            if !settings.onboardingDone {
                showOnboarding = true
            }
        }
        .fileImporter(
            isPresented: $showOpenPanel,
            allowedContentTypes: [torrentType],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                urls.forEach { store.addTorrentFile(at: $0) }
            case .failure(let error):
                store.errorMessage = describeError(error)
            }
        }
    }

    private var subtitleText: String {
        let count = filteredTorrents.count + filteredHTTP.count
        return count > 0 ? "\(count)" : ""
    }

    private enum SidebarSelection: Hashable {
        case filter(TorrentFilter)
        case space(UUID)
    }

    private var sidebarSelection: Binding<SidebarSelection?> {
        Binding(
            get: {
                if let selectedSpaceID, spaceStore.spaces.contains(where: { $0.id == selectedSpaceID }) {
                    return .space(selectedSpaceID)
                }
                return .filter(filter)
            },
            set: { newValue in
                switch newValue {
                case .filter(let f):
                    selectedSpaceID = nil
                    filter = f
                case .space(let id):
                    selectedSpaceID = id
                case nil:
                    break
                }
            }
        )
    }

    private var sidebar: some View {
        List(selection: sidebarSelection) {
            Section {
                ForEach(TorrentFilter.allCases) { item in
                    let tCount = store.torrents.filter { item.matches($0) }.count
                    let hCount = http.items.filter { h in
                        switch item {
                        case .all: return true
                        case .active: return h.state == .downloading
                        case .completed: return h.finished
                        case .paused: return h.state == .paused
                        }
                    }.count
                    let count = tCount + hCount
                    Label(item.title, systemImage: item.icon)
                        .badge(count > 0 ? count : 0)
                        .tag(SidebarSelection.filter(item))
                }
            }

            Section {
                ForEach(spaceStore.spaces) { space in
                    let count = spaceStore.count(in: space, torrents: store.torrents)
                        + http.items.filter { spaceStore.spaceID(for: $0.id) == space.id }.count
                    Label {
                        Text(space.name)
                    } icon: {
                        Image(systemName: space.symbol)
                            .foregroundStyle(space.color)
                    }
                    .badge(count > 0 ? count : 0)
                    .tag(SidebarSelection.space(space.id))
                    .contextMenu {
                        Button(L("space.edit.action")) {
                            editingSpace = space
                        }
                        Divider()
                        Button(L("space.delete"), role: .destructive) {
                            if selectedSpaceID == space.id {
                                selectedSpaceID = nil
                            }
                            spaceStore.delete(space)
                        }
                    }
                }
            } header: {
                HStack(spacing: 4) {
                    Text(L("space.section"))
                    Spacer()
                    Button {
                        showNewSpace = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(L("space.new.title"))
                    .accessibilityLabel(L("space.new.title"))
                }
                .padding(.trailing, 10)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 12) {
                speedLabel("arrow.down", totalDownloadSpeed, .accentColor)
                Spacer(minLength: 4)
                speedLabel("arrow.up", totalUploadSpeed, .secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
        }
    }

    private func speedLabel(_ systemName: String, _ bytesPerSecond: UInt64, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemName)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(color)
            Text(formatSpeed(bytesPerSecond))
                .foregroundStyle(.secondary)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if #available(macOS 26.0, *) {
            DefaultToolbarItem(kind: .search, placement: .automatic)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                ForEach(TorrentSort.allCases) { option in
                    Button {
                        if sort == option {
                            ascending.toggle()
                        } else {
                            sort = option
                            ascending = option.defaultAscending
                        }
                    } label: {
                        if sort == option {
                            Label(
                                option.title,
                                systemImage: ascending ? "arrow.up" : "arrow.down"
                            )
                        } else {
                            Text(option.title)
                        }
                    }
                }
            } label: {
                Label(L("sort.label"), systemImage: "arrow.up.arrow.down")
            }
            .help(L("sort.label"))

            Button {
                showOpenPanel = true
            } label: {
                Label(L("header.open_file"), systemImage: "folder")
            }
            .help(L("header.open_file"))

            Button {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                    showSpotlightAdd = true
                }
            } label: {
                Label(L("header.add_magnet"), systemImage: "plus")
            }
            .help(L("header.add_magnet"))
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        if !hasAnyDownloads {
            emptyState
        } else if filteredTorrents.isEmpty && filteredHTTP.isEmpty && store.pending.isEmpty {
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView {
                    Label(L("search.empty.title"), systemImage: "magnifyingglass")
                } description: {
                    Text(L("search.empty.subtitle"))
                }
            } else {
                ContentUnavailableView {
                    Label(emptyFilterTitle, systemImage: filter.icon)
                        .symbolRenderingMode(.hierarchical)
                }
            }
        } else {
            torrentList
        }
    }

    private var emptyFilterTitle: String {
        if activeSpace != nil {
            return L("space.empty")
        }
        switch filter {
        case .all: return L("empty.title")
        case .active: return L("filter.empty.active")
        case .completed: return L("filter.empty.completed")
        case .paused: return L("filter.empty.paused")
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(L("empty.title"), systemImage: "arrow.down.circle")
                .symbolRenderingMode(.hierarchical)
        } description: {
            Text(L("empty.subtitle"))
        } actions: {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                        showSpotlightAdd = true
                    }
                } label: {
                    Label(L("magnet.add"), systemImage: "plus")
                }
                .glassButton(prominent: true)

                Button {
                    showOpenPanel = true
                } label: {
                    Label(L("empty.open"), systemImage: "folder")
                }
                .glassButton()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private enum UnifiedDownloadRow: Identifiable {
        case pending(PendingAdd)
        case http(HTTPDownloadItem)
        case torrent(TorrentSnapshot)

        var id: String {
            switch self {
            case .pending(let p): return "pending-\(p.id.uuidString)"
            case .http(let h): return h.id
            case .torrent(let t): return t.infoHash
            }
        }
    }

    private var unifiedRows: [UnifiedDownloadRow] {
        var rows: [UnifiedDownloadRow] = []
        rows.append(contentsOf: store.pending.map { .pending($0) })
        rows.append(contentsOf: filteredHTTP.map { .http($0) })
        rows.append(contentsOf: filteredTorrents.map { .torrent($0) })
        return rows
    }

    private var torrentList: some View {
        List(unifiedRows, selection: $selectedID) { row in
            switch row {
            case .pending(let item):
                PendingRow(item: item)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .listRowSeparator(.visible)
            case .http(let item):
                HTTPDownloadRow(item: item)
                    .tag(item.id)
                    .listRowSeparator(.visible)
            case .torrent(let torrent):
                TorrentRow(torrent: torrent) {
                    store.showDetails(torrent)
                }
                .tag(torrent.infoHash)
                .listRowSeparator(.visible)
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: false))
        .onKeyPress(.space) {
            guard !showSpotlightAdd else { return .ignored }
            if let torrent = selectedTorrent {
                if torrent.state == .paused {
                    store.resume(torrent)
                } else {
                    store.pause(torrent)
                }
                return .handled
            }
            if let item = selectedHTTP {
                if item.finished {
                    QuickLookPreviewController.shared.preview(url: item.destinationURL)
                } else if item.state == .downloading {
                    http.pause(id: item.id)
                } else {
                    http.resume(id: item.id)
                }
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.return) {
            guard !showSpotlightAdd else { return .ignored }
            if let torrent = selectedTorrent {
                store.showDetails(torrent)
                return .handled
            }
            if let item = selectedHTTP {
                if item.finished {
                    QuickLookPreviewController.shared.preview(url: item.destinationURL)
                } else {
                    http.openInFinder(id: item.id)
                }
                return .handled
            }
            return .ignored
        }
        .onKeyPress(characters: .init(charactersIn: "\u{7f}\u{08}")) { press in
            guard !showSpotlightAdd, press.modifiers.contains(.command) else { return .ignored }
            if let torrent = selectedTorrent {
                store.remove(torrent, deleteFiles: false)
                selectedID = nil
                return .handled
            }
            if let item = selectedHTTP {
                http.remove(id: item.id, deleteFile: false)
                selectedID = nil
                return .handled
            }
            return .ignored
        }
        .onKeyPress(characters: .init(charactersIn: "rR")) { press in
            guard !showSpotlightAdd, press.modifiers.contains([.command, .shift]) else { return .ignored }
            if let torrent = selectedTorrent {
                store.openFolder(torrent)
                return .handled
            }
            if let item = selectedHTTP {
                http.openInFinder(id: item.id)
                return .handled
            }
            return .ignored
        }
    }

    private var selectedTorrent: TorrentSnapshot? {
        guard let selectedID else { return nil }
        return filteredTorrents.first { $0.infoHash == selectedID }
    }

    private var selectedHTTP: HTTPDownloadItem? {
        guard let selectedID else { return nil }
        return filteredHTTP.first { $0.id == selectedID }
    }

    private var dropOverlay: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(.clear)
            .glassSurface(RoundedRectangle(cornerRadius: 20, style: .continuous), tint: .accentColor)
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            }
            .overlay {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 36, weight: .semibold))
                    Text(L("drop.hint"))
                        .font(.title3.weight(.semibold))
                }
                .foregroundStyle(.tint)
            }
            .padding(16)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var errorBanner: some View {
        if let message = store.errorMessage {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.callout)
                    .lineLimit(3)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Button {
                    store.errorMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassSurface(RoundedRectangle(cornerRadius: 14, style: .continuous), tint: .red)
            .padding(16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func pasteFromClipboard() {
        if let string = NSPasteboard.general.string(forType: .string) {
            store.addLink(string)
        } else {
            store.errorMessage = L("error.not_magnet")
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            let types: [UTType] = [.fileURL, .url, .plainText]
            for type in types where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                    var magnet: String?
                    var fileURL: URL?
                    if let data = item as? Data {
                        if type == .plainText {
                            magnet = String(data: data, encoding: .utf8)
                        } else if let url = URL(dataRepresentation: data, relativeTo: nil) {
                            if url.scheme == "magnet" { magnet = url.absoluteString }
                            else if url.isFileURL { fileURL = url }
                        }
                    } else if let url = item as? URL {
                        if url.scheme == "magnet" { magnet = url.absoluteString }
                        else if url.isFileURL { fileURL = url }
                    } else if let text = item as? String {
                        magnet = text
                    }
                    DispatchQueue.main.async {
                        if let magnet {
                            let lower = magnet.lowercased()
                            if lower.hasPrefix("magnet:") || lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                                store.addLink(magnet)
                            }
                        } else if let fileURL, fileURL.pathExtension.lowercased() == "torrent" {
                            store.addTorrentFile(at: fileURL)
                        }
                    }
                }
                break
            }
        }
        return accepted
    }
}

struct PendingRow: View {
    let item: PendingAdd

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.label)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(L("pending.metadata"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 6)
    }
}
