import ClearMicCore
import SwiftUI

/// First-run setup: welcome, virtual microphone, permission, choose your setup.
struct OnboardingView: View {
    @ObservedObject var model: AppModel
    var onFinish: () -> Void
    @State private var step = 0

    private let steps = 4

    var body: some View {
        OnboardingContent(model: model, settings: model.settings, step: $step, steps: steps, onFinish: onFinish)
    }
}

private struct OnboardingContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @Binding var step: Int
    let steps: Int
    var onFinish: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "waveform.circle.fill").font(.system(size: 28)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title2.bold())
                    Text("Step \(step + 1) of \(steps)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            Group {
                switch step {
                case 0: welcome
                case 1: virtualMic
                case 2: permission
                default: chooseSetup
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: 210, alignment: .topLeading)
            Divider()
            HStack {
                if step > 0 { Button("Back") { step -= 1 } }
                Spacer()
                Button(step == steps - 1 ? "Finish" : "Continue") {
                    if step < steps - 1 { step += 1 } else { finish() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(step == 1 && model.virtualOutput == nil)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private var title: String {
        switch step {
        case 0: return "Meet ClearMic"
        case 1: return "Install ClearMic's virtual microphone"
        case 2: return "Allow microphone access"
        default: return "Choose your setup"
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ClearMic cleans up your microphone in real time: keyboard typing, mouse clicks, fan and desk noise are reduced while your voice stays natural.")
            Text("Calls apps read ClearMic's virtual microphone, so every meeting app gets the enhanced voice without extra configuration inside the app.")
                .foregroundStyle(.secondary)
            Label("Audio never leaves your Mac. No accounts, no cloud, no telemetry.", systemImage: "lock.shield")
                .font(.callout)
            Label("Typing while speaking is the first thing we tune for — try the Teaching profile for live classes and demos.", systemImage: "keyboard")
                .font(.callout)
        }
    }

    private var virtualMic: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ClearMic ships its own virtual microphone driver (no download, nothing from third parties). It needs a one-time admin install because macOS only loads virtual audio devices from a system folder.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Image(systemName: model.virtualOutput == nil ? "xmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(model.virtualOutput == nil ? .orange : .green)
                Text(model.virtualOutput.map { "Virtual microphone: \($0.name)" + (model.isOwnVirtualMic ? " (ClearMic's driver)" : " (BlackHole fallback)") }
                     ?? "Virtual microphone: not installed yet")
                    .font(.callout.weight(.medium))
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(AppModel.virtualMicInstallSteps.prefix(4).enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).").font(.callout.monospacedDigit().weight(.semibold)).frame(width: 18, alignment: .trailing)
                        Text(step).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack {
                Button("Check Again") { model.recheckDevices() }
                if model.virtualOutput == nil {
                    Text("The installer is “Install Virtual Mic.command” in the ClearMic release folder, or Scripts/install-driver.sh in the source folder.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("macOS requires your permission before any app can read the microphone. Audio is read only to process it for your calls.")
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Image(systemName: model.permission == .authorized ? "checkmark.circle.fill" : "mic.fill")
                    .foregroundStyle(model.permission == .authorized ? .green : .orange)
                Text(permissionText).font(.callout.weight(.medium))
            }
            Button(model.permission == .notDetermined ? "Allow Microphone…" : "Open System Settings") {
                model.requestMicrophonePermission()
            }
            Text("If macOS shows a system prompt, choose Allow.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var permissionText: String {
        switch model.permission {
        case .authorized: return "Microphone access granted"
        case .notDetermined: return "Microphone access not requested yet"
        case .denied, .restricted: return "Microphone access is off — enable ClearMic in System Settings"
        case .unknown: return "Microphone access status unknown"
        }
    }

    private var chooseSetup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Microphone", selection: Binding(
                get: { model.selectedMicrophone?.uid ?? "" },
                set: { uid in if !uid.isEmpty { settings.microphoneUID = uid } })) {
                if model.selectedMicrophone == nil { Text("Select a microphone").tag("") }
                ForEach(model.devices.microphones) { d in Text(d.displayLabel).tag(d.uid) }
            }
            Picker("Profile", selection: Binding(get: { settings.profile }, set: { settings.selectProfile($0) })) {
                ForEach(ProcessingProfile.allCases) { p in Text(p.displayName).tag(p) }
            }
            Text(settings.profile.detail).font(.caption).foregroundStyle(.secondary)
            Text("In your meeting app, choose “ClearMic Virtual Mic” (or “BlackHole 2ch”, if that is what you use) as the microphone. In System Settings › Sound, keep your speakers or headphones as the output so you can hear the call.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func finish() {
        settings.onboardingCompleted = true
        model.log("Onboarding completed")
        onFinish()
        if model.virtualOutput != nil && model.permission == .authorized { model.start() }
    }
}
