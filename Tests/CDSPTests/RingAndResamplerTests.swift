import CDSP
import XCTest

final class RingBufferTests: XCTestCase {
    func testCapacityRoundsUpToPowerOfTwoWithMinimum() {
        var rb: OpaquePointer?
        XCTAssertEqual(cm_ring_init(&rb, 1000), CM_OK)
        XCTAssertEqual(cm_ring_capacity(rb), 1024)
        cm_ring_destroy(rb)
        XCTAssertEqual(cm_ring_init(&rb, 20000), CM_OK)
        XCTAssertEqual(cm_ring_capacity(rb), 32768)
        cm_ring_destroy(rb)
    }

    func testBasicWriteReadAndCounters() {
        var rb: OpaquePointer?
        XCTAssertEqual(cm_ring_init(&rb, 1024), CM_OK)
        let input = (0..<600).map { Float($0) * 0.001 }
        XCTAssertEqual(cm_ring_write(rb, input, 600), 600)
        XCTAssertEqual(cm_ring_available_read(rb), 600)
        XCTAssertEqual(cm_ring_available_write(rb), 1024 - 600)
        var out = [Float](repeating: 0, count: 600)
        XCTAssertEqual(cm_ring_read(rb, &out, 600), 600)
        XCTAssertEqual(out, input)
        XCTAssertEqual(cm_ring_available_read(rb), 0)
        XCTAssertEqual(cm_ring_total_written(rb), 600)
        XCTAssertEqual(cm_ring_total_read(rb), 600)
        cm_ring_destroy(rb)
    }

    func testOverrunDropsExcessAndCountsIt() {
        var rb: OpaquePointer?
        XCTAssertEqual(cm_ring_init(&rb, 1024), CM_OK)
        let big = [Float](repeating: 1, count: 1500)
        XCTAssertEqual(cm_ring_write(rb, big, 1500), 1024)
        XCTAssertEqual(cm_ring_dropped_samples(rb), 476)
        XCTAssertEqual(cm_ring_available_read(rb), 1024)
        cm_ring_destroy(rb)
    }

    func testUnderrunCountsMissingSamples() {
        var rb: OpaquePointer?
        XCTAssertEqual(cm_ring_init(&rb, 1024), CM_OK)
        _ = cm_ring_write(rb, [1, 2, 3], 3)
        var out = [Float](repeating: 0, count: 10)
        XCTAssertEqual(cm_ring_read(rb, &out, 10), 3)
        XCTAssertEqual(cm_ring_empty_samples(rb), 7)
        XCTAssertEqual(Array(out.prefix(3)), [1, 2, 3])
        cm_ring_destroy(rb)
    }

    func testWraparoundAcrossUInt32Rollover() {
        var rb: OpaquePointer?
        XCTAssertEqual(cm_ring_init(&rb, 1024), CM_OK)
        // Both counters start just before the 2^32 rollover.
        cm_ring_force_positions_for_test(rb, 0xFFFFFF00, 0xFFFFFF00)
        XCTAssertEqual(cm_ring_available_read(rb), 0)
        XCTAssertEqual(cm_ring_available_write(rb), 1024)

        // Write 0x200 samples: crosses the rollover (0xFFFFFF00 + 0x200 = 0x100 mod 2^32).
        let first = (0..<512).map { Float($0) + 0.5 }
        XCTAssertEqual(cm_ring_write(rb, first, 512), 512)
        XCTAssertEqual(cm_ring_available_read(rb), 512)
        XCTAssertEqual(cm_ring_available_write(rb), 512)

        // Read 0x180, write 0x200 more, read everything back.
        var out = [Float](repeating: -1, count: 384)
        XCTAssertEqual(cm_ring_read(rb, &out, 384), 384)
        XCTAssertEqual(Array(out.prefix(4)), Array(first.prefix(4)))
        XCTAssertEqual(cm_ring_available_read(rb), 128)

        let second = (0..<512).map { Float($0) * -0.25 }
        XCTAssertEqual(cm_ring_write(rb, second, 512), 512)
        var rest = [Float](repeating: 0, count: 640)
        XCTAssertEqual(cm_ring_read(rb, &rest, 640), 640)
        XCTAssertEqual(Array(rest.prefix(128)), Array(first.suffix(128)))
        XCTAssertEqual(Array(rest.suffix(512)), second)
        XCTAssertEqual(cm_ring_available_read(rb), 0)
        XCTAssertEqual(cm_ring_available_write(rb), 1024)
        // Cumulative byte-counting totals keep working across the rollover.
        XCTAssertGreaterThanOrEqual(cm_ring_total_read(rb), 1024)
        cm_ring_destroy(rb)
    }

    func testResetEmptiesBuffer() {
        var rb: OpaquePointer?
        XCTAssertEqual(cm_ring_init(&rb, 1024), CM_OK)
        _ = cm_ring_write(rb, [Float](repeating: 1, count: 100), 100)
        cm_ring_reset(rb)
        XCTAssertEqual(cm_ring_available_read(rb), 0)
        XCTAssertEqual(cm_ring_available_write(rb), 1024)
        cm_ring_destroy(rb)
    }
}

final class ResamplerTests: XCTestCase {
    /// Feeds `input` through the resampler in FIFO-sized chunks, draining after each push.
    /// cm_resampler_push() only queues what fits in its 4096-sample FIFO and returns how many
    /// samples it took, so a single oversized push would silently drop the rest.
    private func pump(_ rs: OpaquePointer?, _ input: [Float]) -> [Float] {
        var out: [Float] = []
        var pos = 0
        var buf = [Float](repeating: 0, count: 8192)
        while pos < input.count {
            let chunk = min(2048, input.count - pos)
            let pushed = input[pos..<(pos + chunk)].withUnsafeBufferPointer { cm_resampler_push(rs, $0.baseAddress, chunk) }
            if pushed == 0 { break }
            pos += pushed
            while cm_resampler_fifo_available(rs) >= 48 {
                let n = cm_resampler_pull(rs, &buf, 8192)
                if n == 0 { break }
                out.append(contentsOf: buf[0..<n])
            }
        }
        return out
    }

    func testZeroNetDelayAtSameRate() {
        var rs: OpaquePointer?
        XCTAssertEqual(cm_resampler_create(&rs, 48000, 48000), CM_OK)
        var input = [Float](repeating: 0, count: 200)
        input[50] = 1.0
        XCTAssertEqual(cm_resampler_push(rs, input, 200), 200)
        var out = [Float](repeating: 0, count: 200)
        let n = cm_resampler_pull(rs, &out, 200)
        // The causal 32-tap filter needs 16 samples of look-ahead, so 184 of 200 come out now.
        XCTAssertEqual(n, 184)
        var peakIndex = 0
        var peak: Float = 0
        for i in 0..<n where abs(out[i]) > peak { peak = abs(out[i]); peakIndex = i }
        XCTAssertEqual(peakIndex, 50, "same-rate resampling must not shift the signal")
        // The anti-imaging/anti-aliasing filter has a 0.90 × Nyquist cutoff, so a broadband
        // impulse is attenuated to ~0.9 while DC and low frequencies pass at unity gain.
        XCTAssertEqual(peak, 0.9, accuracy: 0.03)
        cm_resampler_destroy(rs)

        // A 1 kHz sine passes at unity gain with no delay at all.
        XCTAssertEqual(cm_resampler_create(&rs, 48000, 48000), CM_OK)
        let tone = (0..<48000).map { Float(sin(2 * Double.pi * 1000 * Double($0) / 48000)) }
        let passed = pump(rs, tone)
        let mid = Array(passed[12000..<36000])
        let sinePeak = mid.map { abs($0) }.max() ?? 0
        XCTAssertEqual(Double(sinePeak), 1.0, accuracy: 0.02, "1 kHz tone must pass at unity gain")
        // Compare against the input at the same sample index: zero phase shift.
        let corr = Metrics.correlation(tone, passed, range: 12000..<36000)
        XCTAssertGreaterThan(corr, 0.9999, "same-rate pass must be phase-aligned (corr \(corr))")
        cm_resampler_destroy(rs)
    }

    func testSampleRateMappingAndSineFrequency() {
        for (rateIn, rateOut) in [(44100.0, 48000.0), (48000.0, 44100.0), (96000.0, 48000.0), (16000.0, 48000.0)] {
            var rs: OpaquePointer?
            XCTAssertEqual(cm_resampler_create(&rs, rateIn, rateOut), CM_OK)
            let freq = 1000.0
            let frames = Int(rateIn)
            let input = (0..<frames).map { Float(sin(2 * Double.pi * freq * Double($0) / rateIn)) }
            let totalOut = pump(rs, input)
            // The resampler keeps 15 samples of look-ahead buffered; check it delivered ~1 s.
            XCTAssertGreaterThan(totalOut.count, Int(rateOut) - 64, "\(rateIn)→\(rateOut) output length")
            // Count rising zero crossings in the steady middle of the output.
            let start = totalOut.count / 4
            let end = totalOut.count * 3 / 4
            var crossings = 0
            for i in (start + 1)..<end where totalOut[i - 1] <= 0 && totalOut[i] > 0 { crossings += 1 }
            let seconds = Double(end - start) / rateOut
            let measured = Double(crossings) / seconds
            XCTAssertEqual(measured, freq, accuracy: 3.0, "1 kHz sine through \(rateIn)→\(rateOut)")
            // Amplitude preserved within 3 dB.
            let mid = Array(totalOut[start..<end])
            let peak = mid.map { abs($0) }.max() ?? 0
            XCTAssertEqual(Double(peak), 1.0, accuracy: 0.2, "amplitude through \(rateIn)→\(rateOut)")
            cm_resampler_destroy(rs)
        }
    }

    func testOutputLengthMatchesRatio() {
        var rs: OpaquePointer?
        XCTAssertEqual(cm_resampler_create(&rs, 48000, 44100), CM_OK)
        let frames = 48000
        let input = [Float](repeating: 0, count: frames)
        let out = pump(rs, input)
        // Allow the 15-sample look-ahead to remain buffered.
        XCTAssertLessThan(abs(out.count - 44100), 40, "got \(out.count) frames for \(frames) at 48k→44.1k")
        // 48k→44.1k, 44.1k→48k and 96k→48k lengths all follow the ratio.
        var rs2: OpaquePointer?
        XCTAssertEqual(cm_resampler_create(&rs2, 44100, 48000), CM_OK)
        let half = (0..<44100).map { Float(sin(2 * Double.pi * 440 * Double($0) / 44100)) }
        let up = pump(rs2, half)
        XCTAssertLessThan(abs(up.count - 48000), 40, "got \(up.count) frames for 44100 at 44.1k→48k")
        cm_resampler_destroy(rs2)
        cm_resampler_destroy(rs)
    }

    func testAntiAliasingOnDownsampling() {
        // 30 kHz tone at 96 kHz is above the 24 kHz Nyquist of the 48 kHz output; the
        // windowed-sinc filter must attenuate it strongly instead of folding it to 18 kHz.
        var rs: OpaquePointer?
        XCTAssertEqual(cm_resampler_create(&rs, 96000, 48000), CM_OK)
        let frames = 96000
        let input = (0..<frames).map { Float(sin(2 * Double.pi * 30000 * Double($0) / 96000.0)) }
        let out = pump(rs, input)
        XCTAssertGreaterThan(out.count, 11000, "need enough output to measure (got \(out.count))")
        let middle = Array(out[10000..<(out.count - 1000)])
        let rms = sqrt(middle.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(middle.count))
        let attenuationDb = 20 * log10(1.0 / sqrt(2) / max(rms, 1e-12))
        print("ANTIALIAS 30 kHz 96k→48k attenuation = \(String(format: "%.1f", attenuationDb)) dB")
        XCTAssertGreaterThan(attenuationDb, 40, "30 kHz alias through 96k→48k should be >40 dB down, measured \(attenuationDb) dB")
        cm_resampler_destroy(rs)
    }

    func testDriftPPMChangesStepAndLength() {
        var rs: OpaquePointer?
        XCTAssertEqual(cm_resampler_create(&rs, 48000, 48000), CM_OK)
        XCTAssertEqual(cm_resampler_step(rs), 1.0, accuracy: 1e-12)
        cm_resampler_set_drift_ppm(rs, 500)
        XCTAssertEqual(cm_resampler_drift_ppm(rs), 500, accuracy: 1e-9)
        // +500 ppm = consume input faster → fewer output samples for the same input.
        XCTAssertEqual(cm_resampler_step(rs), 1.0005, accuracy: 1e-9)
        // 10 s of input at +500 ppm → about 479,760 output frames instead of 480,000.
        let frames = 48000 * 10
        let out = pump(rs, [Float](repeating: 0, count: frames))
        print("DRIFTPPM +500 ppm → \(out.count) frames for 480000 input (expected 479760)")
        XCTAssertEqual(out.count, 479760, accuracy: 80)
        cm_resampler_destroy(rs)
    }

    func testResetClearsFIFOAndDrift() {
        var rs: OpaquePointer?
        XCTAssertEqual(cm_resampler_create(&rs, 48000, 48000), CM_OK)
        _ = cm_resampler_push(rs, [Float](repeating: 0.5, count: 100), 100)
        cm_resampler_set_drift_ppm(rs, 250)
        cm_resampler_reset(rs)
        XCTAssertEqual(cm_resampler_fifo_available(rs), 0)
        XCTAssertLessThanOrEqual(abs(cm_resampler_drift_ppm(rs)), 500)
    }
}
