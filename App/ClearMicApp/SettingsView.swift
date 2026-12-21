import ClearMicCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SettingsContent(model: model, settings: model.settings)
    }
}

private struct SettingsContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @State private var launchAtLoginOn = LaunchAtLogin.isEnabled
    @State private var launchError: String?

    var body: some View {
        Form {
            Section("Audio") {
                Picker("Microphone", selection: Binding(
                    get: { model.selectedMicrophone?.uid ?? "" },
                    set: { uid in if !uid.isEmpty { settings.microphoneUID = uid } })) {
                    if model.selectedMicrophone == nil { Text("Select a microphone").tag("") }
                    ForEach(model.devices.microphones) { d in Text(d.displayLabel).tag(d.uid) }
                }
                .disabled(model.controller.state.isRunning || model.controller.state == .starting)
                LabeledContent("Virtual microphone") {
                    Text(model.virtualOutput.map { "\($0.name) (\(Int($0.nominalSampleRate)) Hz)" + (model.isOwnVirtualMic ? "" : " — fallback") } ?? "Not installed — press Install Virtual Microphone… on the dashboard, then Check Again")
                        .foregroundStyle(model.virtualOutput == nil ? .orange : .primary)
                }
                LabeledContent("Default output") {
                    Text(model.devices.defaultOutputDevice?.name ?? "—")
                }
                if model.devices.isDefaultOutputVirtual {
                    Text("Your system output is a virtual device. Set it to your speakers or headphones so you can hear test playback.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }

            Section("Processing") {
                Picker("Profile", selection: Binding(get: { settings.profile }, set: { settings.selectProfile($0) })) {
                    ForEach(ProcessingProfile.allCases) { p in Text(p.displayName).tag(p) }
                }
                Toggle("Keyboard & click suppression", isOn: $settings.transientSuppressionEnabled)
                Toggle("Leveler", isOn: $settings.levelerEnabled)
                Toggle("Low Power mode", isOn: $settings.lowPowerMode)
                Toggle("Bypass processing", isOn: $settings.bypass)
                LabeledContent("Transient depth") {
                    Text(String(format: "%.0f dB", settings.effectiveConfig.transientDepthDb))
                        .font(.system(.body, design: .monospaced))
                }
            }

            Section("General") {
                Toggle("Simple interface", isOn: $settings.simpleMode)
                    .help("Shows only status, routing, Start/Mute, profile and isolation. Turn off for live meters, tuning switches and extra buttons.")
                Text("Simple hides the live meters, the tuning switches, output gain and the extra buttons. The menu bar and these settings stay available in both modes.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Enable mute hotkey (\(HotKeySpec.defaultSpec.displayString))", isOn: $settings.hotkeyEnabled)
                if settings.hotkeyEnabled && !model.hotKeyRegistered {
                    Text("The hotkey could not be registered — another app may already use it.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Toggle("Reduce meter refresh rate (saves battery)", isOn: $settings.meterRefreshReduced)
                Picker("Test recording length", selection: $settings.testRecordingSeconds) {
                    ForEach([3, 5, 8, 12, 20], id: \.self) { s in Text("\(s) seconds").tag(s) }
                }
            }

            Section("Startup") {
                Toggle("Launch ClearMic at login", isOn: $launchAtLoginOn)
                    .onChange(of: launchAtLoginOn) { newValue in
                        do {
                            try LaunchAtLogin.setEnabled(newValue)
                            launchError = nil
                            model.log("Launch at login \(newValue ? "enabled" : "disabled")")
                        } catch {
                            launchError = error.localizedDescription
                            launchAtLoginOn = LaunchAtLogin.isEnabled
                        }
                    }
                LabeledContent("Status") { Text(LaunchAtLogin.status.rawValue) }
                if let launchError {
                    Text(launchError).font(.caption).foregroundStyle(.orange)
                }
            }

            Section("Privacy") {
                Text("ClearMic processes audio only on this Mac. No cloud, no accounts, no telemetry, no recordings on disk. Test recordings stay in memory and are discarded when you leave the test window.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Open Privacy & Microphone settings") { model.openMicrophonePrivacySettings() }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }
}
