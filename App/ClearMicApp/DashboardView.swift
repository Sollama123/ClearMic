import ClearMicCore
import SwiftUI

struct DashboardView: View {
    @ObservedObject var model: AppModel
    @Binding var showAudioTest: Bool
    @Binding var showCalibration: Bool
    @Binding var showDiagnostics: Bool

    var body: some View {
        DashboardContent(model: model, settings: model.settings, meters: model.meters,
                         showAudioTest: $showAudioTest, showCalibration: $showCalibration,
                         showDiagnostics: $showDiagnostics)
    }
}

private struct DashboardContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var meters: MeterStore
    @Binding var showAudioTest: Bool
    @Binding var showCalibration: Bool
    @Binding var showDiagnostics: Bool
    @Environment(\.openWindow) private var openWindow
    @State private var showVirtualMicHelp = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                banners
                routingRow
                controls
                profileSection
                if !settings.simpleMode { metersAndScope }
                tuningSection
                footer
            }
            .padding(20)
        }
        .frame(width: 540, height: settings.simpleMode ? 408 : 716)
        .sheet(isPresented: $showVirtualMicHelp) {
            VirtualMicHelpView(model: model) { showVirtualMicHelp = false }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("ClearMic").font(.system(size: 26, weight: .bold, design: .rounded))
                    Text("v\(SystemInfo.appVersion)").font(.caption).foregroundStyle(.secondary)
                }
                Text("Real-time voice enhancer for your microphone")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 6) {
                    StatusPill(text: settings.muted && model.controller.state.isRunning ? "Muted" : model.controller.state.shortLabel,
                               color: settings.muted && model.controller.state.isRunning ? .orange : model.controller.state.pillColor)
                    if !settings.simpleMode {
                        Button { settings.simpleMode = true } label: {
                            Image(systemName: "rectangle.compress.vertical")
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help("Simple interface: hide the meters, tuning switches and extra buttons")
                        .accessibilityLabel("Simple interface")
                    }
                }
                Text(model.selectedMicrophone?.name ?? "No microphone")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    // MARK: Banners

    @ViewBuilder private var banners: some View {
        if model.virtualOutput == nil {
            if model.installingDriver {
                infoBanner(icon: "arrow.down.circle.fill", tint: .accentColor,
                           text: "Installing ClearMic's virtual microphone — confirm with your admin password in the system dialog (nothing is downloaded).") {
                    ProgressView().controlSize(.small)
                }
            } else {
                infoBanner(icon: "mic.badge.plus", tint: .orange,
                           text: model.driverInstallError ?? "ClearMic's virtual microphone isn't installed yet. It ships with ClearMic (no download) — one click installs it and macOS asks for your admin password once.") {
                    if model.canInstallVirtualMic {
                        Button("Install Virtual Microphone…") { Task { await model.installVirtualMic() } }
                            .buttonStyle(.borderedProminent)
                    }
                    Button("How…") { showVirtualMicHelp = true }
                    Button("Check Again") { model.recheckDevices() }
                }
            }
        }
        if let banner = model.banner, !model.controller.state.isRunning, model.controller.state != .missingVirtualMicrophone {
            infoBanner(icon: "exclamationmark.triangle.fill", tint: .orange, text: banner) {
                if case .waitingForDevice = model.controller.state {
                    Button("Check Again") { model.recheckDevices() }
                } else if case .failed = model.controller.state {
                    Button("Retry") { model.start() }
                }
            }
        }
        if model.permission != .authorized {
            infoBanner(icon: "mic.badge.xmark", tint: .orange,
                       text: model.permission == .notDetermined
                        ? "ClearMic needs microphone access to hear you. Your audio is processed only on this Mac."
                        : "Microphone access is off. Enable ClearMic in System Settings › Privacy & Security › Microphone.") {
                Button(model.permission == .notDetermined ? "Allow Microphone" : "Open System Settings") {
                    model.requestMicrophonePermission()
                }
            }
        }
    }

    private func infoBanner<Actions: View>(icon: String, tint: Color, text: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            actions().controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(0.25), lineWidth: 1))
    }

    // MARK: Routing

    private var routingRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.fill").foregroundStyle(.secondary)
            Picker("Microphone", selection: Binding(
                get: { model.selectedMicrophone?.uid ?? "" },
                set: { uid in if !uid.isEmpty { settings.microphoneUID = uid; model.log("Microphone set to \(model.selectedMicrophone?.name ?? uid)") } })) {
                if model.selectedMicrophone == nil {
                    Text("Select a microphone").tag("")
                }
                ForEach(model.devices.microphones) { device in
                    Text(device.displayLabel).tag(device.uid)
                }
            }
            .labelsHidden()
            .disabled(model.controller.state.isRunning || model.controller.state == .starting)
            Image(systemName: "arrow.right").foregroundStyle(.secondary).font(.caption)
            Image(systemName: "waveform.badge.mic").foregroundStyle(.secondary)
            Text(model.virtualOutput.map { "\($0.name) → virtual mic" } ?? "Virtual mic not installed")
                .font(.callout)
                .foregroundStyle(model.virtualOutput == nil ? .orange : .primary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 10) {
            Button {
                model.toggleRunning()
            } label: {
                Label(runButtonTitle, systemImage: runButtonSymbol)
                    .frame(minWidth: 118)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(model.controller.state.isRunning || model.controller.state == .starting ? .secondary : .accentColor)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)

            Button {
                settings.muted.toggle()
            } label: {
                Label(settings.muted ? "Unmute" : "Mute", systemImage: settings.muted ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .frame(minWidth: 74)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.bordered)
            .tint(settings.muted ? .orange : .secondary)
            .controlSize(.large)
            .help("Silences ClearMic's output. Hotkey: \(HotKeySpec.defaultSpec.displayString)")

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(model.controller.state == .running ? "Hotkey \(model.hotKeyDisplay)" : model.controller.state.shortLabel)
                    .font(.caption).foregroundStyle(.secondary)
                Text(String(format: "%.0f Hz → %.0f Hz", meters.metrics.captureRate, meters.metrics.outputRate))
                    .font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
    }

    private var runButtonTitle: String {
        switch model.controller.state {
        case .running: return "Stop"
        case .starting: return "Starting…"
        case .stopped, .failed: return "Start"
        case .needsPermission: return "Allow Mic"
        case .waitingForDevice: return "Waiting…"
        case .missingVirtualMicrophone: return "Start"
        }
    }

    private var runButtonSymbol: String {
        switch model.controller.state {
        case .running: return "stop.fill"
        case .starting: return "hourglass"
        default: return "play.fill"
        }
    }

    // MARK: Profile

    private var profileSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Profile").font(.headline)
                Spacer()
                if settings.isolationCustomized {
                    Text("customised").font(.caption).foregroundStyle(.orange)
                }
            }
            Picker("Profile", selection: Binding(get: { settings.profile }, set: { settings.selectProfile($0) })) {
                ForEach(ProcessingProfile.allCases) { p in
                    Text(p.displayName).tag(p)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(settings.profile.detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Meters + scope

    private var metersAndScope: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Live levels").font(.headline)
                Spacer()
                Text("In \(String(format: "%.1f", meters.metrics.inputRmsDb)) dBFS · Out \(String(format: "%.1f", meters.metrics.outputRmsDb)) dBFS")
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }
            LevelMeterView(title: "Input", rmsDb: meters.metrics.inputRmsDb, peakDb: meters.metrics.inputPeakDb,
                           tint: .secondary, clipped: meters.metrics.clippedSamples > 0)
            LevelMeterView(title: "Output", rmsDb: meters.metrics.outputRmsDb, peakDb: meters.metrics.outputPeakDb,
                           tint: .accentColor, clipped: meters.metrics.outputPeakDb >= -0.1)
            ZStack(alignment: .bottomLeading) {
                ScopeView(input: meters.inputScope, output: meters.outputScope)
                    .frame(height: 64)
                HStack(spacing: 10) {
                    Text("grey: microphone").font(.caption2).foregroundStyle(.secondary)
                    Text("colour: enhanced output").font(.caption2).foregroundStyle(Color.accentColor)
                }
                .padding(6)
            }
            HStack(spacing: 14) {
                metricChip("Speech", String(format: "%.0f%%", meters.metrics.speechProbability * 100))
                metricChip("Gate", meters.metrics.gateOpen ? "open" : "closed")
                metricChip("Clicks cut", String(format: "%.1f dB", meters.metrics.transientGainDb))
                metricChip("Leveler", String(format: "%+.1f dB", meters.metrics.levelerGainDb))
                Spacer()
                metricChip("Latency", String(format: "%.0f ms", Double(OfflineProcessor.processingLatencySamples) / 48.0))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
    }

    private func metricChip(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.system(.caption, design: .monospaced).weight(.medium))
        }
    }

    // MARK: Tuning

    private var tuningSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Isolation strength").font(.headline)
                Spacer()
                Text(String(format: "%.0f%%", settings.isolationStrength * 100))
                    .font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                Button("Reset") { settings.resetProfileDefaults() }
                    .controlSize(.small)
                    .disabled(!settings.isolationCustomized && settings.outputGainDb == 0)
                    .help("Restore the selected profile's defaults")
            }
            Slider(value: Binding(get: { settings.isolationStrength },
                                  set: { settings.setIsolationStrength($0) }), in: 0...1)
                .accessibilityLabel("Isolation strength")

            if !settings.simpleMode { moreTuning }
        }
    }

    @ViewBuilder private var moreTuning: some View {
        Group {
            HStack(spacing: 18) {
                Toggle("Keyboard & click suppression", isOn: $settings.transientSuppressionEnabled)
                Toggle("Leveler", isOn: $settings.levelerEnabled)
            }
            .toggleStyle(.checkbox)

            HStack(spacing: 18) {
                Toggle("Low Power", isOn: $settings.lowPowerMode)
                    .help("Skips neural noise removal on quiet frames to save battery")
                Toggle("Bypass processing", isOn: $settings.bypass)
                    .help("Passes the microphone through with only safety filtering")
            }
            .toggleStyle(.checkbox)

            HStack {
                Text("Output gain").font(.subheadline)
                Slider(value: Binding(get: { settings.outputGainDb }, set: { settings.outputGainDb = $0 }), in: -12...12, step: 0.5)
                    .accessibilityLabel("Output gain")
                Text(String(format: "%+.1f dB", settings.outputGainDb))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    .frame(width: 62, alignment: .trailing)
            }
        }
    }

    // MARK: Footer

    @ViewBuilder private var footer: some View {
        if settings.simpleMode {
            HStack(spacing: 8) {
                Button { showAudioTest = true } label: { Label("Test…", systemImage: "waveform.and.mic") }
                    .help("Record a few seconds and compare before/after in memory")
                Spacer()
                Button { settings.simpleMode = false } label: { Label("More controls", systemImage: "slider.horizontal.3") }
                    .help("Show live levels, tuning switches, output gain and the diagnostics buttons")
            }
            .controlSize(.regular)
        } else {
            HStack(spacing: 8) {
                Button { showAudioTest = true } label: { Label("Test…", systemImage: "waveform.and.mic") }
                    .help("Record a few seconds and compare before/after in memory")
                Button { showCalibration = true } label: { Label("Calibrate…", systemImage: "dial.medium") }
                Button { showDiagnostics = true } label: { Label("Diagnostics…", systemImage: "stethoscope") }
                Spacer()
                Button { openWindow(id: "settings") } label: { Label("Settings…", systemImage: "gearshape") }
                Button { NSApplication.shared.terminate(nil) } label: { Text("Quit") }
                    .help("Quit ClearMic (stops the audio engine)")
            }
            .controlSize(.regular)
        }
    }
}
