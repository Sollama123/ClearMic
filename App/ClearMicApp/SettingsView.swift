import ClearMicCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var launchAtLoginOn = LaunchAtLogin.isEnabled
    @State private var launchError: String?
    @State private var confirmRemove = false
    @State private var showDiagnostics = false

    private var settings: AppSettings { model.settings }

    private func binding<T>(_ key: ReferenceWritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: key] }, set: { model.settings[keyPath: key] = $0 })
    }

    var body: some View {
        Form {
            Section("Sound") {
                LabeledContent("Noise removal amount") {
                    HStack {
                        Slider(value: Binding(get: { settings.isolationStrength },
                                              set: { settings.setIsolationStrength($0) }), in: 0...1)
                            .accessibilityLabel("Noise removal amount")
                        Text("\(Int((settings.isolationStrength * 100).rounded())) %")
                            .monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                Toggle("Soften keyboard and mouse clicks", isOn: binding(\.transientSuppressionEnabled))
                Toggle("Keep my voice at a steady volume", isOn: binding(\.levelerEnabled))
                LabeledContent("Output volume") {
                    HStack {
                        Slider(value: binding(\.outputGainDb), in: -12...12, step: 1)
                            .accessibilityLabel("Output volume in decibels")
                        Text(String(format: "%+.0f dB", settings.outputGainDb))
                            .monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                Toggle("Save battery: pause noise removal in silence", isOn: binding(\.lowPowerMode))
                Toggle("Bypass noise removal (until ClearMic is reopened)", isOn: binding(\.bypass))
                Button("Restore \(settings.profile.displayName) Defaults") { settings.resetProfileDefaults() }
            }

            Section("General") {
                Toggle("Mute from any app with \(HotKeySpec.defaultSpec.displayString)", isOn: binding(\.hotkeyEnabled))
                if settings.hotkeyEnabled && !model.hotKeyRegistered {
                    Text("This shortcut is taken by another app.").font(.caption).foregroundStyle(.orange)
                }
                Toggle("Open ClearMic at login", isOn: $launchAtLoginOn)
                    .onChange(of: launchAtLoginOn) { newValue in
                        guard newValue != LaunchAtLogin.isEnabled else { return }
                        do {
                            try LaunchAtLogin.setEnabled(newValue)
                            launchError = nil
                        } catch {
                            launchError = error.localizedDescription
                            launchAtLoginOn = LaunchAtLogin.isEnabled
                        }
                    }
                if let launchError {
                    Text(launchError).font(.caption).foregroundStyle(.orange)
                }
            }

            Section("Virtual microphone") {
                LabeledContent("Status") {
                    Text(model.virtualOutput.map { model.isOwnVirtualMic ? "Installed" : "Using \($0.name)" } ?? "Not installed")
                }
                if let error = model.driverError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    if model.isOwnVirtualMic {
                        Button("Remove…") { confirmRemove = true }.disabled(model.changingDriver)
                    } else {
                        Button("Install…") { Task { await model.installVirtualMic() } }
                            .disabled(model.changingDriver || !model.canInstallVirtualMic)
                    }
                    Button("Check Again") { model.recheckDevices() }
                }
            }

            Section("Privacy and support") {
                Text("Audio is processed only on this Mac. No accounts, no network, no telemetry. Test recordings stay in memory.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Microphone Privacy Settings") { model.openMicrophonePrivacySettings() }
                    Button("Diagnostics…") { showDiagnostics = true }
                    Spacer()
                    Text("Version \(SystemInfo.appVersion)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Remove the ClearMic virtual microphone?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { Task { await model.removeVirtualMic() } }
        } message: {
            Text("ClearMic turns off, call apps lose this microphone, and Mac audio restarts. macOS asks for your admin password. You can install it again at any time.")
        }
        .sheet(isPresented: $showDiagnostics) { DiagnosticsView(model: model) }
    }
}
