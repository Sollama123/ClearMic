import AppKit
import ClearMicCore
import SwiftUI

/// Swallows plain typing (no Command/Control/Option) in ClearMic's own windows. The app has no
/// editable text outside save panels; without this, AppKit answers unhandled keyDown events with
/// the system alert beep on every keystroke. Navigation/activation keys and every shortcut pass.
final class UnhandledKeyBeepSilencer {
    private static var monitor: Any?
    @MainActor static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            let hasShortcut = !event.modifierFlags.intersection([.command, .control, .option]).isEmpty
            let isEditingText: Bool
            if let r = NSApp.keyWindow?.firstResponder, r is NSTextView || r is NSTextField {
                isEditingText = true
            } else {
                isEditingText = false
            }
            return KeyEventFilter.shouldSwallow(
                keyCode: event.keyCode,
                hasShortcutModifier: hasShortcut,
                isEditingText: isEditingText
            ) ? nil : event
        }
    }
}

final class ClearMicAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UnhandledKeyBeepSilencer.install()
    }
}

@main
struct ClearMicApp: App {
    @NSApplicationDelegateAdaptor(ClearMicAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @State private var showAudioTest = false

    var body: some Scene {
        Window("ClearMic", id: "main") {
            DashboardView(model: model, showAudioTest: $showAudioTest)
                .sheet(isPresented: $showAudioTest) { AudioTestView(model: model) }
                .onAppear { model.onLaunch() }
        }
        .windowResizability(.contentSize)
        .commands {
            SettingsCommands()
            CommandMenu("Microphone") {
                Button(model.controller.state.isOnOrStarting ? "Turn ClearMic Off" : "Turn ClearMic On") { model.toggleRunning() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button(model.settings.muted ? "Unmute" : "Mute") { model.settings.muted.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
            }
        }

        Window("ClearMic Settings", id: "settings") {
            SettingsView(model: model)
                .frame(width: 480, height: 640)
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarView(model: model)
        } label: {
            Image(systemName: menuBarSymbol)
                .accessibilityLabel("ClearMic: \(model.settings.muted ? "Muted" : model.controller.state.shortLabel)")
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarSymbol: String {
        if model.settings.muted { return "mic.slash.fill" }
        switch model.controller.state {
        case .running: return "waveform"
        case .starting, .stopped: return "mic"
        case .needsPermission, .waitingForDevice, .missingVirtualMicrophone, .failed: return "mic.badge.xmark"
        }
    }
}

/// Puts Settings where Mac users look for it (app menu, Command-comma).
private struct SettingsCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { openWindow(id: "settings") }
                .keyboardShortcut(",")
        }
    }
}
