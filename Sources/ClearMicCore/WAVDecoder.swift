import Foundation

public enum WAVDecodeError: Error, Equatable {
    case notRIFF
    case missingFormat
    case unsupportedFormat(tag: Int, bits: Int)
    case truncated
}

/// Minimal WAV reader for the CLI and tests: PCM 16/24/32-bit integer and 32/64-bit float,
/// any channel count (mixed down to mono), any sample rate. Rejects anything else.
public enum WAVDecoder {
    public struct Result: Equatable, Sendable {
        public var samples: [Float]
        public var sampleRate: Int
        public var channels: Int
    }

    public static func decode(_ data: Data) throws -> Result {
        guard data.count >= 44 else { throw WAVDecodeError.truncated }
        let bytes = [UInt8](data)
        func u16(_ o: Int) -> Int { Int(bytes[o]) | (Int(bytes[o + 1]) << 8) }
        func u32(_ o: Int) -> Int { u16(o) | (u16(o + 2) << 16) }
        guard String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
              String(bytes: bytes[8..<12], encoding: .ascii) == "WAVE" else { throw WAVDecodeError.notRIFF }
        var formatTag = -1, channels = 0, sampleRate = 0, bits = 0, dataStart = -1, dataSize = 0
        var o = 12
        while o + 8 <= bytes.count {
            let id = String(bytes: bytes[o..<(o + 4)], encoding: .ascii) ?? ""
            let size = u32(o + 4)
            let body = o + 8
            if id == "fmt ", body + 16 <= bytes.count {
                formatTag = u16(body)
                channels = u16(body + 2)
                sampleRate = u32(body + 4)
                bits = u16(body + 14)
                if formatTag == 0xFFFE, size >= 26, body + 26 <= bytes.count { formatTag = u16(body + 24) }
            } else if id == "data" {
                dataStart = body
                dataSize = min(size, bytes.count - body)
                break
            }
            o = body + size + (size & 1)
        }
        guard formatTag >= 0, channels > 0, sampleRate > 0, dataStart >= 0 else { throw WAVDecodeError.missingFormat }
        let bytesPerSample = bits / 8
        guard bytesPerSample > 0, (formatTag == 1 && [16, 24, 32].contains(bits)) || (formatTag == 3 && [32, 64].contains(bits)) else {
            throw WAVDecodeError.unsupportedFormat(tag: formatTag, bits: bits)
        }
        let frameBytes = bytesPerSample * channels
        let frames = dataSize / frameBytes
        var out = [Float](repeating: 0, count: frames)
        for f in 0..<frames {
            var sum: Double = 0
            for c in 0..<channels {
                let p = dataStart + f * frameBytes + c * bytesPerSample
                let v: Double
                switch (formatTag, bits) {
                case (1, 16):
                    v = Double(Int16(bitPattern: UInt16(u16(p)))) / 32768.0
                case (1, 24):
                    let raw = Int32(bytes[p]) | (Int32(bytes[p + 1]) << 8) | (Int32(bytes[p + 2]) << 16)
                    let signed = (raw & 0x800000) != 0 ? raw | ~0xFFFFFF : raw
                    v = Double(signed) / 8388608.0
                case (1, 32):
                    let raw = UInt32(bytes[p]) | (UInt32(bytes[p + 1]) << 8) | (UInt32(bytes[p + 2]) << 16) | (UInt32(bytes[p + 3]) << 24)
                    v = Double(Int32(bitPattern: raw)) / 2147483648.0
                case (3, 32):
                    let raw = UInt32(bytes[p]) | (UInt32(bytes[p + 1]) << 8) | (UInt32(bytes[p + 2]) << 16) | (UInt32(bytes[p + 3]) << 24)
                    v = Double(Float(bitPattern: raw))
                case (3, 64):
                    var raw: UInt64 = 0
                    for i in 0..<8 { raw |= UInt64(bytes[p + i]) << (8 * i) }
                    v = Double(bitPattern: raw)
                default:
                    v = 0
                }
                sum += v
            }
            out[f] = Float(sum / Double(channels))
        }
        return Result(samples: out, sampleRate: sampleRate, channels: channels)
    }
}
