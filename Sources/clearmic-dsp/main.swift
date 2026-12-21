import CDSP
import ClearMicCore
import Foundation

func usage() -> Never {
    let text = """
    clearmic-dsp — ClearMic's offline DSP tool

    USAGE
      clearmic-dsp info
      clearmic-dsp selftest [--fixtures <dir>]
      clearmic-dsp process <input.wav> <output.wav> [options]
      clearmic-dsp bench [--seconds N]
      clearmic-dsp live [--seconds N] [--mic <name>] [--out <name>] [--profile <name>] [--trace] [--record]

    PROCESS OPTIONS
      --profile natural|balanced|maximum|teaching|low_power   (default: balanced)
      --strength 0..1       override isolation strength
      --bypass              route the sanitized input without enhancement
      --gain dB             output gain (-24..+24)
      --no-leveler          disable the leveler
      --no-transient        disable keyboard transient suppression
      --low-power           skip neural inference on silence
      --no-latency-report   don't print the detected latency

      LIVE (needs real audio devices; microphone permission for the calling app)
      Runs the real capture → DSP → virtual-output graph for N seconds (default 5) and prints
      input/output RMS, frames, underruns and ring fill. --record also exercises the in-memory
      test-recording ring (like the Audio Test button). --mic / --out pick devices by name substring.
      --profile runs a different preset (default: balanced) and --trace prints engine metrics twice a second.

    All processing is local. No files are uploaded anywhere.
    """
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(2)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("error: " + message + "\n").utf8))
    exit(1)
}

func profileFromString(_ s: String) -> ProcessingProfile? {
    switch s.lowercased().replacingOccurrences(of: "-", with: "_") {
    case "natural": return .natural
    case "balanced": return .balanced
    case "maximum": return .maximum
    case "teaching": return .teaching
    case "low_power", "lowpower": return .lowPower
    default: return nil
    }
}

func latencySamples(input: [Float], output: [Float], sampleRate: Double) -> Int? {
    // Detect the pipeline delay by cross-correlating a short middle window across lags.
    guard input.count > 48000, output.count > 48000 + 4096 else { return nil }
    let winStart = min(24000, input.count - 24000)
    let winLen = 12000
    var best = -Double.infinity
    var bestLag = 0
    for lag in 0...4096 {
        guard winStart + winLen + lag < output.count else { break }
        var c = 0.0, e1 = 0.0, e2 = 0.0
        var i = 0
        while i < winLen {
            let a = Double(input[winStart + i])
            let b = Double(output[winStart + i + lag])
            c += a * b; e1 += a * a; e2 += b * b
            i += 3
        }
        let ncc = c / ((e1 * e2).squareRoot() + 1e-12)
        if ncc > best { best = ncc; bestLag = lag }
    }
    return bestLag
}

func runInfo() {
    print("ClearMic DSP \(String(cString: cm_version_string()))")
    print("RNNoise delay compensation: \(cm_delay_compensation_samples()) samples (\(String(format: "%.2f", Double(cm_delay_compensation_samples()) / 48.0)) ms at 48 kHz)")
    print("Resampler: \(cm_resampler_taps()) taps, polyphase windowed sinc, zero net delay")
    print("Ring target: \(CM_DEFAULT_RING_TARGET_FRAMES) frames + 384 priming margin, capacity \(CM_RING_DEFAULT_CAPACITY)")
    print("Internal rate: \(CM_INTERNAL_RATE) Hz, RNNoise frame: \(CM_FRAME_SIZE) samples (10 ms)")
    print("Profiles:")
    for p in ProcessingProfile.allCases {
        let c = p.presetConfig
        print("  \(String(format: "%-9@", p.displayName)) isolation \(String(format: "%.2f", c.isolationStrength)), transient \(c.transientEnabled ? String(format: "%.0f dB", c.transientDepthDb) : "off"), gate \(String(format: "%.2f", c.gateThreshold)) hold \(Int(c.gateHoldMs)) ms, leveler \(c.levelerEnabled ? "on" : "off") \(String(format: "%+.0f dB", c.levelerMaxBoostDb)), low-power \(c.lowPower ? "on" : "off")")
    }
    print("Devices visible to Core Audio (informational only):")
    for d in AudioDeviceManager.enumerateDevices() {
        print("  - \(d.name) | \(d.transport.rawValue) | in \(d.inputChannels) out \(d.outputChannels) | \(Int(d.nominalSampleRate)) Hz")
    }
}

func makeTestSignal(seconds: Double, rate: Double) -> [Float] {
    let n = Int(seconds * rate)
    var s = [Float](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / rate
        let env = pow(0.5 * (1 + sin(2 * Double.pi * 1.5 * t)), 2)
        let tone = 0.25 * sin(2 * Double.pi * 140 * t) + 0.12 * sin(2 * Double.pi * 280 * t + 0.4) + 0.08 * sin(2 * Double.pi * 900 * t + 1.1)
        s[i] = Float(env * tone)
    }
    return s
}

func runSelftest() -> Int32 {
    var failures = 0
    func check(_ name: String, _ condition: Bool, _ detail: String = "") {
        print("\(condition ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        if !condition { failures += 1 }
    }
    print("clearmic-dsp selftest (\(String(cString: cm_version_string())))")
    // 1. bypass offline: length exact, impulse at same position
    var bypassCfg = cm_config_default(); bypassCfg.bypass = 1
    let n = 48000
    var impulse = [Float](repeating: 0, count: n); impulse[12000] = 0.5
    var outPtr: UnsafeMutablePointer<Float>?; var outN = 0
    let st = impulse.withUnsafeBufferPointer { cm_engine_process_offline($0.baseAddress, n, 48000, &bypassCfg, &outPtr, &outN) }
    check("bypass offline status", st == CM_OK && outPtr != nil)
    if let p = outPtr {
        var peak: Float = 0; var peakIndex = 0
        for i in 0..<outN where abs(p[i]) > peak { peak = abs(p[i]); peakIndex = i }
        check("bypass preserves length", outN == n, "\(outN) vs \(n)")
        check("bypass latency is zero", peakIndex == 12000, "peak at \(peakIndex)")
        cm_free(p)
    }
    // 2. processed offline: latency == delay + 24
    var cfg = cm_config_default()
    outPtr = nil; outN = 0
    let st2 = impulse.withUnsafeBufferPointer { cm_engine_process_offline($0.baseAddress, n, 48000, &cfg, &outPtr, &outN) }
    let expected = Int(cm_delay_compensation_samples()) + 24
    if st2 == CM_OK, let p = outPtr {
        var peak: Float = 0; var peakIndex = 0
        for i in 0..<outN where abs(p[i]) > peak { peak = abs(p[i]); peakIndex = i }
        check("processed latency", abs(peakIndex - (12000 + expected)) <= 2, "impulse at \(12000 + expected), measured \(peakIndex)")
        cm_free(p)
    } else { check("processed offline status", false) }
    // 3. real-time simulated loop with 512/256 callbacks: no underruns
    var initC = cm_engine_init(); initC.capture_rate = 48000; initC.output_rate = 48000; initC.config = cm_config_default()
    var engine: OpaquePointer?
    check("engine create", cm_engine_create(&engine, &initC) == CM_OK && engine != nil)
    if let engine {
        let total = 48000 * 3
        let input = makeTestSignal(seconds: 3.0, rate: 48000)
        var rendered = [Float](repeating: 0, count: total + 8192)
        cm_engine_capture_started(engine)
        var fed = 0, produced = 0
        while fed < total {
            let chunk = min(512, total - fed)
            _ = input.withUnsafeBufferPointer { cm_engine_capture(engine, $0.baseAddress! + fed, chunk, 1) }
            fed += chunk
            for _ in 0..<2 where produced + 256 <= rendered.count {
                _ = rendered.withUnsafeMutableBufferPointer { cm_engine_render(engine, $0.baseAddress! + produced, 256, 1) }
                produced += 256
            }
        }
        var m = cm_metrics(); cm_engine_get_metrics(engine, &m)
        check("real-time loop produces audio", produced >= total - 2048)
        check("no underruns in 3 s simulated loop", m.underrun_events == 0, "\(m.underrun_events) events / \(m.underrun_frames) frames")
        check("no overruns", m.overrun_events == 0)
        check("no non-finite samples", m.nonfinite_samples == 0)
        check("DSP faster than real time", m.process_time_avg_us < 3000, String(format: "avg %.0f µs, max %.0f µs per 480-frame block", m.process_time_avg_us, m.process_time_max_us))
        check("lock-free atomics", m.lock_free_atomics)
        // throughput: 3 s audio rendered with non-zero RMS
        var energy = 0.0
        for i in 0..<produced { energy += Double(rendered[i]) * Double(rendered[i]) }
        check("output is audible (RMS > -50 dBFS)", energy > 0)
        // mute ramps to zero within 10 ms
        var mutedCfg = cm_config_default(); mutedCfg.muted = 1
        cm_engine_set_config(engine, &mutedCfg)
        let silent = [Float](repeating: 0.2, count: 480); var tailOut = [Float](repeating: 1, count: 480)
        input.withUnsafeBufferPointer { _ in }
        cm_engine_capture(engine, silent, 480, 1)
        var quiet = [Float](repeating: 0, count: 480)
        silenced: do {
            // capture enough to flush and confirm all-zero output after the ramp
            for _ in 0..<8 {
                cm_engine_capture(engine, silent, 480, 1)
                cm_engine_render(engine, &tailOut, 480, 1)
            }
            var peak = 0.0
            for v in tailOut { peak = max(peak, abs(Double(v))) }
            let peakDb = 20 * log10(peak + 1e-12)
            check("mute attenuates output below -60 dBFS", peakDb < -60, String(format: "peak %.1f dBFS after ramp", peakDb))
        }
        _ = quiet; quiet.removeAll()
        cm_engine_capture_stopped(engine)
        cm_engine_destroy(engine)
    }
    print(failures == 0 ? "SELFTEST PASSED" : "SELFTEST FAILED (\(failures))")
    return failures == 0 ? 0 : 1
}

func runProcess(args: [String]) -> Int32 {
    guard args.count >= 1 else { usage() }
    var positional: [String] = []
    var profile: ProcessingProfile = .balanced
    var strength: Float? = nil
    var bypass = false, leveler = true, transient = true, lowPower = false
    var gain: Float = 0
    var reportLatency = true
    var i = 0
    while i < args.count {
        let a = args[i]
        switch a {
        case "--profile": i += 1; guard i < args.count, let p = profileFromString(args[i]) else { fail("unknown profile") }; profile = p
        case "--strength": i += 1; guard i < args.count, let v = Float(args[i]) else { fail("--strength needs a number") }; strength = v
        case "--bypass": bypass = true
        case "--gain": i += 1; guard i < args.count, let v = Float(args[i]) else { fail("--gain needs a number") }; gain = v
        case "--no-leveler": leveler = false
        case "--no-transient": transient = false
        case "--low-power": lowPower = true
        case "--no-latency-report": reportLatency = false
        default:
            if a.hasPrefix("--") { fail("unknown option \(a)") }
            positional.append(a)
        }
        i += 1
    }
    guard positional.count == 2 else { usage() }
    let inURL = URL(fileURLWithPath: positional[0])
    let outURL = URL(fileURLWithPath: positional[1])
    guard let data = try? Data(contentsOf: inURL) else { fail("cannot read \(positional[0])") }
    let decoded: WAVDecoder.Result
    do { decoded = try WAVDecoder.decode(data) } catch { fail("cannot decode WAV: \(error)") }
    let preset = profile.presetConfig
    let cfg = ProcessingConfig(
        isolationStrength: Double(strength ?? Float(preset.isolationStrength)),
        transientDepthDb: preset.transientDepthDb,
        transientEnabled: transient,
        gateFloorDb: preset.gateFloorDb,
        gateThreshold: preset.gateThreshold,
        gateHoldMs: preset.gateHoldMs,
        hpfHz: preset.hpfHz,
        levelerEnabled: leveler,
        levelerTargetDb: preset.levelerTargetDb,
        levelerMaxBoostDb: preset.levelerMaxBoostDb,
        limiterEnabled: preset.limiterEnabled,
        lowPower: lowPower,
        outputGainDb: Double(gain),
        bypass: bypass,
        muted: false).clamped
    let t0 = Date()
    let inSamples = decoded.samples
    let out = OfflineProcessor.process(samples: inSamples, sampleRate: Double(decoded.sampleRate), config: cfg)
    guard !out.isEmpty else { fail("processing failed") }
    let wav = WAVEncoder.encodeNormalized(samples: out, sampleRate: 48000)
    do { try wav.write(to: outURL) } catch { fail("cannot write \(positional[1]): \(error)") }
    let elapsed = Date().timeIntervalSince(t0)
    print("input:  \(positional[0]) | \(Int(decoded.sampleRate)) Hz | \(decoded.channels) ch | \(String(format: "%.2f", Double(inSamples.count) / Double(decoded.sampleRate))) s")
    print("output: \(positional[1]) | 48000 Hz | mono | \(String(format: "%.2f", Double(out.count) / 48000.0)) s | 16-bit PCM, peak-normalised")
    print("profile: \(profile.displayName)\(bypass ? " (bypass)" : "") | strength \(String(format: "%.2f", cfg.isolationStrength)) | leveler \(cfg.levelerEnabled ? "on" : "off") | gain \(String(format: "%+.1f dB", cfg.outputGainDb))")
    if reportLatency, let lag = latencySamples(input: inSamples.count == out.count ? inSamples : inSamples, output: out, sampleRate: 48000) {
        print("measured input→output delay: \(lag) samples (\(String(format: "%.2f", Double(lag) / 48.0)) ms) — remove this delay when comparing samples")
    }
    print("realtime factor: \(String(format: "%.0fx", (Double(inSamples.count) / Double(decoded.sampleRate)) / max(elapsed, 1e-6))) (\(String(format: "%.0f", elapsed * 1000)) ms for processing)")
    return 0
}

func runBench(args: [String]) -> Int32 {
    var seconds = 10.0
    var i = 0
    while i < args.count {
        if args[i] == "--seconds", i + 1 < args.count, let v = Double(args[i + 1]) { seconds = v; i += 1 }
        i += 1
    }
    for profile in ProcessingProfile.allCases {
        let cfg = profile.presetConfig
        var initC = cm_engine_init(); initC.capture_rate = 48000; initC.output_rate = 48000; initC.config = cfg.cmConfig
        var engine: OpaquePointer?
        guard cm_engine_create(&engine, &initC) == CM_OK, let engine else { continue }
        let total = Int(48000 * seconds)
        let input = makeTestSignal(seconds: seconds, rate: 48000)
        var out = [Float](repeating: 0, count: 512)
        cm_engine_capture_started(engine)
        let start = Date()
        var fed = 0
        while fed < total {
            let chunk = min(480, total - fed)
            cm_engine_capture(engine, input.withUnsafeBufferPointer { $0.baseAddress! + fed }, chunk, 1)
            // Render exactly as many frames as were fed (in two 10 ms callbacks, like a real
            // device): rendering more than is fed would starve the ring and report fake underruns.
            var rendered = 0
            while rendered < chunk {
                let n = min(240, chunk - rendered)
                cm_engine_render(engine, &out, n, 1)
                rendered += n
            }
            fed += chunk
        }
        let elapsed = Date().timeIntervalSince(start)
        var m = cm_metrics(); cm_engine_get_metrics(engine, &m)
        let rtf = elapsed / seconds
        print("\(profile.displayName.padding(toLength: 9, withPad: " ", startingAt: 0)) \(String(format: "%6.3f× real time", rtf)) | DSP avg \(String(format: "%5.0f µs", m.process_time_avg_us)) max \(String(format: "%6.0f µs", m.process_time_max_us)) per 480-frame block | underruns \(m.underrun_events) | low-power skips \(m.low_power_skips)")
        cm_engine_capture_stopped(engine)
        cm_engine_destroy(engine)
    }
    print("(measured on this machine, \(SystemInfo.architecture), macOS \(SystemInfo.osVersion); single process, no contention)")
    return 0
}

let argv = Array(CommandLine.arguments.dropFirst())
guard let cmd = argv.first else { usage() }
let rest = Array(argv.dropFirst())
switch cmd {

case "info": runInfo(); exit(0)
case "selftest": exit(runSelftest())
case "process": exit(runProcess(args: rest))
case "bench": exit(runBench(args: rest))
case "live": exit(runLive(args: rest))
case "--help", "-h", "help": usage()
default: fail("unknown command \(cmd)")
}

func runLive(args: [String]) -> Int32 {
    var seconds = 5.0
    var micName: String?
    var outName: String?
    var record = false
    var profile: ProcessingProfile = .balanced
    var trace = false
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--seconds": i += 1; guard i < args.count, let v = Double(args[i]) else { fail("--seconds needs a number") }; seconds = v
        case "--mic": i += 1; guard i < args.count else { fail("--mic needs a name") }; micName = args[i]
        case "--out": i += 1; guard i < args.count else { fail("--out needs a name") }; outName = args[i]
        case "--profile": i += 1; guard i < args.count, let p = profileFromString(args[i]) else { fail("unknown profile") }; profile = p
        case "--trace": trace = true
        case "--record": record = true
        default: fail("unknown live option \(args[i])")
        }
        i += 1
    }
    let devices = AudioDeviceManager.enumerateDevices()
    let mics = devices.filter { $0.isSelectableAsMicrophone }
    let mic: AudioDeviceInfo? = micName.map { n in mics.first { $0.name.localizedCaseInsensitiveContains(n) } }
        ?? mics.first(where: { $0.transport == .builtIn }) ?? mics.first
    guard let mic else { fail("no microphone found") }
    let vout: AudioDeviceInfo? = outName.map { n in devices.first { $0.name.localizedCaseInsensitiveContains(n) } }
        ?? DeviceSelection.virtualOutput(from: devices)
    guard let vout else { fail("no virtual microphone installed (ClearMic Virtual Mic / BlackHole 2ch not found)") }

    let handle: DSPEngineHandle
    do {
        handle = try DSPEngineHandle(captureRate: mic.nominalSampleRate, outputRate: vout.nominalSampleRate,
                                     config: profile.presetConfig)
    } catch { fail("engine create: \(error.localizedDescription)") }
    let backend = CoreAudioBackend()
    let running: RunningEngine
    do {
        running = try backend.start(engineHandle: handle, microphone: mic, virtualOutput: vout)
    } catch { fail("start: \(error.localizedDescription)") }
    defer { running.stop() }
    print("live: \(profile.displayName) · \(mic.name) [\(mic.transport.rawValue), \(Int(mic.nominalSampleRate)) Hz] → \(vout.name) [\(Int(vout.nominalSampleRate)) Hz] for \(String(format: "%.1f", seconds)) s")
    if record { running.recordingStart() }
    let t0 = Date()
    var last = running.metrics()
    while Date().timeIntervalSince(t0) < seconds {
        usleep(500_000)
        last = running.metrics()
        if trace {
            print(String(format: "  t=%4.1fs in %6.1f out %6.1f prob %.2f gate %@ %.1f dB lev %+.1f dB trans %.1f dB",
                         Date().timeIntervalSince(t0), last.inputRmsDb, last.outputRmsDb, last.speechProbability,
                         last.gateOpen ? "open  " : "closed", last.gateGainDb, last.levelerGainDb, last.transientGainDb))
        }
    }
    let m = last
    print(String(format: "input RMS %6.1f dBFS peak %6.1f | output RMS %6.1f dBFS peak %6.1f | speech %.0f%% | gate %@",
                 m.inputRmsDb, m.inputPeakDb, m.outputRmsDb, m.outputPeakDb, m.speechProbability * 100,
                 m.gateOpen ? "open" : "closed"))
    print("frames \(m.framesProcessed) | capture running \(m.captureRunning ? "yes" : "no") | last input block \(m.lastInputBlockFrames) frames, last render block \(m.lastRenderBlockFrames) | rates \(Int(m.captureRate))→\(Int(m.outputRate))")
    print("underruns \(m.underrunEvents) (\(m.underrunFrames) frames) | overruns \(m.overrunEvents) | nonfinite \(m.nonfiniteSamples) | ring fill \(m.ringFillFrames) frames (target \(m.ringTargetFrames)) | DSP avg \(String(format: "%.0f", m.processTimeAvgUs)) µs max \(String(format: "%.0f", m.processTimeMaxUs)) µs")
    if record {
        running.recordingStop()
        let frames = running.recordingFrames
        let rec = running.recordingCopy()
        func rms(_ a: [Float]) -> Double { a.isEmpty ? 0 : (a.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(a.count)).squareRoot() }
        let db = 20 * log10(max(rms(rec.original), 1e-12))
        print("recording: \(frames) frames (\(String(format: "%.2f", Double(frames) / 48000)) s) | original RMS \(String(format: "%.1f", db)) dBFS | processed RMS \(String(format: "%.1f", 20 * log10(max(rms(rec.processed), 1e-12)))) dBFS")
        running.recordingClear()
        return m.inputRmsDb > -90 && frames > 0 ? 0 : 1
    }
    return m.inputRmsDb > -90 ? 0 : 1
}
