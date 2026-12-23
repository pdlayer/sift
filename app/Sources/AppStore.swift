import AppKit
import ServiceManagement
import SwiftUI

struct PendingAdd: Identifiable {
    let id = UUID()
    let label: String
}

struct DetailsTarget: Identifiable {
    let torrent: TorrentSnapshot
    var startOnApply: Bool = false
    var id: UInt64 { torrent.id }
}

@MainActor
final class AppStore: ObservableObject {
    static let shared = AppStore()

    @Published var torrents: [TorrentSnapshot] = []
    @Published var pending: [PendingAdd] = []
    @Published var errorMessage: String?
    @Published var detailsTarget: DetailsTarget?
    @Published var diagnostics: EngineDiagnostics?
    @Published var isRestarting = false
    @Published var appliedEngineKey = ""
    private(set) var engineVersion = ""
    private(set) var stateDirectory: URL

    var downloadDirectory: URL { settings.resolvedDownloadDir }
    private let settings = AppSettings.shared
    private let engineQueue = DispatchQueue(label: "com.pdlayer.sift.engine", attributes: .concurrent)
    private var engine: Engine?
    private var timer: Timer?
    private var refreshTick = 0
    private var knownFinished: Set<String> = []
    private var hasInitialSnapshot = false
    private var pendingSelectionIDs: Set<UInt64> = []

    init() {
        let fm = FileManager.default
        let baseSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        stateDirectory = baseSupport.appendingPathComponent("Sift/state", isDirectory: true)

        do {
            try fm.createDirectory(at: settings.resolvedDownloadDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
            let config = settings.engineConfig(downloadDir: settings.resolvedDownloadDir, stateDir: stateDirectory)
            let engine = try Engine(config: config)
            self.engine = engine
            engineVersion = engine.engineVersion()
            appliedEngineKey = settings.engineKey
            refresh()
            if !torrents.isEmpty {
                NotificationService.shared.requestAuthorizationIfNeeded()
            }
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        } catch {
            errorMessage = L("error.engine_started", describeError(error))
        }
    }

    func refresh() {
        guard let engine else { return }
        let next = engine.snapshot()
        torrents = next
        let finished = Set(next.filter { $0.finished && $0.totalBytes > 0 }.map(\.infoHash))
        if hasInitialSnapshot {
            for torrent in next where torrent.finished && torrent.totalBytes > 0 && !knownFinished.contains(torrent.infoHash) {
                NotificationService.shared.notifyFinished(torrent)
            }
        }
        knownFinished = finished
        hasInitialSnapshot = true

        // Auto-pause newly added magnets once metadata arrives, then ask which files to download.
        if !pendingSelectionIDs.isEmpty && detailsTarget == nil {
            for torrent in next where pendingSelectionIDs.contains(torrent.id) {
                if torrent.state != .initializing {
                    pendingSelectionIDs.remove(torrent.id)
                    pause(torrent)
                    detailsTarget = DetailsTarget(torrent: torrent, startOnApply: true)
                    break
                }
            }
        }

        refreshTick += 1
        if refreshTick % 4 == 1 {
            diagnostics = engine.diagnostics()
        }
    }

    var isEngineRunning: Bool { engine != nil }

    func applySettings() {
        guard !isRestarting else { return }
        restartEngine()
    }

    func restartEngine() {
        guard !isRestarting else { return }
        isRestarting = true
        let targetDir = settings.resolvedDownloadDir
        try? FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let config = settings.engineConfig(downloadDir: targetDir, stateDir: stateDirectory)
        let key = settings.engineKey
        engine = nil
        engineQueue.async(flags: .barrier) { [weak self] in
            do {
                let next = try Engine(config: config)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.engine = next
                    self.appliedEngineKey = key
                    self.isRestarting = false
                    self.errorMessage = nil
                    self.refreshTick = 0
                    self.refresh()
                }
            } catch {
                let message = L("error.engine_started", describeError(error))
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isRestarting = false
                    self.errorMessage = message
                }
            }
        }
    }

    func addLink(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            NotificationService.shared.requestAuthorizationIfNeeded()
            if !HTTPDownloadManager.shared.add(urlString: trimmed) {
                errorMessage = L("error.not_magnet")
            }
            return
        }
        addMagnet(trimmed)
    }

    func addMagnet(_ raw: String) {
        let uri = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard uri.hasPrefix("magnet:") else {
            errorMessage = L("error.not_magnet")
            return
        }
        guard let engine, !isRestarting else { return }
        NotificationService.shared.requestAuthorizationIfNeeded()
        let item = PendingAdd(label: magnetLabel(uri))
        pending.append(item)
        engineQueue.async { [weak self] in
            do {
                let addedID = try engine.addMagnetId(uri: uri)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.errorMessage = nil
                    self.pending.removeAll { $0.id == item.id }
                    self.pendingSelectionIDs.insert(addedID)
                    self.refresh()
                }
            } catch {
                let message = describeError(error)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pending.removeAll { $0.id == item.id }
                    self.errorMessage = message
                }
            }
        }
    }

    func addTorrentFile(at url: URL) {
        guard let engine, !isRestarting else { return }
        do {
            let data = try Data(contentsOf: url)
            NotificationService.shared.requestAuthorizationIfNeeded()
            let item = PendingAdd(label: url.lastPathComponent)
            pending.append(item)
            engineQueue.async { [weak self] in
                do {
                    let addedID = try engine.addTorrentFilePaused(bytes: data)
                    let snap = engine.snapshot()
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.errorMessage = nil
                        self.pending.removeAll { $0.id == item.id }
                        self.torrents = snap
                        if let added = snap.first(where: { $0.id == addedID }) {
                            self.detailsTarget = DetailsTarget(torrent: added, startOnApply: true)
                        }
                    }
                } catch {
                    let message = describeError(error)
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.pending.removeAll { $0.id == item.id }
                        self.errorMessage = message
                    }
                }
            }
        } catch {
            errorMessage = L("error.read_file", describeError(error))
        }
    }

    func pause(_ torrent: TorrentSnapshot) {
        run { try $0.pause(id: torrent.id) }
    }

    func resume(_ torrent: TorrentSnapshot) {
        run { try $0.resume(id: torrent.id) }
    }

    func recheck(_ torrent: TorrentSnapshot) {
        run { _ = try $0.recheck(id: torrent.id) }
    }

    func remove(_ torrent: TorrentSnapshot, deleteFiles: Bool) {
        run { try $0.delete(id: torrent.id, deleteFiles: deleteFiles) }
    }

    func showDetails(_ torrent: TorrentSnapshot) {
        detailsTarget = DetailsTarget(torrent: torrent)
    }

    func loadDetails(_ torrent: TorrentSnapshot, completion: @escaping (TorrentDetails?) -> Void) {
        guard let engine else {
            completion(nil)
            return
        }
        engineQueue.async {
            let result = try? engine.details(id: torrent.id)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    func loadPeers(_ torrent: TorrentSnapshot, completion: @escaping ([TorrentPeer]) -> Void) {
        guard let engine else {
            completion([])
            return
        }
        engineQueue.async {
            let result = engine.peers(id: torrent.id)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    func setIncludedFiles(_ torrent: TorrentSnapshot, indices: [UInt32], resumeAfter: Bool = false) {
        run { engine in
            try engine.setIncludedFiles(id: torrent.id, indices: indices)
            if resumeAfter {
                try engine.resume(id: torrent.id)
            }
        }
    }

    func openFolder(_ torrent: TorrentSnapshot) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: torrent.outputFolder)])
    }

    func copyMagnet(_ torrent: TorrentSnapshot) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("magnet:?xt=urn:btih:\(torrent.infoHash)", forType: .string)
    }

    func handleIncoming(_ url: URL) {
        if url.scheme == "magnet" {
            addMagnet(url.absoluteString)
        } else if url.isFileURL && url.pathExtension.lowercased() == "torrent" {
            addTorrentFile(at: url)
        }
    }

    var launchesAtLogin: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            errorMessage = describeError(error)
        }
    }

    func diagnosticsText() -> String {
        guard let d = diagnostics else { return "" }
        var lines: [String] = []
        lines.append(L("diag.report.title"))
        lines.append("\(L("diag.version")): \(d.engineVersion)")
        lines.append("\(L("diag.port")): \(d.listenPort.map(String.init) ?? L("common.off"))")
        let dht = d.dhtEnabled ? "\(L("common.on")) · \(LPlural("plural.dht_nodes", Int(d.dhtNodes)))" : L("common.off")
        lines.append("\(L("diag.dht")): \(dht)")
        lines.append("\(L("diag.trackers")): \(d.trackersEnabled ? L("common.on") : L("common.off"))")
        lines.append("\(L("diag.lsd")): \(d.lsdEnabled ? L("common.on") : L("common.off"))")
        lines.append("\(L("diag.limits")): \(settings.limitsText(download: Int(d.downloadLimitKbps ?? 0), upload: Int(d.uploadLimitKbps ?? 0)))")
        lines.append("\(L("diag.downloads")): \(d.downloadDir)")
        lines.append("\(L("diag.state")): \(d.stateDir)")
        lines.append("\(L("diag.uptime")): \(formatUptime(d.uptimeSeconds))")
        lines.append("\(L("diag.profile")): \(settings.autoProfileSummary)")
        lines.append("\(L("diag.torrents")): \(torrents.count)")
        return lines.joined(separator: "\n")
    }

    private func run(pendingID: UUID? = nil, _ work: @escaping (Engine) throws -> Void) {
        guard let engine, !isRestarting else {
            if let pendingID {
                pending.removeAll { $0.id == pendingID }
            }
            return
        }
        engineQueue.async {
            do {
                try work(engine)
                DispatchQueue.main.async { [weak self] in
                    self?.errorMessage = nil
                    if let pendingID {
                        self?.pending.removeAll { $0.id == pendingID }
                    }
                    self?.refresh()
                }
            } catch {
                let message = describeError(error)
                DispatchQueue.main.async { [weak self] in
                    if let pendingID {
                        self?.pending.removeAll { $0.id == pendingID }
                    }
                    self?.errorMessage = message
                }
            }
        }
    }

    private func magnetLabel(_ uri: String) -> String {
        if let comps = URLComponents(string: uri) {
            if let dn = comps.queryItems?.first(where: { $0.name == "dn" })?.value, !dn.isEmpty {
                return dn
            }
            if let xt = comps.queryItems?.first(where: { $0.name == "xt" })?.value {
                let hash = xt.split(separator: ":").last.map(String.init) ?? xt
                return String(hash.prefix(12)) + "…"
            }
        }
        return L("pending.metadata")
    }
}
