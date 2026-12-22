import AVFoundation
import AppKit
import ClearMicCore
import SwiftUI

/// In-memory before/after comparison. Nothing is written to disk unless the user explicitly
/// clicks Export; playback goes to the default output device and pauses ClearMic's output
/// (auto-mute) so the test cannot loop back through the virtual microphone.
@MainActor
final class TestSession: NSObject, ObservableObject, AVAudioPlayerDelegate {
    enum Phase: Equatable {
        case idle
        case recording
        case playing(label: String)
        case ready
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress: Double = 0    // 0…1 while recording
    @Published private(set) var original: [Float] = []
    @Published private(set) var processed: [Float] = []
    @Published private(set) var sampleRate = 48000

    private var player: AVAudioPlayer?
    private var task: Task<Void, Never>?

    static var capacitySeconds: Int { DSPEngineHandle.recordingCapacity / 48000 }

    func reset() {
        task?.cancel(); task = nil
        player?.stop(); player = nil
        original = []
        processed = []
        progress = 0
        phase = .idle
    }

    func record(engine: RunningEngine, seconds: Int) {
        guard case .recording = phase else {
            startRecording(engine: engine, seconds: seconds)
            return
        }
    }

    private func startRecording(engine: RunningEngine, seconds: Int) {
        player?.stop(); player = nil
        let seconds = min(max(seconds, 3), Self.capacitySeconds)
        phase = .recording
        progress = 0
        engine.recordingClear()
        engine.recordingStart()
        let target = seconds * 48000
        // The engine is replaced if devices change mid-recording; never wait for it forever.
        let deadline = Date().addingTimeInterval(Double(seconds) + 3)
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 80_000_000)
                guard let self, !Task.isCancelled else { return }
                let frames = engine.recordingFrames
                self.progress = min(1, Double(frames) / Double(target))
                if frames >= target || Date() > deadline { break }
            }
            guard let self, !Task.isCancelled else { return }
            engine.recordingStop()
            let copy = engine.recordingCopy()
            self.original = copy.original
            self.processed = copy.processed
            if copy.processed.isEmpty {
                self.phase = .failed("No audio was recorded. Check that ClearMic is on, then try again.")
            } else {
                self.phase = .ready
            }
        }
    }

    /// Plays one of the two buffers through the default output device.
    func play(_ which: Which) {
        guard case .playing = phase else { return playNow(which) }
        stopPlayback()
    }

    enum Which: String { case original = "Original", processed = "Cleaned" }

    private func playNow(_ which: Which) {
        let samples = which == .original ? original : processed
        guard !samples.isEmpty else { return }
        let data = WAVEncoder.encodeNormalized(samples: samples, sampleRate: sampleRate)
        do {
            let p = try AVAudioPlayer(data: data)
            p.delegate = self
            p.prepareToPlay()
            player = p
            phase = .playing(label: which.rawValue)
            p.play()
        } catch {
            phase = .failed("Could not play the test recording: \(error.localizedDescription)")
        }
    }

    func stopPlayback() {
        player?.stop()
        player = nil
        if !processed.isEmpty || !original.isEmpty {
            if case .playing = phase { phase = .ready }
        } else {
            phase = .idle
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.player = nil
            if case .playing = self.phase { self.phase = .ready }
        }
    }

    /// Writes the chosen buffer to a user-selected file (explicit export only).
    func export(_ which: Which) {
        let samples = which == .original ? original : processed
        guard !samples.isEmpty, let url = Self.savePanelURL(defaultName: "ClearMic-\(which.rawValue.lowercased()).wav") else { return }
        do {
            try WAVEncoder.encodeNormalized(samples: samples, sampleRate: sampleRate).write(to: url, options: .atomic)
        } catch {
            phase = .failed("Export failed: \(error.localizedDescription)")
        }
    }

    static func savePanelURL(defaultName: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [.wav]
        panel.canCreateDirectories = true
        panel.title = "Export test recording"
        panel.message = "The exported WAV is written only where you choose."
        return panel.runModal() == .OK ? panel.url : nil
    }
}

struct AudioTestView: View {
    @ObservedObject var model: AppModel
    @StateObject private var session = TestSession()
    @Environment(\.dismiss) private var dismiss

    private var duration: Int { min(model.settings.testRecordingSeconds, TestSession.capacitySeconds) }

    var body: some View {
        AudioTestContent(model: model, settings: model.settings, session: session, duration: duration, dismiss: { dismiss() })
    }
}

private struct AudioTestContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var session: TestSession
    let duration: Int
    var dismiss: () -> Void
    @State private var outputWarning: String?
    /// True only while this window muted ClearMic for playback; the unmute restores exactly that.
    @State private var autoMuted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Test My Voice").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { stopAndClose() }
            }
            Divider()

            if model.controller.state != .running {
                notice("Turn ClearMic on first.", tint: .orange)
            }
            if model.devices.isDefaultOutputVirtual {
                notice("Your Mac's sound output is a virtual device. Choose speakers or headphones in System Settings › Sound to hear the playback.", tint: .orange)
            }

            Text("Talk and type for \(duration) seconds, then play both versions. Callers hear nothing while a version plays.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            switch session.phase {
            case .recording:
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: session.progress)
                    Text("Recording… speak normally and type a few words. \(Int(session.progress * Double(duration)))s / \(duration)s")
                        .font(.caption).foregroundStyle(.secondary)
                }
            default:
                HStack(spacing: 8) {
                    Button {
                        guard let engine = model.controller.activeEngine else {
                            outputWarning = "Turn ClearMic on first."
                            return
                        }
                        outputWarning = nil
                        session.record(engine: engine, seconds: duration)
                    } label: {
                        Label("Record \(duration)s", systemImage: "record.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.controller.state != .running)

                    Button("Play Original") { play(.original) }
                        .disabled(session.original.isEmpty)
                    Button("Play Cleaned") { play(.processed) }
                        .disabled(session.processed.isEmpty)
                    Spacer()
                    Button("Save Original…") { session.export(.original) }.disabled(session.original.isEmpty)
                    Button("Save Cleaned…") { session.export(.processed) }.disabled(session.processed.isEmpty)
                }
                .controlSize(.regular)
            }

            if let outputWarning { notice(outputWarning, tint: .orange) }
            if case .failed(let message) = session.phase { notice(message, tint: .red) }

            if !session.original.isEmpty, !session.processed.isEmpty {
                ScopeView(input: session.original, output: session.processed)
                    .frame(height: 70)
            }

            if case .playing(let label) = session.phase {
                notice("Playing \(label.lowercased()) version.", tint: .accentColor)
            }

            Spacer(minLength: 0)
            Text("The recording stays in memory and is discarded when you close this. It is saved only if you export it.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 600, height: 340)
        .onDisappear {
            restoreAutoMute()
            session.reset()
        }
        // Auto-mute belongs to playback only: recording must stay unmuted so the live output and
        // the enhanced take are real, and the unmute runs however playback or the window ends
        // (finished, stopped, window closed, Done, app switched away).
        .onChange(of: session.phase) { phase in
            switch phase {
            case .playing:
                if !settings.muted {
                    settings.muted = true
                    autoMuted = true
                    model.log("Auto-muted ClearMic during test playback")
                }
            default:
                restoreAutoMute()
            }
        }
    }

    private func restoreAutoMute() {
        guard autoMuted else { return }
        autoMuted = false
        settings.muted = false
        model.log("Unmuted after Audio Test playback")
    }

    private func notice(_ text: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill").foregroundStyle(tint)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.1)))
    }

    private func play(_ which: TestSession.Which) {
        guard !model.devices.isDefaultOutputVirtual else {
            outputWarning = "Playback is disabled because the system output is a virtual device."
            return
        }
        outputWarning = nil
        session.play(which)
    }

    private func stopAndClose() {
        session.reset()
        restoreAutoMute()
        dismiss()
    }
}
