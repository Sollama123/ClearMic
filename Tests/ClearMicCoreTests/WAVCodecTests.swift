import ClearMicCore
import Foundation
import XCTest

final class WAVCodecTests: XCTestCase {
    func testEncodeDecodeRoundTrip() throws {
        let samples: [Float] = [-1.0, -0.5, -0.0001, 0, 0.0001, 0.25, 0.5, 0.999, 1.0]
        for rate in [48000, 44100, 96000] {
            let data = WAVEncoder.encode(samples: samples, sampleRate: rate)
            let r = try WAVDecoder.decode(data)
            XCTAssertEqual(r.sampleRate, rate)
            XCTAssertEqual(r.channels, 1)
            XCTAssertEqual(r.samples.count, samples.count)
            for (i, s) in samples.enumerated() {
                XCTAssertEqual(r.samples[i], s, accuracy: 1.0 / 32768.0 + 1e-6, "sample \(i) at \(rate)")
            }
        }
    }

    func testEncodedHeaderIsAValidRIFFWave() {
        let data = WAVEncoder.encode(samples: [Float](repeating: 0.1, count: 100), sampleRate: 48000)
        XCTAssertEqual(data.count, 44 + 200)
        func str(_ r: Range<Int>) -> String { String(bytes: data[r], encoding: .ascii) ?? "" }
        func u32(_ o: Int) -> UInt32 { data[o..<(o + 4)].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        func u16(_ o: Int) -> UInt16 { UInt16(data[o]) | (UInt16(data[o + 1]) << 8) }
        XCTAssertEqual(str(0..<4), "RIFF")
        XCTAssertEqual(u32(4), UInt32(36 + 200))
        XCTAssertEqual(str(8..<12), "WAVE")
        XCTAssertEqual(str(12..<16), "fmt ")
        XCTAssertEqual(str(36..<40), "data")
        XCTAssertEqual(u32(40), 200)
        XCTAssertEqual(u16(20), 1, "PCM format tag")
        XCTAssertEqual(u16(22), 1, "mono")
        XCTAssertEqual(u16(34), 16, "16-bit")
        XCTAssertEqual(u32(24), 48000)
        XCTAssertEqual(u32(28), 48000 * 2, "byte rate")
    }

    func testEncodeNormalizedScalesHotPeaksDownToJustBelowFullScale() throws {
        let hot: [Float] = [0, 2.0, -3.0, 1.0]
        let r = try WAVDecoder.decode(WAVEncoder.encodeNormalized(samples: hot))
        XCTAssertEqual(r.samples.count, 4)
        let peak = r.samples.map { abs($0) }.max() ?? 0
        XCTAssertEqual(peak, 0.98, accuracy: 0.01, "a 3.0 peak must be scaled to 0.98, not clipped")
        XCTAssertEqual(r.samples[2] / r.samples[1], -1.5, accuracy: 0.01, "relative levels are preserved")
    }

    func testEncodeNormalizedLeavesQuietSignalsAlone() throws {
        let quiet: [Float] = [0, 0.1, -0.2, 0.05]
        let r = try WAVDecoder.decode(WAVEncoder.encodeNormalized(samples: quiet))
        XCTAssertEqual(r.samples[1], 0.1, accuracy: 1e-3)
        XCTAssertEqual(r.samples[2], -0.2, accuracy: 1e-3)
    }

    func testEncodeNormalizedOfEmptyArrayYieldsOneSilentSample() throws {
        let r = try WAVDecoder.decode(WAVEncoder.encodeNormalized(samples: []))
        XCTAssertEqual(r.samples, [0])
    }

    func testEncoderClampsOutOfRangeSamples() throws {
        let r = try WAVDecoder.decode(WAVEncoder.encode(samples: [5.0, -5.0]))
        XCTAssertLessThanOrEqual(r.samples[0], 1.0)
        XCTAssertGreaterThanOrEqual(r.samples[1], -1.0)
        XCTAssertEqual(r.samples[0], 32767.0 / 32768.0, accuracy: 1e-6, "positive full scale saturates at +32767")
        XCTAssertEqual(r.samples[1], -1.0, accuracy: 1e-6)
    }

    func testDecoderRejectsNonWavGarbage() {
        let junk = Data("not a wave file at all, definitely not audio".utf8) + Data(repeating: 0, count: 64)
        XCTAssertThrowsError(try WAVDecoder.decode(junk))
        XCTAssertThrowsError(try WAVDecoder.decode(Data())) { error in
            XCTAssertEqual(error as? WAVDecodeError, .truncated)
        }
        XCTAssertThrowsError(try WAVDecoder.decode(Data(repeating: 0x42, count: 100))) { error in
            XCTAssertEqual(error as? WAVDecodeError, .notRIFF)
        }
    }

    func testDecoderRejectsUnsupportedEncodings() {
        // Build a valid RIFF/WAVE header with an 8-bit PCM payload: unsupported.
        func header(formatTag: UInt16 = 1, channels: UInt16 = 1, rate: UInt32 = 48000, bits: UInt16 = 8, dataSize: UInt32 = 8) -> Data {
            var d = Data()
            func s(_ x: String) { d.append(contentsOf: Array(x.utf8)) }
            func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
            func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
            s("RIFF"); u32(36 + dataSize); s("WAVE"); s("fmt "); u32(16); u16(formatTag); u16(channels)
            u32(rate); u32(rate * 2); u16(2); u16(bits); s("data"); u32(dataSize)
            d.append(Data(repeating: 0, count: Int(dataSize)))
            return d
        }
        XCTAssertThrowsError(try WAVDecoder.decode(header(bits: 8))) { error in
            XCTAssertEqual(error as? WAVDecodeError, .unsupportedFormat(tag: 1, bits: 8))
        }
        XCTAssertThrowsError(try WAVDecoder.decode(header(formatTag: 2, bits: 16))) { error in
            XCTAssertEqual(error as? WAVDecodeError, .unsupportedFormat(tag: 2, bits: 16))
        }
        // 32-bit float is supported.
        XCTAssertNoThrow(try WAVDecoder.decode(header(formatTag: 3, bits: 32, dataSize: 8)))
    }

    func testDecoderMixesStereoDownToMono() throws {
        var d = Data()
        func s(_ x: String) { d.append(contentsOf: Array(x.utf8)) }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let frames: [(Int16, Int16)] = [(16384, 16384), (16384, -16384), (-16384, -16384), (0, 16384)]
        let dataSize = UInt32(frames.count * 4)
        s("RIFF"); u32(36 + dataSize); s("WAVE"); s("fmt "); u32(16); u16(1); u16(2); u32(44100); u32(44100 * 4); u16(4); u16(16)
        s("data"); u32(dataSize)
        for (l, r) in frames {
            for v in [l, r] { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        }
        let out = try WAVDecoder.decode(d)
        XCTAssertEqual(out.channels, 2)
        XCTAssertEqual(out.sampleRate, 44100)
        XCTAssertEqual(out.samples.count, 4)
        XCTAssertEqual(out.samples[0], 0.5, accuracy: 1e-3)
        XCTAssertEqual(out.samples[1], 0.0, accuracy: 1e-3)
        XCTAssertEqual(out.samples[2], -0.5, accuracy: 1e-3)
        XCTAssertEqual(out.samples[3], 0.25, accuracy: 1e-3)
    }
}
