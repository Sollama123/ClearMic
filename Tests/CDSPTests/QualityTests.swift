import Accelerate
import CDSP
import ClearMicCore
import Foundation
import XCTest

/// Spectral helpers for the quality tests. Band energies are computed with a real FFT over
/// Hann-windowed 4096-sample frames (50% overlap) and averaged over the whole signal.
enum Spectrum {
    private static let frameSize = 4096
    private static let log2n = vDSP_Length(12)

    /// Mean-square of `x` inside [lowHz, highHz] (power, not amplitude). Calibrate with a sine:
    /// a 0 dBFS 1 kHz sine reads 0.5 (−3 dBFS) in a band containing 1 kHz.
    static func bandPower(_ x: [Float], lowHz: Double, highHz: Double, rate: Double = 48000) -> Double {
        let n = frameSize
        guard x.count >= n, let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return 0 }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        var wsum = 0.0
        for w in window { wsum += Double(w) * Double(w) }
        let binHz = rate / Double(n)
        let firstBin = max(0, Int((lowHz / binHz).rounded(.up)))
        let lastBin = min(n / 2 - 1, Int((highHz / binHz).rounded(.down)))
        var frame = [Float](repeating: 0, count: n)
        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var mag = [Float](repeating: 0, count: n / 2)
        var total = 0.0
        var frames = 0
        var start = 0
        while start + n <= x.count {
            x.withUnsafeBufferPointer { src in
                vDSP_vmul(src.baseAddress! + start, 1, window, 1, &frame, 1, vDSP_Length(n))
            }
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBytes { raw in
                        let complex = raw.bindMemory(to: DSPComplex.self).baseAddress!
                        vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(n / 2))
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &mag, 1, vDSP_Length(n / 2))
                }
            }
            var bandSum = 0.0
            if firstBin <= lastBin {
                for b in firstBin...lastBin { bandSum += Double(mag[b]) }
            }
            // vDSP_fft_zrip produces 2× the DFT; positive-frequency bins carry half the energy,
            // each bin must be split into its two real-frequency halves. Net factor:
            // 2 (unpack) × 2 (both halves of a bin) / (2·2)² (zrip scale) = 0.5, then / (n·W) → mean square.
            total += bandSum * 0.5 / (Double(n) * wsum)
            frames += 1
            start += n / 2
        }
        return frames > 0 ? total / Double(frames) : 0
    }

    static func bandRmsDb(_ x: [Float], lowHz: Double, highHz: Double, rate: Double = 48000) -> Double {
        10 * log10(max(bandPower(x, lowHz: lowHz, highHz: highHz, rate: rate), 1e-20))
    }

    static func totalRmsDb(_ x: [Float]) -> Double {
        guard !x.isEmpty else { return -200 }
        var e = 0.0
        for v in x { e += Double(v) * Double(v) }
        return 10 * log10(max(e / Double(x.count), 1e-20))
    }
}

final class QualityTests: XCTestCase {
    private let rate = 48000.0
    private let speechBand = (low: 300.0, high: 3400.0)
    private let clickBand = (low: 2500.0, high: 9000.0)
    private let fanBand = (low: 60.0, high: 420.0)

    private func aligned(_ samples: [Float], _ config: ProcessingConfig) -> [Float] {
        OfflineProcessor.processAligned(samples: samples, sampleRate: rate, config: config)
    }

    /// Sample-wise difference over the common length (aligning arrays of unequal length by
    /// truncating to the shorter, which is what both aligned outputs share).
    private func residual(_ a: [Float], _ b: [Float]) -> [Float] {
        let n = min(a.count, b.count)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n { out[i] = a[i] - b[i] }
        return out
    }

    private func speechPreservation(label: String, processed: [Float], clean: [Float]) -> (corr: Double, bandRatioDb: Double, rmsRatioDb: Double) {
        let n = min(processed.count, clean.count)
        let corr = Metrics.correlation(clean, processed, range: 24000..<min(n, 96000 * 4))
        let cleanBand = Spectrum.bandRmsDb(clean, lowHz: speechBand.low, highHz: speechBand.high, rate: rate)
        let procBand = Spectrum.bandRmsDb(Array(processed.prefix(n)), lowHz: speechBand.low, highHz: speechBand.high, rate: rate)
        // Sibilants and consonants live at 4–9 kHz: if the click suppressor also eats them,
        // speech goes dull/lispy even though the 300–3400 Hz band and correlation look fine.
        let cleanHf = Spectrum.bandRmsDb(Array(clean.prefix(n)), lowHz: 4000, highHz: 9000, rate: rate)
        let procHf = Spectrum.bandRmsDb(Array(processed.prefix(n)), lowHz: 4000, highHz: 9000, rate: rate)
        let inRms = Spectrum.totalRmsDb(Array(clean.prefix(n)))
        let outRms = Spectrum.totalRmsDb(Array(processed.prefix(n)))
        print(String(format: "  %@: corr=%.3f speech-band %+.1f dB (in %.1f → out %.1f dBFS) sibilant 4–9 kHz %+.1f dB overall %+.1f dB",
                     label, corr, procBand - cleanBand, cleanBand, procBand, procHf - cleanHf, outRms - inRms))
        return (corr, procBand - cleanBand, outRms - inRms)
    }

    /// Click prominence, the way a listener experiences it: in the short windows where the
    /// keyboard clicks are active, how much louder does the 2.5–9 kHz band get compared with
    /// the same speech without typing? Measured on the input and on the processed output.
    /// A perfect suppressor makes the output prominence 0 dB (clicks inaudible under speech).
    private func clickProminence(clean: [Float], mix: [Float], outClean: [Float], outMix: [Float]) -> (inDb: Double, outDb: Double, windows: Int, midDipDb: Double) {
        let n = min(clean.count, mix.count, outClean.count, outMix.count)
        let window = 240 // 5 ms
        let c = Array(clean.prefix(n)), m = Array(mix.prefix(n))
        let oc = Array(outClean.prefix(n)), om = Array(outMix.prefix(n))
        let band = { (x: [Float]) in Metrics.bandPass(x, low: 2500, high: 9000) }
        let excess = residual(m, c)
        let bpExcess = band(excess)
        let bpClean = band(c), bpMix = band(m), bpOutClean = band(oc), bpOutMix = band(om)
        let eExcess = Metrics.windowRms(bpExcess, window: window)
        let eClean = Metrics.windowRms(bpClean, window: window)
        let eMix = Metrics.windowRms(bpMix, window: window)
        let eOutClean = Metrics.windowRms(bpOutClean, window: window)
        let eOutMix = Metrics.windowRms(bpOutMix, window: window)
        // mid-band (speech) energies for the dip check
        let midClean = Metrics.windowRms(Metrics.bandPass(oc, low: 300, high: 3400), window: window)
        let midMix = Metrics.windowRms(Metrics.bandPass(om, low: 300, high: 3400), window: window)
        let sorted = eExcess.sorted()
        let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
        let threshold = max(median * 4.0, 0.003)
        var inNum = 0.0, inDen = 0.0, outNum = 0.0, outDen = 0.0, midN = 0.0, midD = 0.0
        var windows = 0
        for i in 0..<eExcess.count where eExcess[i] > threshold {
            let cm = max(eClean[i], 1e-9), mm = max(eMix[i], 1e-9)
            inNum += mm * mm; inDen += cm * cm
            let ocm = max(eOutClean[i], 1e-9), omm = max(eOutMix[i], 1e-9)
            outNum += omm * omm; outDen += ocm * ocm
            if i < midClean.count && i < midMix.count {
                midN += midMix[i] * midMix[i]; midD += midClean[i] * midClean[i]
            }
            windows += 1
        }
        guard windows > 0, inDen > 0, outDen > 0 else { return (0, 0, 0, 0) }
        return (10 * log10(inNum / inDen), 10 * log10(outNum / outDen), windows, 10 * log10(max(midN, 1e-12) / max(midD, 1e-12)))
    }

    /// Noise floor while nobody is talking: level of the noisy signal and of the processed
    /// output in the 20 ms windows where the clean speech is silent (< -45 dBFS).
    private func pauseNoise(clean: [Float], mix: [Float], outClean: [Float], outMix: [Float]) -> (inDb: Double, outDb: Double, cleanOutDb: Double, windows: Int) {
        let n = min(clean.count, mix.count, outClean.count, outMix.count)
        let window = 960
        let eClean = Metrics.windowRms(Array(clean.prefix(n)), window: window)
        let eMix = Metrics.windowRms(Array(mix.prefix(n)), window: window)
        let eOut = Metrics.windowRms(Array(outMix.prefix(n)), window: window)
        let eOutClean = Metrics.windowRms(Array(outClean.prefix(n)), window: window)
        var inE = 0.0, outE = 0.0, cleanE = 0.0
        var count = 0
        for i in 0..<eClean.count where eClean[i] < 0.0056 { // < -45 dBFS
            // Only settle-time pauses: the 100 ms before this window must also have been quiet.
            // (Right after a word the gate still holds open for its hold time and the leveler
            // keeps its boost, so those windows measure the tail, not the noise floor.)
            var settled = true
            let back = max(0, i - 5)
            for j in back..<i where eClean[j] > 0.02 { settled = false; break }
            if !settled { continue }
            inE += eMix[i] * eMix[i]; outE += eOut[i] * eOut[i]; cleanE += eOutClean[i] * eOutClean[i]
            count += 1
        }
        guard count > 0 else { return (-200, -200, -200, 0) }
        return (10 * log10(max(inE / Double(count), 1e-20)), 10 * log10(max(outE / Double(count), 1e-20)),
                10 * log10(max(cleanE / Double(count), 1e-20)), count)
    }

    // MARK: - The most important case: typing while speaking

    func testTypingWhileSpeakingIsSuppressed() {
        let (speech, _) = Fixture.samples("speech")
        let (mix, _) = Fixture.samples("speech_with_typing")
        let clicks = residual(mix, speech)
        let inExcess = Spectrum.bandRmsDb(clicks, lowHz: clickBand.low, highHz: clickBand.high, rate: rate)

        for profile in [ProcessingProfile.natural, .balanced, .maximum, .teaching] {
            let cfg = profile.presetConfig
            let cleanOut = aligned(speech, cfg)
            let mixOut = aligned(mix, cfg)
            let leak = residual(mixOut, cleanOut)
            let leakDb = Spectrum.bandRmsDb(leak, lowHz: clickBand.low, highHz: clickBand.high, rate: rate)
            let reduction = inExcess - leakDb
            let mixVsClean = Metrics.correlation(cleanOut, mixOut, range: 24000..<min(cleanOut.count, mixOut.count, 96000 * 4))
            let prom = clickProminence(clean: speech, mix: mix, outClean: cleanOut, outMix: mixOut)
            print(String(format: "TYPING %-9@ click-band excess in %.1f → leak %.1f dBFS (%.1f dB reduction) | prominence during clicks: in %.1f dB → out %.1f dB (suppressed %.1f dB) over %d windows | speech mid-band dip during clicks %+.1f dB | corr(cleanOut, mixOut)=%.3f",
                         profile.displayName, inExcess, leakDb, reduction, prom.inDb, prom.outDb, prom.inDb - prom.outDb, prom.windows, prom.midDipDb, mixVsClean))
            XCTAssertTrue(leak.allSatisfy { $0.isFinite })
            XCTAssertGreaterThan(prom.inDb, 5.0, "\(profile.displayName): the fixture must actually make clicks prominent in the input")
            XCTAssertGreaterThan(reduction, 5.0, "\(profile.displayName): typing leakage while speaking must drop ≥ 5 dB in the 2.5–9 kHz band")
            // Per-profile ceiling for how far the clicks may still stick out of the output
            // (measured 2.4 / 1.3 / 0.8 / 0.4 dB for Natural / Balanced / Maximum / Teaching).
            let limit: Double = [.natural: 2.6, .balanced: 1.6, .maximum: 1.1, .teaching: 0.8][profile] ?? 1.0
            XCTAssertLessThan(prom.outDb, limit, "\(profile.displayName): clicks must not stick out of the processed speech (out prominence \(prom.outDb) dB, limit \(limit))")
            XCTAssertGreaterThan(prom.inDb - prom.outDb, 3.0, "\(profile.displayName): at least 3 dB of click prominence must be removed")
            XCTAssertGreaterThan(mixVsClean, 0.6, "\(profile.displayName): speech must survive when typing is present")
        }
    }

    func testTypingTransientStageOnVsOff() {
        let (speech, _) = Fixture.samples("speech")
        let (mix, _) = Fixture.samples("speech_with_typing")
        let clicks = residual(mix, speech)
        let inExcess = Spectrum.bandRmsDb(clicks, lowHz: clickBand.low, highHz: clickBand.high, rate: rate)
        for profile in [ProcessingProfile.balanced, .teaching] {
            var on = profile.presetConfig
            on.transientEnabled = true
            var off = profile.presetConfig
            off.transientEnabled = false
            let cleanOut = aligned(speech, off)
            let leakOn = residual(aligned(mix, on), aligned(speech, on))
            let leakOff = residual(aligned(mix, off), aligned(speech, off))
            let onDb = Spectrum.bandRmsDb(leakOn, lowHz: clickBand.low, highHz: clickBand.high, rate: rate)
            let offDb = Spectrum.bandRmsDb(leakOff, lowHz: clickBand.low, highHz: clickBand.high, rate: rate)
            print(String(format: "TRANSIENT %-9@ typing excess %.1f dBFS → leak with transient %.1f dB, without %.1f dB (stage contributes %.1f dB) | off-path vs clean corr=%.3f",
                         profile.displayName, inExcess, onDb, offDb, offDb - onDb,
                         Metrics.correlation(speech, cleanOut, range: 24000..<96000)))
            XCTAssertLessThanOrEqual(onDb, offDb + 0.5, "\(profile.displayName): the transient stage must not make typing leakage worse")
            XCTAssertGreaterThan(offDb - onDb, 1.5, "\(profile.displayName): the transient suppressor should remove ≥ 1.5 dB beyond RNNoise alone")
        }
    }

    func testClicksOnlyAreSuppressed() {
        let (clicks, _) = Fixture.samples("clicks")
        let inTotal = Spectrum.totalRmsDb(clicks)
        let inBand = Spectrum.bandRmsDb(clicks, lowHz: clickBand.low, highHz: clickBand.high, rate: rate)
        for profile in [ProcessingProfile.balanced, .teaching] {
            let out = aligned(clicks, profile.presetConfig)
            let outTotal = Spectrum.totalRmsDb(Array(out.prefix(clicks.count)))
            let outBand = Spectrum.bandRmsDb(Array(out.prefix(clicks.count)), lowHz: clickBand.low, highHz: clickBand.high, rate: rate)
            print(String(format: "CLICKS-ONLY %-9@ in %.1f dBFS → out %.1f dBFS (%.1f dB) | click band %.1f → %.1f dBFS (%.1f dB)",
                         profile.displayName, inTotal, outTotal, inTotal - outTotal, inBand, outBand, inBand - outBand))
            XCTAssertTrue(out.allSatisfy { $0.isFinite })
            XCTAssertGreaterThan(inBand - outBand, 12.0, "\(profile.displayName): clicks-only must be strongly attenuated")
        }
    }

    func testMouseClicksWhileSpeaking() {
        let (speech, _) = Fixture.samples("speech")
        let (mix, _) = Fixture.samples("speech_with_mouse")
        let excess = residual(mix, speech)
        let inExcess = Spectrum.bandRmsDb(excess, lowHz: 800, highHz: 9000, rate: rate)
        for profile in [ProcessingProfile.balanced, .maximum] {
            let cleanOut = aligned(speech, profile.presetConfig)
            let mixOut = aligned(mix, profile.presetConfig)
            let leak = residual(mixOut, cleanOut)
            let leakDb = Spectrum.bandRmsDb(leak, lowHz: 800, highHz: 9000, rate: rate)
            print(String(format: "MOUSE %-9@ excess %.1f dBFS → leak %.1f dBFS = %.1f dB reduction",
                         profile.displayName, inExcess, leakDb, inExcess - leakDb))
            XCTAssertGreaterThan(inExcess - leakDb, 3.0, "\(profile.displayName): mouse click leakage should drop ≥ 3 dB")
        }
    }

    func testStationaryFanNoiseIsSuppressed() {
        let (fan, _) = Fixture.samples("fan")
        let inTotal = Spectrum.totalRmsDb(fan)
        let inBand = Spectrum.bandRmsDb(fan, lowHz: fanBand.low, highHz: fanBand.high, rate: rate)
        for profile in [ProcessingProfile.balanced, .maximum, .natural] {
            let out = aligned(fan, profile.presetConfig)
            let outTotal = Spectrum.totalRmsDb(Array(out.prefix(fan.count)))
            let outBand = Spectrum.bandRmsDb(Array(out.prefix(fan.count)), lowHz: fanBand.low, highHz: fanBand.high, rate: rate)
            print(String(format: "FAN %-9@ in %.1f dBFS → out %.1f dBFS (%.1f dB) | 60–420 Hz %.1f → %.1f dBFS (%.1f dB)",
                         profile.displayName, inTotal, outTotal, inTotal - outTotal, inBand, outBand, inBand - outBand))
            XCTAssertTrue(out.allSatisfy { $0.isFinite })
            XCTAssertGreaterThan(inTotal - outTotal, 15.0, "\(profile.displayName): stationary fan noise must drop ≥ 15 dB")
        }
    }

    func testFanUnderSpeech() {
        let (speech, _) = Fixture.samples("speech")
        let (mix, _) = Fixture.samples("speech_with_fan")
        let excess = residual(mix, speech)
        let inTotal = Spectrum.totalRmsDb(excess)
        let inBand = Spectrum.bandRmsDb(excess, lowHz: fanBand.low, highHz: fanBand.high, rate: rate)
        for profile in [ProcessingProfile.balanced, .maximum] {
            let cleanOut = aligned(speech, profile.presetConfig)
            let mixOut = aligned(mix, profile.presetConfig)
            // 1. Noise floor in the pauses between words (20 ms windows where the clean speech is silent).
            let pauses = pauseNoise(clean: speech, mix: mix, outClean: cleanOut, outMix: mixOut)
            // 2. Low-band (60–420 Hz) noise during pauses, band-limited.
            let mixLow = Metrics.bandPass(Array(mix.prefix(speech.count)), low: fanBand.low, high: fanBand.high)
            let outLow = Metrics.bandPass(Array(mixOut.prefix(speech.count)), low: fanBand.low, high: fanBand.high)
            let cleanLow = Metrics.bandPass(Array(cleanOut.prefix(speech.count)), low: fanBand.low, high: fanBand.high)
            let cleanSpec = Metrics.windowRms(Array(speech.prefix(speech.count)), window: 960)
            let eMixLow = Metrics.windowRms(mixLow, window: 960)
            let eOutLow = Metrics.windowRms(outLow, window: 960)
            var inLow = 0.0, outLowE = 0.0, count = 0
            var settledWindows = 0
            for i in 0..<cleanSpec.count where i < eMixLow.count && i < eOutLow.count && cleanSpec[i] < 0.0056 {
                var settled = true
                let back = max(0, i - 5)
                for j in back..<i where cleanSpec[j] > 0.02 { settled = false; break }
                if !settled { continue }
                inLow += eMixLow[i] * eMixLow[i]; outLowE += eOutLow[i] * eOutLow[i]; count += 1
                settledWindows += 1
            }
            _ = cleanLow
            let inLowDb = 10 * log10(max(inLow / Double(max(count, 1)), 1e-20))
            let outLowDb = 10 * log10(max(outLowE / Double(max(count, 1)), 1e-20))
            let corr = Metrics.correlation(cleanOut, mixOut, range: 24000..<min(cleanOut.count, mixOut.count, 96000 * 4))
            print(String(format: "FAN-UNDER-SPEECH %-9@ pause noise: in %.1f → out %.1f dBFS (%.1f dB) over %d windows | 60–420 Hz pauses %.1f → %.1f dBFS (%.1f dB) | corr(cleanOut, mixOut)=%.3f",
                         profile.displayName, pauses.inDb, pauses.outDb, pauses.inDb - pauses.outDb, pauses.windows,
                         inLowDb, outLowDb, inLowDb - outLowDb, corr))
            XCTAssertGreaterThan(corr, 0.5, "\(profile.displayName): speech must survive fan noise")
            XCTAssertGreaterThan(pauses.inDb - pauses.outDb, 5.0, "\(profile.displayName): fan noise in the pauses should drop ≥ 5 dB")
            XCTAssertGreaterThan(inLowDb - outLowDb, 5.0, "\(profile.displayName): low-band fan rumble in pauses should drop ≥ 5 dB")
            XCTAssertGreaterThan(settledWindows, 20, "the fixture should contain enough settled pauses")
            XCTAssertGreaterThan(inTotal - inBand, -60) // sanity: whole-signal noise was measured
        }
    }

    func testSpeechIsPreservedAcrossProfiles() {
        let (speech, _) = Fixture.samples("speech")
        for profile in ProcessingProfile.allCases {
            let out = aligned(speech, profile.presetConfig)
            XCTAssertTrue(out.allSatisfy { $0.isFinite }, "\(profile.displayName) finite")
            XCTAssertLessThanOrEqual(Metrics.peak(out), 0.999, "\(profile.displayName) limiter ceiling")
            let r = speechPreservation(label: "SPEECH \(profile.displayName)", processed: out, clean: speech)
            XCTAssertGreaterThan(r.corr, 0.45, "\(profile.displayName): processed speech must stay correlated with the original")
            XCTAssertGreaterThan(r.bandRatioDb, -9.0, "\(profile.displayName): speech band must not be gutted")
            XCTAssertLessThan(r.bandRatioDb, 12.0, "\(profile.displayName): speech band must not be blown up")
        }
    }

    func testProfilesScaleNoiseReduction() {
        // Fan-only suppression must increase monotonically Natural < Balanced < Maximum
        // (measured 15.8 / 30.0 / 41.2 dB). This is what makes the profiles meaningfully different.
        let (fan, _) = Fixture.samples("fan")
        var reductions: [ProcessingProfile: Double] = [:]
        for profile in [ProcessingProfile.natural, .balanced, .maximum] {
            let out = aligned(fan, profile.presetConfig)
            let reduction = Spectrum.totalRmsDb(fan) - Spectrum.totalRmsDb(Array(out.prefix(fan.count)))
            reductions[profile] = reduction
            print(String(format: "PROFILE-FAN %-9@ %.1f dB reduction", profile.displayName, reduction))
            XCTAssertTrue(out.allSatisfy { $0.isFinite })
        }
        XCTAssertLessThan(reductions[.natural]!, reductions[.balanced]! - 5.0, "Balanced must cut more fan noise than Natural")
        XCTAssertLessThan(reductions[.balanced]!, reductions[.maximum]! - 5.0, "Maximum must cut more fan noise than Balanced")
    }

    func testBypassIsTransparentSanitizedPassthrough() {
        // Bypass skips every enhancement stage (HPF, RNNoise, transient suppressor, gate, leveler,
        // limiter, mute) but still runs the signal through the zero-delay resamplers, whose
        // anti-imaging filter has a 0.90 × Nyquist cutoff. Expect a phase-aligned passthrough
        // with only inaudible top-octave roll-off, not bit equality.
        let (mix, _) = Fixture.samples("speech_with_typing")
        var cfg = ProcessingProfile.maximum.presetConfig
        cfg.bypass = true
        let out = aligned(mix, cfg)
        let n = min(out.count, mix.count)
        let corr = Metrics.correlation(mix, out, range: 24000..<min(n, 96000 * 4))
        let inRms = Spectrum.totalRmsDb(Array(mix.prefix(n)))
        let outRms = Spectrum.totalRmsDb(Array(out.prefix(n)))
        let inHf = Spectrum.bandRmsDb(Array(mix.prefix(n)), lowHz: 8000, highHz: 20000, rate: rate)
        let outHf = Spectrum.bandRmsDb(Array(out.prefix(n)), lowHz: 8000, highHz: 20000, rate: rate)
        print(String(format: "BYPASS corr=%.6f | RMS %.2f → %.2f dBFS (%+.2f dB) | 8–20 kHz %.1f → %.1f dBFS (%+.1f dB) | peak %.3f",
                     corr, inRms, outRms, outRms - inRms, inHf, outHf, outHf - inHf, Metrics.peak(out)))
        XCTAssertGreaterThan(corr, 0.999, "bypass must remain phase-aligned with the input")
        XCTAssertEqual(outRms - inRms, 0, accuracy: 0.5, "bypass must not change level")
        XCTAssertLessThan(abs(outHf - inHf), 3.0, "bypass resampler roll-off must stay small")
        // The typing clicks are still present: bypass does not suppress anything.
        let excess = Metrics.correlation(residual(mix, { let (s, _) = Fixture.samples("speech"); return s }()), residual(out, aligned({ let (s, _) = Fixture.samples("speech"); return s }(), cfg)))
        XCTAssertGreaterThan(excess, 0.9, "bypass must leave the keyboard clicks in the signal")
    }
}
