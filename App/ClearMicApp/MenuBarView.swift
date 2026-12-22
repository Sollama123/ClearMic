import ClearMicCore
import SwiftUI

/// Menu bar popover: the same controls as the window, smaller.
struct MenuBarView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("ClearMic").font(.headline)
                Text(model.settings.muted ? "Muted" : model.controller.state.shortLabel)
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                PowerSwitch(model: model)
            }
            MicrophonePicker(model: model)
            StrengthPicker(model: model)
            HStack {
                MuteButton(model: model)
                Spacer()
                if model.hotKeyRegistered {
                    Text(HotKeySpec.defaultSpec.displayString).font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Button("Open ClearMic") { show("main") }
                Button("Settings…") { show("settings") }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 340)
    }

    private func show(_ id: String) {
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }
}
