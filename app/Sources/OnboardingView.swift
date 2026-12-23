import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var showSteps = false
    @State private var step = 0

    private let stepCount = 4

    var body: some View {
        Group {
            if showSteps {
                stepsView
            } else {
                welcomeView
            }
        }
        .frame(width: 540, height: 480)
    }

    private var welcomeView: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 8)
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 56, weight: .regular))
                .foregroundStyle(.tint)
                .symbolRenderingMode(.hierarchical)
            VStack(spacing: 8) {
                Text(L("onboarding.title"))
                    .font(.largeTitle.weight(.bold))
                Text(L("onboarding.subtitle"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
            }
            Text(settings.autoProfileSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.05), in: Capsule())
            Spacer(minLength: 8)
            VStack(spacing: 10) {
                Button {
                    finishSimple()
                } label: {
                    Text(L("onboarding.simple"))
                        .frame(width: 220)
                }
                .controlSize(.large)
                .glassButton(prominent: true)

                Button {
                    settings.seedCustomFromProfile()
                    step = 0
                    showSteps = true
                } label: {
                    Text(L("onboarding.advanced"))
                        .frame(width: 220)
                }
                .controlSize(.large)
                .glassButton()
            }
            .padding(.bottom, 16)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var stepsView: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(format: L("onboarding.step"), step + 1, stepCount))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ProgressView(value: Double(step + 1), total: Double(stepCount))
                stepHeader
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 8)

            Form {
                switch step {
                case 0: speedStep
                case 1: connectionStep
                case 2: networkStep
                default: summaryStep
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack(spacing: 10) {
                Button(L("onboarding.back")) {
                    if step > 0 {
                        step -= 1
                    } else {
                        showSteps = false
                    }
                }
                .glassButton()
                Spacer()
                if step + 1 < stepCount {
                    Button(L("onboarding.next")) {
                        step += 1
                    }
                    .keyboardShortcut(.defaultAction)
                    .glassButton(prominent: true)
                } else {
                    Button(L("onboarding.done")) {
                        finishAdvanced()
                    }
                    .keyboardShortcut(.defaultAction)
                    .glassButton(prominent: true)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
    }

    private var stepHeader: some View {
        let info: (String, String) = switch step {
        case 0: (L("onboarding.speed_title"), L("onboarding.speed_desc"))
        case 1: (L("onboarding.connection_title"), L("onboarding.connection_desc"))
        case 2: (L("onboarding.network_title"), L("onboarding.network_desc"))
        default: (L("onboarding.done_title"), L("onboarding.done_desc"))
        }
        return VStack(alignment: .leading, spacing: 3) {
            Text(info.0)
                .font(.title2.weight(.semibold))
            Text(info.1)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private var speedStep: some View {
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
    }

    private var connectionStep: some View {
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
    }

    private var networkStep: some View {
        Section(L("settings.network.title")) {
            SettingsToggle(title: L("settings.network.dht"), desc: L("settings.network.dht_desc"), isOn: $settings.dhtEnabled)
            SettingsToggle(title: L("settings.network.trackers"), desc: L("settings.network.trackers_desc"), isOn: $settings.trackersEnabled)
            SettingsToggle(title: L("settings.network.lsd"), desc: L("settings.network.lsd_desc"), isOn: $settings.lsdEnabled)
        }
    }

    private var summaryStep: some View {
        Section(L("diag.title")) {
            DiagRow(label: L("diag.limits"), value: settings.limitsText(download: settings.effective.downloadLimitKBps, upload: settings.effective.uploadLimitKBps))
            DiagRow(label: L("settings.connection.incoming"), value: settings.effective.incomingEnabled ? L("common.on") : L("common.off"))
            if settings.effective.incomingEnabled {
                DiagRow(label: L("settings.connection.upnp"), value: settings.effective.upnpEnabled ? L("common.on") : L("common.off"))
            }
            DiagRow(label: L("settings.network.dht"), value: settings.effective.dhtEnabled ? L("common.on") : L("common.off"))
            DiagRow(label: L("settings.network.trackers"), value: settings.effective.trackersEnabled ? L("common.on") : L("common.off"))
            DiagRow(label: L("settings.network.lsd"), value: settings.effective.lsdEnabled ? L("common.on") : L("common.off"))
        }
    }

    private func finishSimple() {
        settings.useAutoProfile = true
        settings.onboardingDone = true
        if settings.engineKey != store.appliedEngineKey || !store.isEngineRunning {
            store.applySettings()
        }
        dismiss()
    }

    private func finishAdvanced() {
        settings.useAutoProfile = false
        settings.customSeeded = true
        settings.onboardingDone = true
        store.applySettings()
        dismiss()
    }
}
