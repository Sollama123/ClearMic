import ClearMicCore
import SwiftUI

/// Contents of the menu bar popover: compact status, quick controls and shortcuts.
struct MenuBarView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MenuBarContent(model: model, settings: model.settings)
    }
}

private struct MenuBarContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("ClearMic").font(.headline)
                Spacer()
                StatusPill(text: model.controller.state.shortLabel, color: model.controller.state.pillColor)
            }
            Text("\(model.selectedMicrophone?.name ?? "No microphone") → \(model.virtualOutput?.name ?? "virtual microphone not installed")")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)

            HStack(spacing: 8) {
                Button(model.controller.state.isRunning ? "Stop" : "Start") { model.toggleRunning() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.controller.state == .starting)
                Button(settings.muted ? "Unmute" : "Mute") { settings.muted.toggle() }
                    .buttonStyle(.bordered)
                    .tint(settings.muted ? .orange : .secondary)
                Spacer()
                Text(HotKeySpec.defaultSpec.displayString).font(.caption).foregroundStyle(.secondary)
            }

            Divider()

            Picker("Profile", selection: Binding(get: { settings.profile }, set: { settings.selectProfile($0) })) {
                ForEach(ProcessingProfile.allCases) { p in
                    Text(p.displayName).tag(p)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()

            Toggle("Mute", isOn: Binding(get: { settings.muted }, set: { settings.muted = $0 }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .help("Hotkey: \(HotKeySpec.defaultSpec.displayString)")

            Divider()

            HStack {
                Button("Open ClearMic") {
                    showMainWindow()
                }
                Button("Settings…") { openWindow(id: "settings") }
                Button("Help…") { showMainWindow() }
                Spacer()
                Button("Quit") {
                    model.shutdown()
                    NSApplication.shared.terminate(nil)
                }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 300)
    }

    private func showMainWindow() {
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true || $0.title == "ClearMic" }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}
