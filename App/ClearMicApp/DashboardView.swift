import ClearMicCore
import SwiftUI

/// The one window: on/off, what needs doing, microphone, strength, levels, and where to pick
/// ClearMic in the call app. Everything else lives in Settings.
struct DashboardView: View {
    @ObservedObject var model: AppModel
    @Binding var showAudioTest: Bool
    @Environment(\.openWindow) private var openWindow
    @State private var showCallHelp = false

    private var settings: AppSettings { model.settings }
    private var state: EngineState { model.controller.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            notice
            VStack(alignment: .leading, spacing: 12) {
                MicrophonePicker(model: model)
                StrengthPicker(model: model)
            }
            LevelsView(meters: model.meters, active: state == .running)
            Divider()
            callAppRow
            HStack(spacing: 8) {
                MuteButton(model: model)
                Button("Test My Voice…") { showAudioTest = true }
                    .disabled(state != .running)
                    .help(state == .running ? "Record a few seconds and compare before and after" : "Turn ClearMic on first")
                Spacer()
                Button {
                    openWindow(id: "settings")
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $showCallHelp) { CallAppHelpView(deviceName: model.virtualOutput?.name ?? "ClearMic Virtual Mic") { showCallHelp = false } }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.title2.weight(.semibold))
                Text(subheadline).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            PowerSwitch(model: model)
                .controlSize(.large)
        }
    }

    private var headline: String {
        switch state {
        case .running: return settings.muted ? "Muted" : settings.bypass ? "On, not filtering" : "ClearMic is on"
        case .starting: return "Starting…"
        case .waitingForDevice: return "Waiting for your microphone"
        default: return "ClearMic is off"
        }
    }

    private var subheadline: String {
        guard state == .running else { return "Noise is not being removed." }
        if settings.muted { return "Callers hear nothing until you unmute." }
        if settings.bypass { return "Callers hear your microphone as it is." }
        return "Callers hear your voice with the noise turned down."
    }

    // MARK: The one thing that needs attention

    @ViewBuilder private var notice: some View {
        if model.permission != .authorized {
            Notice(title: "Allow microphone access",
                   text: model.permission == .notDetermined
                       ? "ClearMic needs to hear you to clean the sound. Audio never leaves this Mac."
                       : "Turn ClearMic on in System Settings › Privacy & Security › Microphone, then come back here.") {
                Button(model.permission == .notDetermined ? "Allow Microphone" : "Open System Settings") {
                    model.requestMicrophonePermission()
                }
                .buttonStyle(.borderedProminent)
            }
        } else if model.virtualOutput == nil {
            Notice(title: "Install the ClearMic virtual microphone",
                   text: model.driverError
                       ?? "Call apps hear you through it. ClearMic copies its own audio driver (included, nothing downloaded) into /Library/Audio/Plug-Ins/HAL and restarts Mac audio. macOS asks for your admin password. You can remove it in Settings.") {
                if model.changingDriver {
                    ProgressView().controlSize(.small)
                    Text("Waiting for macOS…").font(.callout).foregroundStyle(.secondary)
                } else {
                    Button("Install…") { Task { await model.installVirtualMic() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canInstallVirtualMic)
                    Button("Check Again") { model.recheckDevices() }
                }
            }
        } else if case .waitingForDevice(let message) = state {
            Notice(title: "Microphone disconnected", text: message) {
                Button("Check Again") { model.recheckDevices() }
            }
        } else if case .failed(let message) = state {
            Notice(title: "ClearMic couldn't start", text: message) {
                Button("Try Again") { model.start() }.buttonStyle(.borderedProminent)
            }
        } else if settings.bypass {
            Notice(title: "Noise removal is bypassed", text: "You switched this on in Settings.") {
                Button("Remove Noise Again") { settings.bypass = false }
            }
        }
    }

    private var callAppRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("In Zoom, Meet or Teams, choose **\(model.virtualOutput?.name ?? "ClearMic Virtual Mic")** as your microphone.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Show Me How…") { showCallHelp = true }
                .controlSize(.small)
        }
    }
}

// MARK: - Controls shared with the menu bar

struct PowerSwitch: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Toggle("ClearMic", isOn: Binding(get: { model.controller.state.isOnOrStarting },
                                         set: { $0 ? model.start() : model.stop() }))
            .toggleStyle(.switch)
            .labelsHidden()
            .disabled(model.permission != .authorized || model.virtualOutput == nil)
            .accessibilityLabel("ClearMic noise removal")
    }
}

struct MicrophonePicker: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Picker("Microphone", selection: Binding(
            get: { model.selectedMicrophone?.uid ?? "" },
            set: { uid in if !uid.isEmpty { model.settings.microphoneUID = uid } })) {
            if model.selectedMicrophone == nil { Text("Choose a microphone").tag("") }
            ForEach(model.devices.microphones) { Text($0.name).tag($0.uid) }
        }
    }
}

struct StrengthPicker: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Noise removal", selection: Binding(get: { model.settings.profile },
                                                       set: { model.settings.selectProfile($0) })) {
                ForEach(ProcessingProfile.strengths) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(model.settings.isolationCustomized
                 ? "Custom amount (\(Int((model.settings.isolationStrength * 100).rounded())) %) set in Settings."
                 : model.settings.profile.detail)
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct MuteButton: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Button {
            model.settings.muted.toggle()
        } label: {
            Label(model.settings.muted ? "Unmute" : "Mute", systemImage: model.settings.muted ? "mic.slash.fill" : "mic.fill")
                .frame(minWidth: 70)
        }
        .tint(model.settings.muted ? .orange : nil)
        .help(model.hotKeyRegistered ? "Mute from any app with \(HotKeySpec.defaultSpec.displayString)" : "Mute what callers hear")
    }
}

/// A single inline message with its fix.
struct Notice<Actions: View>: View {
    let title: String
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .symbolRenderingMode(.multicolor)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) { actions }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }
}

struct CallAppHelpView: View {
    var deviceName = "ClearMic Virtual Mic"
    var dismiss: () -> Void

    private let steps: [(String, String)] = [
        ("Zoom", "Settings › Audio › Microphone"),
        ("Google Meet", "More options › Settings › Audio › Microphone"),
        ("Microsoft Teams", "Settings › Devices › Microphone"),
        ("Discord", "User Settings › Voice & Video › Input Device"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose ClearMic in your call app").font(.title3.weight(.semibold))
            Text("Pick **\(deviceName)** as the microphone. Leave the speaker set to your headphones or speakers, and leave ClearMic running during the call.")
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(steps, id: \.0) { app, path in
                    GridRow {
                        Text(app).fontWeight(.medium)
                        Text(path).foregroundStyle(.secondary)
                    }
                }
            }
            Text("Menu names can change between versions. If your voice sounds thin or cuts out, turn off the call app's own noise suppression so it is not applied twice.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done", action: dismiss).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
