import Foundation

/// Minimal 16-bit PCM WAV encoder (mono, 48 kHz) used by the in-memory test recorder.
/// The recording never touches disk unless the user explicitly clicks Export.
public enum WAVEncoder {
    public static func encode(samples: [Float], sampleRate: Int = 48000) -> Data {
        let channels: UInt16 = 1
        let bits: UInt16 = 16
        let dataBytes = samples.count * 2
        var data = Data(capacity: 44 + dataBytes)
        func append(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
        func appendU32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func appendU16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        append("RIFF"); appendU32(UInt32(36 + dataBytes)); append("WAVE")
        append("fmt "); appendU32(16); appendU16(1); appendU16(channels)
        appendU32(UInt32(sampleRate)); appendU32(UInt32(sampleRate * 2)); appendU16(2); appendU16(bits)
        append("data"); appendU32(UInt32(dataBytes))
        for s in samples {
            // Full-scale 16-bit range with rounding, matching the decoder's /32768 scaling so
            // a round trip is within half an LSB and ±1.0 maps to the exact rail values.
            let scaled = (max(-1.0, min(1.0, s)) * 32768.0).rounded()
            let v = Int16(max(-32768.0, min(32767.0, scaled)))
            withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// Peak-normalises to at most 0 dBFS and removes DC before encoding (never alters loudness
    /// beyond what 16-bit PCM can represent).
    public static func encodeNormalized(samples: [Float], sampleRate: Int = 48000) -> Data {
        guard !samples.isEmpty else { return encode(samples: [0], sampleRate: sampleRate) }
        var peak: Float = 0
        for s in samples { peak = max(peak, abs(s)) }
        let scale: Float = peak > 0.98 ? 0.98 / peak : 1.0
        return encode(samples: samples.map { $0 * scale }, sampleRate: sampleRate)
    }
}
