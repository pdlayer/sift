import Foundation
import Network
import SwiftUI

struct NetworkInfo: Equatable {
    enum Kind {
        case wifi, wired, other, offline
    }

    var kind: Kind = .other
    var isConstrained = false
    var isExpensive = false

    var label: String {
        switch kind {
        case .wifi: return L("settings.net.wifi")
        case .wired: return L("settings.net.wired")
        case .other: return L("settings.net.other")
        case .offline: return L("settings.net.offline")
        }
    }
}

enum FirewallStatus: Equatable {
    case disabled
    case enabledAllowed
    case enabledBlocked
    case unknown

    var allowsIncomingSilently: Bool {
        switch self {
        case .disabled, .enabledAllowed:
            return true
        case .enabledBlocked, .unknown:
            return false
        }
    }

    var label: String {
        switch self {
        case .disabled: return L("profile.firewall.disabled")
        case .enabledAllowed: return L("profile.firewall.allowed")
        case .enabledBlocked: return L("profile.firewall.blocked")
        case .unknown: return L("profile.firewall.unknown")
        }
    }

    static func probe() -> FirewallStatus {
        let fw = "/usr/libexec/ApplicationFirewall/socketfilterfw"
        guard FileManager.default.isExecutableFile(atPath: fw) else {
            return .unknown
        }
        guard let globalOut = runCommand(fw, args: ["--getglobalstate"]) else {
            return .unknown
        }
        let lower = globalOut.lowercased()
        if lower.contains("disabled") || lower.contains("state = 0") {
            return .disabled
        }
        let bundlePath = Bundle.main.bundlePath
        if let appOut = runCommand(fw, args: ["--getappblocked", bundlePath]) {
            let appLower = appOut.lowercased()
            if appLower.contains("permitted") || appLower.contains("allowed") {
                return .enabledAllowed
            }
            if appLower.contains("blocked") {
                return .enabledBlocked
            }
        }
        return .enabledBlocked
    }

    private static func runCommand(_ path: String, args: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}

final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    @Published private(set) var info: NetworkInfo
    @Published private(set) var firewall: FirewallStatus
    private let monitor = NWPathMonitor()

    private init() {
        info = Self.describe(NWPathMonitor().currentPath)
        firewall = FirewallStatus.probe()
        monitor.pathUpdateHandler = { [weak self] path in
            let next = Self.describe(path)
            let fw = FirewallStatus.probe()
            DispatchQueue.main.async {
                if self?.info != next {
                    self?.info = next
                }
                if self?.firewall != fw {
                    self?.firewall = fw
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.pdlayer.sift.network"))
    }

    func refreshFirewall() {
        let fw = FirewallStatus.probe()
        if firewall != fw {
            firewall = fw
        }
    }

    private static func describe(_ path: NWPath) -> NetworkInfo {
        guard path.status == .satisfied else {
            return NetworkInfo(kind: .offline)
        }
        let kind: NetworkInfo.Kind
        if path.usesInterfaceType(.wifi) {
            kind = .wifi
        } else if path.usesInterfaceType(.wiredEthernet) {
            kind = .wired
        } else {
            kind = .other
        }
        return NetworkInfo(kind: kind, isConstrained: path.isConstrained, isExpensive: path.isExpensive)
    }
}

struct AutoProfile: Equatable {
    let ramGB: Int
    let network: NetworkInfo
    let firewall: FirewallStatus
    let downloadLimitKBps: Int
    let uploadLimitKBps: Int
    let incomingEnabled: Bool
    let upnpEnabled: Bool
    let rule: Rule

    enum Rule: Equatable {
        case unlimited, lowMemory, wifi, metered
    }
    var networkLabel: String { network.label }

    func recommendedHTTPConnections(for fileSize: UInt64) -> Int {
        guard fileSize >= 4 * 1024 * 1024 else { return 1 }
        if network.isConstrained || network.isExpensive {
            return 1
        }
        let isWired = network.kind == .wired && ramGB >= 8
        let mb = fileSize / (1024 * 1024)
        if isWired {
            if mb >= 256 { return 8 }
            if mb >= 32 { return 6 }
            return 4
        } else {
            if mb >= 256 { return 6 }
            if mb >= 32 { return 4 }
            return 2
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    @Published var useAutoProfile: Bool { didSet { defaults.set(useAutoProfile, forKey: "useAutoProfile") } }
    @Published var onboardingDone: Bool { didSet { defaults.set(onboardingDone, forKey: "onboardingDone") } }
    @Published var customSeeded: Bool { didSet { defaults.set(customSeeded, forKey: "customSeeded") } }
    @Published var downloadLimitKBps: Int { didSet { defaults.set(downloadLimitKBps, forKey: "downloadLimitKBps") } }
    @Published var uploadLimitKBps: Int { didSet { defaults.set(uploadLimitKBps, forKey: "uploadLimitKBps") } }
    @Published var incomingEnabled: Bool { didSet { defaults.set(incomingEnabled, forKey: "incomingEnabled") } }
    @Published var listenPort: Int { didSet { defaults.set(listenPort, forKey: "listenPort") } }
    @Published var upnpEnabled: Bool { didSet { defaults.set(upnpEnabled, forKey: "upnpEnabled") } }
    @Published var dhtEnabled: Bool { didSet { defaults.set(dhtEnabled, forKey: "dhtEnabled") } }
    @Published var trackersEnabled: Bool { didSet { defaults.set(trackersEnabled, forKey: "trackersEnabled") } }
    @Published var lsdEnabled: Bool { didSet { defaults.set(lsdEnabled, forKey: "lsdEnabled") } }
    @Published var customDownloadDir: String { didSet { defaults.set(customDownloadDir, forKey: "customDownloadDir") } }
    @Published var httpConnections: Int { didSet { defaults.set(httpConnections, forKey: "httpConnections") } }

    var defaultDownloadDir: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Sift", isDirectory: true)
    }

    var resolvedDownloadDir: URL {
        let trimmed = customDownloadDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return URL(fileURLWithPath: trimmed, isDirectory: true)
        }
        return defaultDownloadDir
    }

    private init() {
        useAutoProfile = defaults.object(forKey: "useAutoProfile") as? Bool ?? true
        onboardingDone = defaults.bool(forKey: "onboardingDone")
        customSeeded = defaults.bool(forKey: "customSeeded")
        downloadLimitKBps = defaults.integer(forKey: "downloadLimitKBps")
        uploadLimitKBps = defaults.integer(forKey: "uploadLimitKBps")
        incomingEnabled = defaults.bool(forKey: "incomingEnabled")
        listenPort = defaults.integer(forKey: "listenPort")
        upnpEnabled = defaults.object(forKey: "upnpEnabled") as? Bool ?? true
        dhtEnabled = defaults.object(forKey: "dhtEnabled") as? Bool ?? true
        trackersEnabled = defaults.object(forKey: "trackersEnabled") as? Bool ?? true
        lsdEnabled = defaults.object(forKey: "lsdEnabled") as? Bool ?? true
        customDownloadDir = defaults.string(forKey: "customDownloadDir") ?? ""
        httpConnections = defaults.integer(forKey: "httpConnections")
    }

    var autoProfile: AutoProfile {
        let ramBytes = ProcessInfo.processInfo.physicalMemory
        let ramGB = max(1, Int((Double(ramBytes) / 1_073_741_824.0).rounded()))
        let net = NetworkMonitor.shared.info
        let fw = NetworkMonitor.shared.firewall

        if net.isConstrained || net.isExpensive {
            return AutoProfile(
                ramGB: ramGB,
                network: net,
                firewall: fw,
                downloadLimitKBps: 1024,
                uploadLimitKBps: 256,
                incomingEnabled: false,
                upnpEnabled: false,
                rule: .metered
            )
        }

        let allowIncoming = fw.allowsIncomingSilently
        if ramGB < 8 {
            return AutoProfile(
                ramGB: ramGB,
                network: net,
                firewall: fw,
                downloadLimitKBps: 0,
                uploadLimitKBps: 1024,
                incomingEnabled: allowIncoming,
                upnpEnabled: allowIncoming,
                rule: .lowMemory
            )
        }

        return AutoProfile(
            ramGB: ramGB,
            network: net,
            firewall: fw,
            downloadLimitKBps: 0,
            uploadLimitKBps: 0,
            incomingEnabled: allowIncoming,
            upnpEnabled: allowIncoming,
            rule: net.kind == .wifi ? .wifi : .unlimited
        )
    }

    func effectiveHTTPConnections(for fileSize: UInt64) -> Int {
        if useAutoProfile || httpConnections <= 0 {
            return autoProfile.recommendedHTTPConnections(for: fileSize)
        }
        return min(max(httpConnections, 1), 8)
    }

    var httpConnectionsSummary: String {
        if !useAutoProfile && httpConnections > 0 {
            return String(format: L("profile.http.manual"), httpConnections)
        }
        let p = autoProfile
        if p.network.isConstrained || p.network.isExpensive {
            return L("profile.http.limited")
        }
        if p.network.kind == .wired && p.ramGB >= 8 {
            return L("profile.http.ethernet")
        }
        return String(format: L("profile.http.auto"), p.networkLabel)
    }

    var autoProfileSummary: String {
        let profile = autoProfile
        let cap = limitsText(download: profile.downloadLimitKBps, upload: profile.uploadLimitKBps)
        let base = String(
            format: L("settings.profile.auto_hint"),
            "\(profile.ramGB) \(L("unit.gb"))",
            profile.networkLabel,
            cap
        )
        let incoming = profile.incomingEnabled ? L("profile.incoming.on") : L("profile.incoming.off")
        return "\(base) · \(profile.firewall.label) · \(incoming)"
    }

    func limitsText(download: Int, upload: Int) -> String {
        if download <= 0 && upload <= 0 { return L("common.unlimited") }
        let down = download > 0 ? "\(download) \(L("unit.kbps"))" : L("common.unlimited")
        let up = upload > 0 ? "\(upload) \(L("unit.kbps"))" : L("common.unlimited")
        return String(format: L("diag.limits_value"), down, up)
    }

    func seedCustomFromProfile() {
        guard !customSeeded else { return }
        let profile = autoProfile
        downloadLimitKBps = profile.downloadLimitKBps
        uploadLimitKBps = profile.uploadLimitKBps
        incomingEnabled = profile.incomingEnabled
        upnpEnabled = profile.upnpEnabled
        customSeeded = true
    }

    struct Effective: Equatable {
        let downloadLimitKBps: Int
        let uploadLimitKBps: Int
        let incomingEnabled: Bool
        let listenPort: Int
        let upnpEnabled: Bool
        let dhtEnabled: Bool
        let trackersEnabled: Bool
        let lsdEnabled: Bool
    }

    var effective: Effective {
        if useAutoProfile {
            let profile = autoProfile
            return Effective(
                downloadLimitKBps: profile.downloadLimitKBps,
                uploadLimitKBps: profile.uploadLimitKBps,
                incomingEnabled: profile.incomingEnabled,
                listenPort: 0,
                upnpEnabled: profile.upnpEnabled,
                dhtEnabled: true,
                trackersEnabled: true,
                lsdEnabled: true
            )
        }
        let download = min(max(downloadLimitKBps, 0), 1_000_000)
        let upload = min(max(uploadLimitKBps, 0), 1_000_000)
        let port = min(max(listenPort, 0), 65535)
        return Effective(
            downloadLimitKBps: download,
            uploadLimitKBps: upload,
            incomingEnabled: incomingEnabled,
            listenPort: incomingEnabled ? port : 0,
            upnpEnabled: incomingEnabled && upnpEnabled,
            dhtEnabled: dhtEnabled,
            trackersEnabled: trackersEnabled,
            lsdEnabled: lsdEnabled
        )
    }

    var engineKey: String {
        let e = effective
        return "\(e.downloadLimitKBps)|\(e.uploadLimitKBps)|\(e.incomingEnabled ? 1 : 0)|\(e.listenPort)|\(e.upnpEnabled ? 1 : 0)|\(e.dhtEnabled ? 1 : 0)|\(e.trackersEnabled ? 1 : 0)|\(e.lsdEnabled ? 1 : 0)|\(resolvedDownloadDir.path)"
    }

    func engineConfig(downloadDir: URL, stateDir: URL) -> EngineConfig {
        let e = effective
        return EngineConfig(
            downloadDir: downloadDir.path,
            stateDir: stateDir.path,
            listenPort: e.incomingEnabled ? UInt16(e.listenPort) : nil,
            downloadLimitKbps: e.downloadLimitKBps > 0 ? UInt32(e.downloadLimitKBps) : nil,
            uploadLimitKbps: e.uploadLimitKBps > 0 ? UInt32(e.uploadLimitKBps) : nil,
            disableDht: !e.dhtEnabled,
            disableTrackers: !e.trackersEnabled,
            disableLsd: !e.lsdEnabled,
            enableUpnp: e.upnpEnabled
        )
    }
}
