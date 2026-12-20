import AppKit
import ClearMicCore
import SwiftUI

/// Shows the plain-text diagnostics report (no audio, no identifiers beyond local device names)
/// with Copy and Save. Refreshes from live state on open and on demand.
struct DiagnosticsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var report = ""
    @State private var savedNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Diagnostics", systemImage: "stethoscope").font(.title3.bold())
                Spacer()
                Button("Refresh") { refresh() }
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report, forType: .string)
                    savedNote = "Copied to the clipboard."
                }
                Button("Save…") { save() }
                Button("Done") { dismiss() }
            }
            Divider()
            ScrollView {
                Text(report)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            if let savedNote {
                Text(savedNote).font(.caption).foregroundStyle(.secondary)
            }
            Text("The report lists device names, settings and counters only. It never includes audio or speech content.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 640, height: 520)
        .onAppear { refresh() }
    }

    private func refresh() {
        model.controller.refreshMetrics()
        report = model.diagnosticsReport()
        savedNote = nil
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ClearMic-Diagnostics.txt"
        panel.allowedContentTypes = [.plainText]
        panel.title = "Save diagnostics report"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try report.write(to: url, atomically: true, encoding: .utf8)
                savedNote = "Saved to \(url.lastPathComponent)."
            } catch {
                savedNote = "Could not save: \(error.localizedDescription)"
            }
        }
    }
}
