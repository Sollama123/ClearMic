import ClearMicCore
import SwiftUI

/// Horizontal level meter in dBFS (-60 … 0) with a peak marker and a clip light.
struct LevelMeterView: View {
    let title: String
    let rmsDb: Double
    let peakDb: Double
    var tint: Color = .accentColor
    var clipped: Bool = false

    private let floorDb = -60.0

    private func fraction(_ db: Double) -> Double {
        guard db.isFinite else { return 0 }
        return min(max((db - floorDb) / (0 - floorDb), 0), 1)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(LinearGradient(colors: [tint.opacity(0.75), tint],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(2, geo.size.width * fraction(rmsDb)))
                        .animation(.linear(duration: 0.05), value: rmsDb)
                    // Peak marker
                    Rectangle()
                        .fill(Color.primary.opacity(0.55))
                        .frame(width: 2)
                        .offset(x: max(0, min(geo.size.width - 2, geo.size.width * fraction(peakDb) - 1)))
                        .animation(.linear(duration: 0.08), value: peakDb)
                }
            }
            .frame(height: 10)
            Text(Self.format(rmsDb))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(clipped ? .red : .secondary)
                .frame(width: 62, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) level \(Self.format(rmsDb)) decibels full scale")
    }

    static func format(_ db: Double) -> String {
        guard db.isFinite, db > -119 else { return "silent" }
        return String(format: "%.1f dB", db)
    }
}

/// Compact input/output waveform scope drawn from the engine's scope ring buffers.
struct ScopeView: View {
    let input: [Float]
    let output: [Float]

    var body: some View {
        Canvas { context, size in
            let mid = size.height / 2
            let line = Path { p in
                p.move(to: CGPoint(x: 0, y: mid))
                p.addLine(to: CGPoint(x: size.width, y: mid))
            }
            context.stroke(line, with: .color(Color.primary.opacity(0.08)), lineWidth: 1)
            draw(input, in: &context, size: size, color: Color.secondary.opacity(0.55), gain: 1.0)
            draw(output, in: &context, size: size, color: Color.accentColor, gain: 1.0)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Live waveform scope: input in grey, processed output in accent colour")
    }

    private func draw(_ samples: [Float], in context: inout GraphicsContext, size: CGSize, color: Color, gain: Float) {
        guard samples.count > 1 else { return }
        let mid = size.height / 2
        let amp: CGFloat = size.height * 0.46
        let step = CGFloat(samples.count - 1) / max(1, size.width)
        var path = Path()
        var started = false
        var x: CGFloat = 0
        while x <= size.width {
            let idx = min(samples.count - 1, Int(x * step))
            let v = max(-1, min(1, samples[idx] * gain))
            let point = CGPoint(x: x, y: mid - CGFloat(v) * amp)
            if started { path.addLine(to: point) } else { path.move(to: point); started = true }
            x += 1.5
        }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
    }
}

/// Small coloured status pill used in the header and menu bar popover.
struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.caption.weight(.medium)).lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(color.opacity(0.14)))
    }
}

extension EngineState {
    var shortLabel: String {
        switch self {
        case .stopped: return "Stopped"
        case .starting: return "Starting…"
        case .running: return "Enhancing"
        case .needsPermission: return "Needs permission"
        case .waitingForDevice: return "Microphone missing"
        case .missingVirtualMicrophone: return "Virtual mic missing"
        case .failed: return "Error"
        }
    }

    var pillColor: Color {
        switch self {
        case .running: return .green
        case .starting: return .blue
        case .stopped: return .secondary
        case .needsPermission, .waitingForDevice, .missingVirtualMicrophone, .failed: return .orange
        }
    }
}
