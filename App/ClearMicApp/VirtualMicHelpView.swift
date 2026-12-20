import ClearMicCore
import SwiftUI

/// Explains the one-time install of ClearMic's own virtual microphone driver. There is no
/// download link: the driver source and the installer ship with ClearMic.
struct VirtualMicHelpView: View {
    @ObservedObject var model: AppModel
    var dismiss: () -> Void

    var body: some View {
        HelpContent(model: model, settings: model.settings, dismiss: dismiss)
    }
}

private struct HelpContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    var dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Set Up the Virtual Microphone", systemImage: "mic.badge.plus").font(.title3.bold())
                Spacer()
                Button("Done") { dismiss() }
            }
            Divider()
            Text("ClearMic includes its own virtual microphone driver inside the app (Driver/ in the source tree). Nothing is downloaded from the internet — the driver just has to be copied into a system folder once, which ClearMic does for you after the standard macOS admin prompt.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(AppModel.virtualMicInstallSteps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).").font(.callout.monospacedDigit().weight(.semibold)).frame(width: 18, alignment: .trailing)
                        Text(step).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack(spacing: 8) {
                Image(systemName: model.virtualOutput == nil ? "xmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(model.virtualOutput == nil ? .orange : .green)
                Text(model.virtualOutput.map { "Current virtual microphone: \($0.name)" + (model.isOwnVirtualMic ? " (ClearMic's own driver)" : " (BlackHole fallback)") }
                     ?? "Current virtual microphone: not installed")
                    .font(.callout.weight(.medium))
                Spacer()
                Button("Check Again") { model.recheckDevices() }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            Text("Already have BlackHole 2ch? ClearMic uses it as a fallback when its own driver is not installed — nothing else to do.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(width: 520, height: 420, alignment: .topLeading)
    }
}
