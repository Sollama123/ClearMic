import ClearMicCore
import SwiftUI

/// Guided level check: capture ~3 s of speech metrics, then apply the calibration advisor's
/// single suggested change. Uses the same pure rules tested in CalibrationAdvisorTests.
@MainActor
final class CalibrationSession: ObservableObject {
    enum Phase: Equatable { case idle, listening, done, failed(String) }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress: Double = 0
    @Published private(set) var sample: CalibrationSample?

    private var task: Task<Void, Never>?

    func cancel() { task?.cancel(); task = nil }

    func run(metrics: @escaping () -> EngineMetrics, seconds: Double = 3.0) {
        cancel()
        guard phase != .listening else { return }
        phase = .listening
        progress = 0
        sample = nil
        let steps = Int(seconds / 0.1)
        task = Task { [weak self] in
            var inPow = 0.0, outPow = 0.0, prob = 0.0
            var frames = 0.0, count = 0, clipped: UInt64 = 0
            var firstClip: UInt64?
            for i in 0...steps {
                guard let self, !Task.isCancelled else { return }
                let m = metrics()
                if firstClip == nil { firstClip = m.clippedSamples }
                if i > 0 {
                    inPow += pow(10, m.inputRmsDb / 10)
                    outPow += pow(10, m.outputRmsDb / 10)
                    prob += m.speechProbability
                    frames += 1
                    count += 1
                }
                self.progress = Double(i) / Double(max(steps, 1))
                if m.speechProbability > 0.3 { clipped = max(clipped, m.clippedSamples - (firstClip ?? 0)) }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let self, !Task.isCancelled, count > 0 else { return }
            _ = frames
            let s = CalibrationSample(inputRmsDb: 10 * log10(max(inPow / Double(count), 1e-24)),
                                      outputRmsDb: 10 * log10(max(outPow / Double(count), 1e-24)),
                                      speechProbability: prob / Double(count),
                                      clippedSamples: clipped)
            self.sample = s
            self.phase = .done
        }
    }
}

struct CalibrationView: View {
    @ObservedObject var model: AppModel
    @StateObject private var session = CalibrationSession()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CalibrationContent(model: model, settings: model.settings, session: session, dismiss: { dismiss() })
    }
}

private struct CalibrationContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var session: CalibrationSession
    var dismiss: () -> Void

    private var advice: CalibrationAdvice? {
        session.sample.map { CalibrationAdvisor.advise(sample: $0, lowPowerMode: settings.lowPowerMode) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Calibrate Levels", systemImage: "dial.medium").font(.title3.bold())
                Spacer()
                Button("Done") { session.cancel(); dismiss() }
            }
            Divider()

            if model.controller.state != .running {
                Text("Start ClearMic first so there is live audio to measure.")
                    .font(.callout).foregroundStyle(.orange)
            }

            Text("Press Start and read this sentence aloud at your normal volume: “ClearMic is checking my microphone level so callers hear me clearly.”")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button {
                    session.run(metrics: { [weak model] in model?.controller.activeEngine?.metrics() ?? EngineMetrics() })
                } label: {
                    Label(session.phase == .listening ? "Listening…" : "Start 3-second check", systemImage: "ear")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.controller.state != .running || session.phase == .listening)
                if session.phase == .listening {
                    ProgressView(value: session.progress).frame(width: 160)
                }
            }

            if let s = session.sample, let a = advice {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: symbol(for: a.step)).foregroundStyle(tint(for: a.step))
                        Text(a.headline).font(.headline)
                    }
                    Text("Input \(String(format: "%.1f", s.inputRmsDb)) dBFS · Output \(String(format: "%.1f", s.outputRmsDb)) dBFS · Speech \(String(format: "%.0f%%", s.speechProbability * 100))\(s.clippedSamples > 0 ? " · clipping detected" : "")")
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    Text(a.detail).font(.callout).fixedSize(horizontal: false, vertical: true)
                    if abs(a.gainAdjustmentDb) >= 0.1 {
                        Button("Apply \(String(format: "%+.1f", a.gainAdjustmentDb)) dB to Output Gain") {
                            settings.outputGainDb = min(12, max(-12, settings.outputGainDb + a.gainAdjustmentDb))
                            model.log("Calibration applied \(String(format: "%+.1f", a.gainAdjustmentDb)) dB output gain")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
            }
            if case .failed(let m) = session.phase {
                Text(m).font(.callout).foregroundStyle(.red)
            }

            Spacer(minLength: 0)
            Text("The check only reads level and speech-probability numbers from the running engine; no audio is recorded or stored.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 500, height: 360, alignment: .topLeading)
        .onDisappear { session.cancel() }
    }

    private func symbol(for step: CalibrationAdvice.Step) -> String {
        switch step {
        case .speakUp, .speechNotDetected: return "person.wave.2"
        case .moveCloser: return "arrow.up.left.circle"
        case .tooLoud: return "exclamationmark.triangle.fill"
        case .lowerGain: return "speaker.slash"
        case .good: return "checkmark.seal.fill"
        }
    }

    private func tint(for step: CalibrationAdvice.Step) -> Color {
        switch step {
        case .good: return .green
        case .speakUp, .speechNotDetected, .moveCloser: return .blue
        case .tooLoud, .lowerGain: return .orange
        }
    }
}
