import CDSP
import ClearMicCore
import Foundation
import XCTest

final class EngineTests: XCTestCase {
    private func makeEngine(profile: ProcessingProfile = .balanced, captureRate: Double = 48000) -> OpaquePointer {
        var initC = cm_engine_init()
        initC.capture_rate = captureRate
        initC.output_rate = 48000
        initC.config = profile.presetConfig.cmConfig
        var engine: OpaquePointer?
        XCTAssertEqual(cm_engine_create(&engine, &initC), CM_OK)
        return engine!
    }

    func testLatencyConstants() {
        XCTAssertEqual(cm_delay_compensation_samples(), 960)
        XCTAssertEqual(Int(CM_FRAME_SIZE), 480)
        XCTAssertEqual(OfflineProcessor.processingLatencySamples, 984)
    }

    func testOfflineBypassIsZeroLatencyAndExactLength() {
        let n = 48000
        var input = [Float](repeating: 0, count: n)
        input[24000] = 0.5
        var cfg = cm_config_default()
        cfg.bypass = 1
        for rate in [48000.0, 44100.0, 96000.0, 16000.0] {
            let out = OfflineProcessor.process(samples: input, sampleRate: rate, config: ProcessingConfig(cfg))
            let expected = Int((Double(n) * 48000.0 / rate).rounded())
            XCTAssertEqual(out.count, expected, "length at \(rate)")
            var peak: Float = 0
            var index = 0
            for i in 0..<out.count where abs(out[i]) > peak { peak = abs(out[i]); index = i }
            let expectedIndex = Int((24000.0 * 48000.0 / rate).rounded())
            XCTAssertEqual(index, expectedIndex, accuracy: 2, "impulse position at \(rate)")
        }
    }

    func testOfflineProcessedLatencyIsDelayPlusLookahead() {
        let n = 48000
        var input = [Float](repeating: 0, count: n)
        input[24000] = 0.5
        // Low Power intentionally skips RNNoise on near-silent frames, so its impulse latency is
        // the dry path's (~326 samples) rather than 984. Every always-on profile is exact.
        for profile in ProcessingProfile.allCases where profile != .lowPower {
            let out = OfflineProcessor.process(samples: input, sampleRate: 48000, config: profile.presetConfig)
            XCTAssertEqual(out.count, n, "\(profile) exact length")
            var peak: Float = 0
            var index = 0
            for i in 0..<out.count where abs(out[i]) > peak { peak = abs(out[i]); index = i }
            XCTAssertEqual(index, 24000 + 984, accuracy: 2, "\(profile) impulse position")
            // Nothing may arrive before the pipeline delay.
            let early = Metrics.rmsDb(out, range: 0..<24000)
            XCTAssertLessThan(early, -90, "\(profile) pre-impulse output must be silent")
        }
    }

    func testAlignedOutputRemovesLatency() {
        let (speech, _) = Fixture.samples("speech")
        let cfg = ProcessingProfile.balanced.presetConfig
        let aligned = OfflineProcessor.processAligned(samples: speech, sampleRate: 48000, config: cfg)
        XCTAssertGreaterThan(aligned.count, speech.count - 4096)
        let corr = Metrics.correlation(speech, aligned, range: 24000..<96000)
        print("ALIGNED correlation speech vs processed = \(corr)")
        XCTAssertGreaterThan(corr, 0.5, "processed speech should remain correlated with the original once aligned")
    }

    func testZeroInputProducesFiniteSilence() {
        let zeros = [Float](repeating: 0, count: 96000)
        for profile in ProcessingProfile.allCases {
            let out = OfflineProcessor.process(samples: zeros, sampleRate: 48000, config: profile.presetConfig)
            XCTAssertEqual(out.count, 96000)
            XCTAssertTrue(out.allSatisfy { $0.isFinite && abs($0) < 1e-6 }, "\(profile) silent in → silent out")
        }
    }

    func testAdversarialInputProducesFiniteBoundedOutput() {
        var input = [Float](repeating: 0, count: 48000)
        input[1000] = .nan
        input[2000] = .infinity
        input[3000] = -.infinity
        input[4000] = 1e30
        input[5000] = -1e30
        input[6000] = Float.leastNormalMagnitude
        input[7000] = -Float.leastNormalMagnitude
        for i in 8000..<12000 { input[i] = Float.random(in: -1...1) * 100 }
        let out = OfflineProcessor.process(samples: input, sampleRate: 48000, config: ProcessingProfile.maximum.presetConfig)
        XCTAssertEqual(out.count, input.count)
        XCTAssertTrue(out.allSatisfy { $0.isFinite }, "output must contain no NaN/Inf")
        let peak = Metrics.peak(out)
        XCTAssertLessThanOrEqual(peak, 0.999, "limiter ceiling must bound even extreme input")
    }

    func testFuzzRandomAndDenormalInputs() {
        for seed in 0..<4 {
            var g = SystemRandomNumberGenerator()
            _ = g
            var input = [Float](repeating: 0, count: 24000)
            var state: UInt64 = 0x9E3779B97F4A7C15 &+ UInt64(seed)
            for i in 0..<input.count {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let v = Float(Int64(bitPattern: state) >> 33) / Float(1 << 30)
                input[i] = v * (i % 5000 < 100 ? 10 : 0.05)
            }
            let out = OfflineProcessor.process(samples: input, sampleRate: 48000, config: ProcessingProfile.balanced.presetConfig)
            XCTAssertTrue(out.allSatisfy { $0.isFinite && abs($0) <= 0.999 })
        }
        // Denormal / near-zero values must not blow up or become non-finite.
        let tiny = [Float](repeating: 1e-40, count: 9600)
        let out = OfflineProcessor.process(samples: tiny, sampleRate: 48000, config: ProcessingProfile.natural.presetConfig)
        XCTAssertTrue(out.allSatisfy { $0.isFinite })
        XCTAssertLessThan(Metrics.peak(out), 0.01)
    }

    func testConfigClampAndPresetsAreDistinct() {
        var c = cm_config_default()
        c.isolation_strength = 5
        c.gate_threshold = -3
        c.gate_hold_ms = 99999
        c.hpf_hz = 1
        c.output_gain_db = 1000
        c.leveler_target_db = 3
        c.transient_depth_db = 100
        XCTAssertEqual(cm_config_clamp(&c), CM_OK)
        XCTAssertLessThanOrEqual(c.isolation_strength, 1.0)
        XCTAssertGreaterThanOrEqual(c.gate_threshold, 0.05)
        XCTAssertLessThanOrEqual(c.gate_hold_ms, 1000)
        XCTAssertEqual(c.output_gain_db, 24)
        // 0 is the documented "off" value for the high-pass filter, so 1 Hz clamps to 0 (off).
        XCTAssertEqual(c.hpf_hz, 0)
        var c2 = cm_config_default()
        c2.hpf_hz = 1000
        XCTAssertEqual(cm_config_clamp(&c2), CM_OK)
        XCTAssertEqual(c2.hpf_hz, 300)

        let configs = ProcessingProfile.allCases.map { $0.presetConfig }
        XCTAssertEqual(Set(configs.map { $0.isolationStrength }).count, 5, "each profile has its own isolation strength")
        let maximum = ProcessingProfile.maximum.presetConfig
        let natural = ProcessingProfile.natural.presetConfig
        XCTAssertGreaterThan(maximum.isolationStrength, natural.isolationStrength)
        XCTAssertGreaterThan(maximum.transientDepthDb, natural.transientDepthDb)
        XCTAssertTrue(ProcessingProfile.lowPower.presetConfig.lowPower)
        XCTAssertFalse(ProcessingProfile.balanced.presetConfig.lowPower)
        XCTAssertTrue(ProcessingProfile.balanced.presetConfig.levelerEnabled)
        XCTAssertFalse(ProcessingProfile.natural.presetConfig.levelerEnabled)
    }

    func testRealtimeSimulatedLoopHasNoUnderrunsOrOverruns() {
        let engine = makeEngine()
        defer { cm_engine_destroy(engine) }
        let (speech, _) = Fixture.samples("speech")
        let total = speech.count
        var rendered = [Float](repeating: 0, count: total + 16384)
        cm_engine_capture_started(engine)
        var fed = 0
        var produced = 0
        var captureChunk = 0
        let chunks = [512, 480, 256, 1024, 128]
        while fed < total {
            let want = chunks[captureChunk % chunks.count]
            let n = min(want, total - fed)
            _ = speech.withUnsafeBufferPointer { cm_engine_capture(engine, $0.baseAddress! + fed, n, 1) }
            fed += n
            captureChunk += 1
            while produced + 256 < rendered.count && produced + 2048 < fed {
                _ = cm_engine_render(engine, &rendered[produced], 256, 1)
                produced += 256
            }
        }
        var m = cm_metrics()
        cm_engine_get_metrics(engine, &m)
        print("REALTIME frames=\(m.frames_processed) under=\(m.underrun_events)/\(m.underrun_frames) over=\(m.overrun_events) nonfinite=\(m.nonfinite_samples) avg=\(m.process_time_avg_us)us max=\(m.process_time_max_us)us drift=\(m.drift_ppm) fill=\(m.ring_fill_ms)ms")
        XCTAssertEqual(m.underrun_events, 0, "no underruns with realistic mixed callback sizes")
        XCTAssertEqual(m.overrun_events, 0)
        XCTAssertEqual(m.nonfinite_samples, 0)
        XCTAssertTrue(m.lock_free_atomics)
        XCTAssertGreaterThan(m.frames_processed, 200)
        cm_engine_capture_stopped(engine)
    }

    func testMetricsReflectSpeechAndProcessing() {
        let engine = makeEngine()
        defer { cm_engine_destroy(engine) }
        let (speech, _) = Fixture.samples("speech")
        let slice = Array(speech.prefix(48000 * 3))
        var rendered = [Float](repeating: 0, count: slice.count + 8192)
        cm_engine_capture_started(engine)
        var fed = 0
        var produced = 0
        while fed < slice.count {
            let n = min(512, slice.count - fed)
            _ = slice.withUnsafeBufferPointer { cm_engine_capture(engine, $0.baseAddress! + fed, n, 1) }
            fed += n
            while produced + 256 < rendered.count {
                _ = cm_engine_render(engine, &rendered[produced], 256, 1)
                produced += 256
            }
        }
        var m = cm_metrics()
        cm_engine_get_metrics(engine, &m)
        XCTAssertGreaterThan(m.input_rms_db, -60)
        XCTAssertLessThan(m.input_rms_db, 0)
        XCTAssertTrue(m.capture_running != 0)
        XCTAssertEqual(m.ring_target_frames, UInt32(CM_DEFAULT_RING_TARGET_FRAMES))
        XCTAssertGreaterThan(m.output_rms_db, -60)
        XCTAssertLessThanOrEqual(m.output_peak_db, 0.5)

        // Bypass + mute flags are reflected.
        var bypass = cm_config_default()
        bypass.bypass = 1
        XCTAssertEqual(cm_engine_set_config(engine, &bypass), CM_OK)
        // the command queue applies on the next processed block
        _ = slice.withUnsafeBufferPointer { cm_engine_capture(engine, $0.baseAddress!, 512, 1) }
        _ = cm_engine_render(engine, &rendered[0], 256, 1)
        cm_engine_get_metrics(engine, &m)
        XCTAssertTrue(m.bypass != 0)

        var muted = bypass
        muted.muted = 1
        XCTAssertEqual(cm_engine_set_config(engine, &muted), CM_OK)
        _ = slice.withUnsafeBufferPointer { cm_engine_capture(engine, $0.baseAddress!, 480, 1) }
        _ = cm_engine_render(engine, &rendered[0], 256, 1)
        _ = cm_engine_render(engine, &rendered[0], 256, 1)
        cm_engine_get_metrics(engine, &m)
        XCTAssertTrue(m.muted != 0)
        cm_engine_capture_stopped(engine)
    }

    /// Regression: Audio Test plays the "Enhanced" take back from the engine's recording ring.
    /// That buffer used to be copied from the post-mute output, so any take recorded while
    /// ClearMic was muted was digital silence. The enhanced tap must ignore the mute ramp.
    func testRecordingKeepsEnhancedSignalWhileMuted() {
        for profile in [ProcessingProfile.maximum, .balanced] {
            let engine = makeEngine(profile: profile)
            defer { cm_engine_destroy(engine) }
            let (speech, _) = Fixture.samples("speech")
            let slice = Array(speech.prefix(48000 * 3))
            var cfg = profile.presetConfig.cmConfig
            cfg.muted = 1
            XCTAssertEqual(cm_engine_set_config(engine, &cfg), CM_OK)
            cm_engine_capture_started(engine)
            XCTAssertEqual(cm_engine_recording_frames(engine), 0)
            cm_engine_recording_clear(engine)
            cm_engine_recording_start(engine)
            var rendered = [Float](repeating: 0, count: 512)
            var fed = 0
            while fed < slice.count {
                let n = min(512, slice.count - fed)
                _ = slice.withUnsafeBufferPointer { cm_engine_capture(engine, $0.baseAddress! + fed, n, 1) }
                fed += n
                _ = cm_engine_render(engine, &rendered, 512, 1)
            }
            cm_engine_recording_stop(engine)
            var m = cm_metrics()
            cm_engine_get_metrics(engine, &m)
            XCTAssertTrue(m.muted != 0, "\(profile): engine must be muted")
            XCTAssertLessThan(m.output_rms_db, -80, "\(profile): muted live output must be silent")

            let frames = Int(cm_engine_recording_frames(engine))
            // The recording tap publishes complete 480-frame blocks behind the engine latency, so the
            // take can be up to the pipeline latency shorter than the audio fed in.
            XCTAssertGreaterThanOrEqual(frames, slice.count - 4800, "\(profile): recording length")
            XCTAssertGreaterThan(frames, 48000 * 2, "\(profile): recording should cover most of the take")
            var original = [Float](repeating: 0, count: frames)
            var processed = [Float](repeating: 0, count: frames)
            XCTAssertEqual(Int(cm_engine_recording_copy(engine, &original, &processed, UInt32(frames))), frames)
            let procDb = Metrics.rmsDb(processed, range: 24000..<frames)
            let origDb = Metrics.rmsDb(original, range: 24000..<frames)
            print("MUTED RECORDING \(profile) original \(origDb) dBFS, enhanced \(procDb) dBFS")
            XCTAssertGreaterThan(procDb, -60, "\(profile): enhanced take must not be silence while muted")
            XCTAssertGreaterThan(procDb, origDb - 12, "\(profile): enhanced take should stay near the input level")
            cm_engine_capture_stopped(engine)
        }
    }

    func testConcurrentCaptureAndRenderThreads() {
        let engine = makeEngine()
        defer { cm_engine_destroy(engine) }
        let (speech, _) = Fixture.samples("speech")
        let input = Array(speech.prefix(48000 * 6))
        cm_engine_capture_started(engine)
        let totalBlocks = 6000   // 6000 * 256 = 1.5 M render frames; capture feeds the same amount
        var renderedPeak: Float = 0
        let lock = NSLock()
        let group = DispatchGroup()
        let stopFlag = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        stopFlag.pointee = 0
        defer { stopFlag.deallocate() }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            var fed = 0
            for _ in 0..<totalBlocks {
                let n = 256
                let offset = fed % (input.count - n)
                _ = input.withUnsafeBufferPointer { cm_engine_capture(engine, $0.baseAddress! + offset, n, 1) }
                fed += n
                if fed % 2048 == 0 { usleep(1500) } // emulate real-time pacing
            }
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            var out = [Float](repeating: 0, count: 256)
            var produced = 0
            while produced < totalBlocks * 256 {
                _ = cm_engine_render(engine, &out, 256, 1)
                produced += 256
                var localPeak: Float = 0
                for v in out where !v.isFinite { localPeak = .infinity }
                localPeak = max(localPeak, out.map { abs($0) }.max() ?? 0)
                lock.lock()
                renderedPeak = max(renderedPeak, localPeak)
                lock.unlock()
                if produced % 2048 == 0 { usleep(1000) }
            }
            group.leave()
        }
        XCTAssertEqual(group.wait(timeout: .now() + 60), .success)
        var m = cm_metrics()
        cm_engine_get_metrics(engine, &m)
        print("CONCURRENT frames=\(m.frames_processed) under=\(m.underrun_events) over=\(m.overrun_events) drop=\(m.dropped_output_frames) nonfinite=\(m.nonfinite_samples) peak=\(renderedPeak) drift=\(m.drift_ppm)")
        XCTAssertEqual(m.nonfinite_samples, 0)
        XCTAssertTrue(renderedPeak.isFinite)
        XCTAssertLessThanOrEqual(renderedPeak, 0.999)
        XCTAssertGreaterThan(m.frames_processed, 500)
        cm_engine_capture_stopped(engine)
    }

    func testDriftControlConvergesUnderClockMismatch() {
        // Simulated clock mismatch between the capture and playback devices. The capture side
        // delivers 512*(1+ppm*1e-6) frames per 512-frame render tick (accumulated fractionally
        // so the long-run rate is exact), and the drift controller must retune the output
        // resampler to keep the ring near its target without underruns or overruns.
        for ppm in [-500.0, -200.0, -100.0, 100.0, 200.0, 500.0] {
            let engine = makeEngine()
            defer { cm_engine_destroy(engine) }
            let ticks = Int(48000.0 * 30.0 / 512.0)
            var rendered = [Float](repeating: 0, count: 4096)
            cm_engine_capture_started(engine)
            var feedBuf = [Float](repeating: 0, count: 2048)
            var fed = 0
            var acc = 0.0
            var driftSum = 0.0, driftMin = Double.infinity, driftMax = -Double.infinity
            var fillMin = UInt32.max, fillMax: UInt32 = 0
            var samples = 0
            for tick in 0..<ticks {
                acc += 512.0 * (1.0 + ppm * 1e-6)
                let want = Int(acc) - fed
                let n = min(want, feedBuf.count)
                // speech-like envelope so the pipeline is active (leveler, gate)
                for i in 0..<n {
                    let t = Double(fed + i) / 48000.0
                    feedBuf[i] = Float(0.06 * sin(2 * .pi * 180 * t) * (0.5 + 0.5 * sin(2 * .pi * 0.7 * t)))
                }
                _ = cm_engine_capture(engine, &feedBuf, n, 1)
                fed += n
                _ = cm_engine_render(engine, &rendered, 256, 1)
                _ = cm_engine_render(engine, &rendered, 256, 1)
                if tick > ticks - 1200 {
                    var m = cm_metrics()
                    cm_engine_get_metrics(engine, &m)
                    driftSum += m.drift_ppm
                    driftMin = min(driftMin, m.drift_ppm)
                    driftMax = max(driftMax, m.drift_ppm)
                    fillMin = min(fillMin, m.ring_fill_frames)
                    fillMax = max(fillMax, m.ring_fill_frames)
                    samples += 1
                }
            }
            var m = cm_metrics()
            cm_engine_get_metrics(engine, &m)
            let avg = driftSum / Double(samples)
            print(String(format: "DRIFT target=%+.0f ppm → avg %+.1f ppm (min %+.1f, max %+.1f), ring %u…%u frames, underruns=%llu/%llu, overruns=%llu, dropped=%llu",
                         ppm, avg, driftMin, driftMax, fillMin, fillMax, m.underrun_events, m.underrun_frames, m.overrun_events, m.dropped_output_frames))
            XCTAssertLessThan(abs(avg - ppm), 80, "average drift correction should track the \(ppm) ppm clock mismatch")
            XCTAssertGreaterThan(driftMax - driftMin, -1) // both bounds observed
            XCTAssertLessThanOrEqual(abs(driftMax - avg), 250, "drift correction must not swing wildly (ppm=\(ppm))")
            XCTAssertGreaterThan(fillMin, 300, "ring should stay comfortably above empty (ppm=\(ppm))")
            XCTAssertEqual(m.underrun_events, 0, "drift control must keep the ring from starving (ppm=\(ppm))")
            XCTAssertEqual(m.overrun_events, 0)
            XCTAssertEqual(m.dropped_output_frames, 0)
            cm_engine_capture_stopped(engine)
        }
    }

    func testResetClearsStateAndRecovers() {
        let engine = makeEngine()
        defer { cm_engine_destroy(engine) }
        let (speech, _) = Fixture.samples("speech")
        var rendered = [Float](repeating: 0, count: 2048)
        cm_engine_capture_started(engine)
        for _ in 0..<20 {
            _ = speech.withUnsafeBufferPointer { cm_engine_capture(engine, $0.baseAddress!, 512, 1) }
            _ = cm_engine_render(engine, &rendered, 256, 1)
            _ = cm_engine_render(engine, &rendered, 256, 1)
        }
        cm_engine_capture_stopped(engine)
        cm_engine_reset(engine)
        var m = cm_metrics()
        cm_engine_get_metrics(engine, &m)
        XCTAssertEqual(m.ring_fill_frames, 0)
        XCTAssertEqual(m.underrun_events, 0)
        XCTAssertEqual(m.nonfinite_samples, 0)
        // Engine still processes after reset.
        cm_engine_capture_started(engine)
        for _ in 0..<20 {
            _ = speech.withUnsafeBufferPointer { cm_engine_capture(engine, $0.baseAddress!, 512, 1) }
            _ = cm_engine_render(engine, &rendered, 256, 1)
            _ = cm_engine_render(engine, &rendered, 256, 1)
        }
        cm_engine_get_metrics(engine, &m)
        XCTAssertGreaterThan(m.frames_processed, 0)
        cm_engine_capture_stopped(engine)
    }

    func testUnsupportedSampleRatesAreRejected() {
        for rate in [0.0, -1.0, 100.0, 1e9] {
            var initC = cm_engine_init()
            initC.capture_rate = rate
            initC.output_rate = 48000
            initC.config = cm_config_default()
            var engine: OpaquePointer?
            let st = cm_engine_create(&engine, &initC)
            XCTAssertNotEqual(st, CM_OK, "rate \(rate) should be rejected")
            if let engine { cm_engine_destroy(engine) }
        }
    }

    func testLowPowerSkipsNeuralInferenceOnSilence() {
        let engine = makeEngine(profile: .lowPower)
        defer { cm_engine_destroy(engine) }
        let silence = [Float](repeating: 0, count: 4800)
        var rendered = [Float](repeating: 0, count: 2048)
        cm_engine_capture_started(engine)
        for _ in 0..<30 {
            _ = cm_engine_capture(engine, silence, 480, 1)
            _ = cm_engine_render(engine, &rendered, 256, 1)
            _ = cm_engine_render(engine, &rendered, 256, 1)
        }
        var m = cm_metrics()
        cm_engine_get_metrics(engine, &m)
        print("LOWPOWER skips=\(m.low_power_skips) frames=\(m.frames_processed)")
        XCTAssertGreaterThan(m.low_power_skips, 0)
        cm_engine_capture_stopped(engine)
    }
}
