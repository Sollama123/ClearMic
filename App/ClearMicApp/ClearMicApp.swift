import ClearMicCore
import SwiftUI

@main
struct ClearMicApp: App {
    @StateObject private var model = AppModel()
    @State private var showOnboarding = false
    @State private var showAudioTest = false
    @State private var showCalibration = false
    @State private var showDiagnostics = false

    var body: some Scene {
        WindowGroup("ClearMic", id: "main") {
            DashboardView(model: model,
                          showAudioTest: $showAudioTest,
                          showCalibration: $showCalibration,
                          showDiagnostics: $showDiagnostics)
                .sheet(isPresented: $showOnboarding) {
                    OnboardingView(model: model) { showOnboarding = false }
                }
                .sheet(isPresented: $showAudioTest) {
                    AudioTestView(model: model)
                }
                .sheet(isPresented: $showCalibration) {
                    CalibrationView(model: model)
                }
                .sheet(isPresented: $showDiagnostics) {
                    DiagnosticsView(model: model)
                }
                .onAppear {
                    if !model.settings.onboardingCompleted { showOnboarding = true }
                }
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Quit ClearMic") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
            CommandMenu("Engine") {
                Button(model.controller.state.isRunning ? "Stop" : "Start") { model.toggleRunning() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button(model.settings.muted ? "Unmute" : "Mute") { model.settings.muted.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
            }
        }

        Window("ClearMic Settings", id: "settings") {
            SettingsView(model: model)
                .frame(width: 460)
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarView(model: model)
        } label: {
            Image(systemName: menuBarSymbol)
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarSymbol: String {
        if model.settings.muted { return "mic.slash.fill" }
        switch model.controller.state {
        case .running: return "waveform"
        case .starting: return "mic"
        case .needsPermission, .waitingForDevice, .missingVirtualMicrophone, .failed: return "mic.badge.xmark"
        case .stopped: return "mic"
        }
    }
}
