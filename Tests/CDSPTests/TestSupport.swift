import CDSP
import ClearMicCore
import Foundation
import XCTest

enum Fixture {
    static func url(_ name: String) -> URL {
        if let u = Bundle.module.url(forResource: name, withExtension: "wav", subdirectory: "Fixtures") { return u }
        if let u = Bundle.module.url(forResource: name, withExtension: "wav") { return u }
        fatalError("missing fixture \(name).wav — run Scripts/make-fixtures.sh")
    }

    static func samples(_ name: String) -> (samples: [Float], rate: Int) {
        do {
            let r = try WAVDecoder.decode(try Data(contentsOf: url(name)))
            return (r.samples, r.sampleRate)
        } catch {
            fatalError("cannot decode fixture \(name): \(error)")
        }
    }
}

enum Metrics {
    static func rmsDb(_ x: [Float], range: Range<Int>? = nil) -> Double {
        let r = range ?? 0..<x.count
        guard !r.isEmpty else { return -120 }
        var e = 0.0
        for i in r { e += Double(x[i]) * Double(x[i]) }
        return 10 * log10(e / Double(r.count) + 1e-14)
    }

    static func peak(_ x: [Float]) -> Float {
        var p: Float = 0
        for v in x { p = max(p, abs(v)) }
        return p
    }

    /// Correlation of a and b over their common prefix (optionally a range).
    static func correlation(_ a: [Float], _ b: [Float], range: Range<Int>? = nil) -> Double {
        let n = min(a.count, b.count)
        let raw = range ?? 0..<n
        let r = max(0, raw.lowerBound)..<min(n, raw.upperBound)
        guard !r.isEmpty else { return 0 }
        var ab = 0.0, aa = 0.0, bb = 0.0
        for i in r {
            let x = Double(a[i]), y = Double(b[i])
            ab += x * y; aa += x * x; bb += y * y
        }
        return ab / (sqrt(aa * bb) + 1e-12)
    }

    /// Simple first-order high-pass (used as a crude HF energy probe for transient tests).
    static func highPassed(_ x: [Float], cutoff: Double, rate: Double = 48000) -> [Float] {
        let a = Float(exp(-2 * Double.pi * cutoff / rate))
        var y = [Float](repeating: 0, count: x.count)
        var prevX: Float = 0, prevY: Float = 0
        for i in 0..<x.count {
            let cur = a * (prevY + x[i] - prevX)
            y[i] = cur
            prevX = x[i]; prevY = cur
        }
        return y
    }

    /// A crude low-pass (one-pole, applied twice) for speech-band energy.
    static func lowPassed(_ x: [Float], cutoff: Double, rate: Double = 48000) -> [Float] {
        let a = Float(1 - exp(-2 * Double.pi * cutoff / rate))
        var y = x
        for _ in 0..<2 {
            var prev: Float = 0
            for i in 0..<y.count {
                prev += a * (y[i] - prev)
                y[i] = prev
            }
        }
        return y
    }

    static func db(_ ratio: Double) -> Double { 20 * log10(max(ratio, 1e-12)) }

    /// Second-order RBJ high-pass / low-pass filters (48 kHz coefficients designed for `rate`).
    static func highPass(_ x: [Float], cutoff: Double, rate: Double = 48000) -> [Float] {
        let w0 = 2 * Double.pi * cutoff / rate
        let cs = cos(w0), alpha = sin(w0) / (2 * 0.7071)
        let a0 = 1 + alpha
        let b0 = (1 + cs) / 2 / a0, b1 = -(1 + cs) / a0, b2 = (1 + cs) / 2 / a0
        let a1 = -2 * cs / a0, a2 = (1 - alpha) / a0
        var y = [Float](repeating: 0, count: x.count)
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        for i in 0..<x.count {
            let xi = Double(x[i])
            let yi = b0 * xi + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = xi; y2 = y1; y1 = yi
            y[i] = Float(yi)
        }
        return y
    }

    static func lowPass(_ x: [Float], cutoff: Double, rate: Double = 48000) -> [Float] {
        let w0 = 2 * Double.pi * cutoff / rate
        let cs = cos(w0), alpha = sin(w0) / (2 * 0.7071)
        let a0 = 1 + alpha
        let b0 = (1 - cs) / 2 / a0, b1 = (1 - cs) / a0, b2 = (1 - cs) / 2 / a0
        let a1 = -2 * cs / a0, a2 = (1 - alpha) / a0
        var y = [Float](repeating: 0, count: x.count)
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        for i in 0..<x.count {
            let xi = Double(x[i])
            let yi = b0 * xi + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = xi; y2 = y1; y1 = yi
            y[i] = Float(yi)
        }
        return y
    }

    /// Band-pass (HP then LP, 12 dB/oct each) — for prominence measurements.
    static func bandPass(_ x: [Float], low: Double, high: Double, rate: Double = 48000) -> [Float] {
        lowPass(highPass(x, cutoff: low, rate: rate), cutoff: high, rate: rate)
    }

    /// RMS in consecutive windows of `window` samples (returns [] if shorter).
    static func windowRms(_ x: [Float], window: Int) -> [Double] {
        guard window > 0, x.count >= window else { return [] }
        var out: [Double] = []
        out.reserveCapacity(x.count / window)
        var start = 0
        while start + window <= x.count {
            var e = 0.0
            for i in start..<(start + window) { e += Double(x[i]) * Double(x[i]) }
            out.append((e / Double(window)).squareRoot())
            start += window
        }
        return out
    }
}
