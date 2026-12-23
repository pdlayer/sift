import AppKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        TabView {
            GeneralSettingsTab()
                .tabItem {
                    Label(L("settings.tab.general"), systemImage: "gearshape")
                }

            DiagnosticsTab()
                .tabItem {
                    Label(L("settings.tab.diagnostics"), systemImage: "waveform.path.ecg")
                }

            LicensesTab()
                .tabItem {
                    Label(L("settings.tab.licenses"), systemImage: "doc.text")
                }
        }
        .frame(width: 560, height: 520)
    }
}

private struct GeneralSettingsTab: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var network = NetworkMonitor.shared
    @ObservedObject private var ytAuth = YouTubeAuthManager.shared
    @State private var showYTLogin = false

    private var hasChanges: Bool {
        settings.engineKey != store.appliedEngineKey || !store.isEngineRunning
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(L("settings.downloads.title")) {
                    HStack(spacing: 10) {
                        Image(systemName: "folder")
                            .foregroundStyle(.secondary)
                        Text(settings.resolvedDownloadDir.path)
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer()
                        if !settings.customDownloadDir.isEmpty {
                            Button(L("settings.downloads.reset")) {
                                settings.customDownloadDir = ""
                            }
                            .buttonStyle(.link)
                        }
                        Button(L("settings.downloads.choose")) {
                            chooseDownloadFolder()
                        }
                    }
                }

                Section(L("settings.youtube.title")) {
                    HStack(spacing: 10) {
                        Image(systemName: ytAuth.isSignedIn ? "checkmark.circle.fill" : "person.crop.circle")
                            .foregroundStyle(ytAuth.isSignedIn ? Color.green : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ytAuth.isSignedIn ? L("settings.youtube.connected") : L("settings.youtube.signed_out"))
                                .font(.callout.weight(.medium))
                            Text(L("settings.youtube.cookies_desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if ytAuth.isSignedIn {
                            Button(L("settings.youtube.sign_out")) {
                                Task { await ytAuth.signOut() }
                            }
                            .buttonStyle(.link)
                        }
                        Button(ytAuth.isSignedIn ? L("settings.youtube.refresh") : L("settings.youtube.sign_in")) {
                            showYTLogin = true
                        }
                    }
                }

                Section(L("settings.profile.title")) {
                    Toggle(isOn: Binding(
                        get: { settings.useAutoProfile },
                        set: { isAuto in
                            if !isAuto {
                                settings.seedCustomFromProfile()
                            }
                            settings.useAutoProfile = isAuto
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("settings.profile.auto"))
                            Text(settings.useAutoProfile ? settings.autoProfileSummary : L("settings.profile.custom_desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !settings.useAutoProfile {
                    Section(L("settings.http.title")) {
                        Picker(L("settings.http.threads"), selection: $settings.httpConnections) {
                            Text(L("settings.http.threads_auto")).tag(0)
                            Text(L("settings.http.threads_1")).tag(1)
                            Text(L("settings.http.threads_2")).tag(2)
                            Text(L("settings.http.threads_4")).tag(4)
                            Text(L("settings.http.threads_6")).tag(6)
                            Text(L("settings.http.threads_8")).tag(8)
                        }
                    }

                    Section {
                        LabeledContent(L("settings.speed.download")) {
                            NumberUnitField(value: $settings.downloadLimitKBps, unit: L("unit.kbps"))
                        }
                        LabeledContent(L("settings.speed.upload")) {
                            NumberUnitField(value: $settings.uploadLimitKBps, unit: L("unit.kbps"))
                        }
                    } header: {
                        Text(L("settings.speed.title"))
                    } footer: {
                        Text(L("settings.speed.hint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section(L("settings.connection.title")) {
                        SettingsToggle(
                            title: L("settings.connection.incoming"),
                            desc: L("settings.connection.incoming_desc"),
                            isOn: $settings.incomingEnabled
                        )
                        if settings.incomingEnabled {
                            LabeledContent(L("settings.connection.port")) {
                                NumberUnitField(value: $settings.listenPort, unit: nil)
                            }
                            SettingsToggle(
                                title: L("settings.connection.upnp"),
                                desc: L("settings.connection.upnp_desc"),
                                isOn: $settings.upnpEnabled
                            )
                        }
                    }

                    Section(L("settings.network.title")) {
                        SettingsToggle(title: L("settings.network.dht"), desc: L("settings.network.dht_desc"), isOn: $settings.dhtEnabled)
                        SettingsToggle(title: L("settings.network.trackers"), desc: L("settings.network.trackers_desc"), isOn: $settings.trackersEnabled)
                        SettingsToggle(title: L("settings.network.lsd"), desc: L("settings.network.lsd_desc"), isOn: $settings.lsdEnabled)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack(spacing: 10) {
                if store.isRestarting {
                    ProgressView()
                        .controlSize(.small)
                    Text(L("settings.restarting"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if hasChanges {
                    Text(L("settings.apply_hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label(L("settings.applied"), systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                Spacer()
                Button(L("settings.apply")) {
                    settings.customSeeded = true
                    store.applySettings()
                }
                .glassButton(prominent: true)
                .disabled(!hasChanges || store.isRestarting)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .sheet(isPresented: $showYTLogin) {
            YouTubeLoginSheet()
        }
    }

    private func chooseDownloadFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.resolvedDownloadDir
        if panel.runModal() == .OK, let url = panel.url {
            settings.customDownloadDir = url.path
        }
    }
}

private struct DiagnosticsTab: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var settings: AppSettings
    @State private var copied = false

    var body: some View {
        if let d = store.diagnostics {
            VStack(spacing: 0) {
                Form {
                    Section(L("diag.happening.title")) {
                        ForEach(healthHints(d), id: \.title) { hint in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: hint.icon)
                                    .foregroundStyle(hint.color)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(hint.title)
                                        .font(.callout.weight(.medium))
                                    Text(hint.detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Section(L("diag.title")) {
                        DiagRow(label: L("diag.version"), value: d.engineVersion)
                        DiagRow(label: L("diag.port"), value: portText(d))
                        DiagRow(label: L("diag.dht"), value: d.dhtEnabled ? "\(L("common.on")) · \(LPlural("plural.dht_nodes", Int(d.dhtNodes)))" : L("common.off"))
                        DiagRow(label: L("diag.trackers"), value: d.trackersEnabled ? L("common.on") : L("common.off"))
                        DiagRow(label: L("diag.lsd"), value: d.lsdEnabled ? L("common.on") : L("common.off"))
                        DiagRow(
                            label: L("diag.limits"),
                            value: settings.limitsText(
                                download: Int(d.downloadLimitKbps ?? 0),
                                upload: Int(d.uploadLimitKbps ?? 0)
                            )
                        )
                        DiagRow(label: L("diag.uptime"), value: formatUptime(d.uptimeSeconds))
                        DiagRow(label: L("diag.torrents"), value: "\(store.torrents.count)")
                        DiagRow(label: L("diag.http_threads"), value: settings.httpConnectionsSummary)
                    }

                    Section(L("diag.profile")) {
                        Text(settings.useAutoProfile ? settings.autoProfileSummary : L("settings.profile.custom_desc"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Section(L("diag.downloads")) {
                        PathRow(path: d.downloadDir)
                    }

                    Section(L("diag.state")) {
                        PathRow(path: d.stateDir)
                    }
                }
                .formStyle(.grouped)

                Divider()

                HStack {
                    Button {
                        AppLog.revealInFinder()
                    } label: {
                        Label(L("diag.open_log"), systemImage: "doc.text.magnifyingglass")
                    }
                    .glassButton()
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(store.diagnosticsText(), forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copied = false
                        }
                    } label: {
                        Label(copied ? L("diag.copied") : L("diag.copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .glassButton()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func portText(_ d: EngineDiagnostics) -> String {
        guard let port = d.listenPort else { return L("diag.port_off") }
        return "\(port)"
    }

    private struct HealthHint {
        let icon: String
        let color: Color
        let title: String
        let detail: String
    }

    private func healthHints(_ d: EngineDiagnostics) -> [HealthHint] {
        var hints: [HealthHint] = []
        let fw = NetworkMonitor.shared.firewall

        switch fw {
        case .disabled:
            hints.append(HealthHint(
                icon: "checkmark.shield.fill",
                color: .green,
                title: L("diag.firewall.off.title"),
                detail: L("diag.firewall.off.detail")
            ))
        case .enabledAllowed:
            hints.append(HealthHint(
                icon: "checkmark.shield.fill",
                color: .green,
                title: L("diag.firewall.allowed.title"),
                detail: L("diag.firewall.allowed.detail")
            ))
        case .enabledBlocked:
            hints.append(HealthHint(
                icon: "exclamationmark.shield.fill",
                color: .orange,
                title: L("diag.firewall.blocked.title"),
                detail: L("diag.firewall.blocked.detail")
            ))
        case .unknown:
            break
        }

        if d.listenPort == nil {
            hints.append(HealthHint(
                icon: "info.circle.fill",
                color: .orange,
                title: L("diag.incoming.off.title"),
                detail: L("diag.incoming.off.detail")
            ))
        } else {
            hints.append(HealthHint(
                icon: "checkmark.circle.fill",
                color: .green,
                title: String(format: L("diag.incoming.port.title"), Int(d.listenPort!)),
                detail: L("diag.incoming.port.detail")
            ))
        }

        if d.dhtEnabled {
            if d.dhtNodes == 0 {
                hints.append(HealthHint(
                    icon: "clock.fill",
                    color: .orange,
                    title: L("diag.dht.searching.title"),
                    detail: L("diag.dht.searching.detail")
                ))
            } else {
                hints.append(HealthHint(
                    icon: "checkmark.circle.fill",
                    color: .green,
                    title: String(format: L("diag.dht.working.title"), LPlural("plural.dht_nodes", Int(d.dhtNodes))),
                    detail: L("diag.dht.working.detail")
                ))
            }
        } else {
            hints.append(HealthHint(
                icon: "exclamationmark.triangle.fill",
                color: .orange,
                title: L("diag.dht.off.title"),
                detail: L("diag.dht.off.detail")
            ))
        }

        if let dl = d.downloadLimitKbps, dl > 0 {
            hints.append(HealthHint(
                icon: "speedometer",
                color: .accentColor,
                title: String(format: L("diag.limit.title"), Int(dl)),
                detail: L("diag.limit.detail")
            ))
        }

        if hints.isEmpty {
            hints.append(HealthHint(
                icon: "checkmark.circle.fill",
                color: .green,
                title: L("diag.ok.title"),
                detail: L("diag.ok.detail")
            ))
        }
        return hints
    }
}

struct NumberUnitField: View {
    @Binding var value: Int
    let unit: String?

    var body: some View {
        HStack(spacing: 6) {
            TextField("0", value: $value, format: .number)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
                .monospacedDigit()
            if let unit {
                Text(unit)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct SettingsToggle: View {
    let title: String
    let desc: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct DiagRow: View {
    let label: String
    let value: String

    var body: some View {
        LabeledContent(label) {
            Text(value)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .monospacedDigit()
        }
    }
}

private struct PathRow: View {
    let path: String

    var body: some View {
        Text(path)
            .font(.system(size: 11, design: .monospaced))
            .textSelection(.enabled)
            .lineLimit(2)
            .truncationMode(.middle)
    }
}
