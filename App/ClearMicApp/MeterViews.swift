import ClearMicCore
import SwiftUI

/// The two level bars: what the microphone hears and what the call hears.
struct LevelsView: View {
    @ObservedObject var meters: MeterStore
    let active: Bool

    var body: some View {
        VStack(spacing: 6) {
            LevelBar(title: "Your mic", db: meters.levels.inputDb, tint: .secondary, active: active)
            LevelBar(title: "Call hears", db: meters.levels.outputDb, tint: .accentColor, active: active)
        }
    }
}

private struct LevelBar: View {
    let title: String
    let db: Double
    let tint: Color
    let active: Bool

    private var fraction: Double { active ? (db + 60) / 60 : 0 }

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.callout).foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(tint).frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) level")
        .accessibilityValue(!active ? "off" : db <= -60 ? "silent" : "\(Int(db)) decibels")
    }
}

/// Static before/after waveform used by the voice test.
struct ScopeView: View {
    let input: [Float]
    let output: [Float]

    var body: some View {
        Canvas { context, size in
            draw(input, in: &context, size: size, color: Color.secondary.opacity(0.55))
            draw(output, in: &context, size: size, color: Color.accentColor)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        .accessibilityLabel("Waveforms: your microphone in grey, the cleaned version in colour")
    }

    /// One vertical min-to-max line per point, so short clicks stay visible.
    private func draw(_ samples: [Float], in context: inout GraphicsContext, size: CGSize, color: Color) {
        let columns = Int(size.width)
        guard columns > 0, samples.count >= columns else { return }
        let mid = size.height / 2
        let amp = size.height * 0.46
        var path = Path()
        for x in 0..<columns {
            let slice = samples[(x * samples.count / columns)..<((x + 1) * samples.count / columns)]
            let lo = max(-1, slice.min() ?? 0), hi = min(1, slice.max() ?? 0)
            path.move(to: CGPoint(x: Double(x), y: mid - Double(hi) * amp))
            path.addLine(to: CGPoint(x: Double(x), y: mid - Double(lo) * amp + 0.5))
        }
        context.stroke(path, with: .color(color), lineWidth: 1)
    }
}

extension EngineState {
    var shortLabel: String {
        switch self {
        case .stopped: return "Off"
        case .starting: return "Starting…"
        case .running: return "On"
        case .needsPermission: return "Needs microphone access"
        case .waitingForDevice: return "Microphone disconnected"
        case .missingVirtualMicrophone: return "Setup needed"
        case .failed: return "Couldn't start"
        }
    }

    /// Waiting counts as on: ClearMic resumes by itself, so the switch must be able to stop it.
    var isOnOrStarting: Bool {
        if case .waitingForDevice = self { return true }
        return self == .running || self == .starting
    }
}
