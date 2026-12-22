import CDSP
import Foundation

public enum DSPError: Error, LocalizedError, Equatable {
    case invalidSampleRate(Double)
    case modelInitializationFailed
    case outOfMemory
    case engineFailure(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSampleRate(let rate): return "Unsupported sample rate: \(Int(rate)) Hz"
        case .modelInitializationFailed: return "RNNoise model failed to initialize"
        case .outOfMemory: return "Out of memory while creating the audio engine"
        case .engineFailure(let message): return message
        }
    }
}

/// Snapshot of the C engine's diagnostics counters (all read from lock-free atomics).
public struct EngineMetrics: Equatable, Sendable {
    public var inputRmsDb: Double = -120
    public var outputRmsDb: Double = -120
    public var inputPeakDb: Double = -120
    public var outputPeakDb: Double = -120
    public var speechProbability: Double = 0
    public var gateGainDb: Double = 0
    public var transientGainDb: Double = 0
    public var levelerGainDb: Double = 0
    public var wetMix: Double = 0
    public var gateOpen: Bool = false
    public var muted: Bool = false
    public var bypass: Bool = false
    public var captureRunning: Bool = false
    public var framesProcessed: UInt64 = 0
    public var underrunEvents: UInt64 = 0
    public var underrunFrames: UInt64 = 0
    public var overrunEvents: UInt64 = 0
    public var overrunFrames: UInt64 = 0
    public var droppedOutputFrames: UInt64 = 0
    public var nonfiniteSamples: UInt64 = 0
    public var clippedSamples: UInt64 = 0
    public var lowPowerSkips: UInt64 = 0
    public var transientTriggers: UInt64 = 0
    public var ringFillFrames: UInt32 = 0
    public var ringTargetFrames: UInt32 = 0
    public var ringFillMs: Double = 0
    public var driftPpm: Double = 0
    public var captureRate: Double = 48000
    public var outputRate: Double = 48000
    public var processTimeAvgUs: Double = 0
    public var processTimeMaxUs: Double = 0
    public var lastInputBlockFrames: UInt32 = 0
    public var lastRenderBlockFrames: UInt32 = 0
    public var lockFreeAtomics: Bool = false

    public init() {}

    public init(cm m: cm_metrics) {
        inputRmsDb = m.input_rms_db
        outputRmsDb = m.output_rms_db
        inputPeakDb = m.input_peak_db
        outputPeakDb = m.output_peak_db
        speechProbability = m.speech_probability
        gateGainDb = m.gate_gain_db
        transientGainDb = m.transient_gain_db
        levelerGainDb = m.leveler_gain_db
        wetMix = m.wet_mix
        gateOpen = m.gate_open != 0
        muted = m.muted != 0
        bypass = m.bypass != 0
        captureRunning = m.capture_running != 0
        framesProcessed = m.frames_processed
        underrunEvents = m.underrun_events
        underrunFrames = m.underrun_frames
        overrunEvents = m.overrun_events
        overrunFrames = m.overrun_frames
        droppedOutputFrames = m.dropped_output_frames
        nonfiniteSamples = m.nonfinite_samples
        clippedSamples = m.clipped_samples
        lowPowerSkips = m.low_power_skips
        transientTriggers = m.transient_triggers
        ringFillFrames = m.ring_fill_frames
        ringTargetFrames = m.ring_target_frames
        ringFillMs = m.ring_fill_ms
        driftPpm = m.drift_ppm
        captureRate = m.capture_rate
        outputRate = m.output_rate
        processTimeAvgUs = m.process_time_avg_us
        processTimeMaxUs = m.process_time_max_us
        lastInputBlockFrames = m.last_input_block_frames
        lastRenderBlockFrames = m.last_render_block_frames
        lockFreeAtomics = m.lock_free_atomics
    }
}

/// Owns one `cm_engine`. Control-thread API only; the real-time callbacks run inside the C
/// Core Audio I/O wrappers, never in Swift.
public final class DSPEngineHandle {
    public let raw: OpaquePointer
    public let captureRate: Double
    public let outputRate: Double
    private let lock = NSLock()

    public init(captureRate: Double, outputRate: Double, config: ProcessingConfig,
                ringTargetFrames: UInt32 = 0) throws {
        var initC = cm_engine_init()
        initC.capture_rate = captureRate
        initC.output_rate = outputRate
        initC.config = config.cmConfig
        initC.ring_target_frames = ringTargetFrames
        var handle: OpaquePointer?
        let status = cm_engine_create(&handle, &initC)
        guard status == CM_OK, let handle else {
            switch status {
            case CM_ERR_MODEL_INIT: throw DSPError.modelInitializationFailed
            case CM_ERR_NO_MEMORY: throw DSPError.outOfMemory
            case CM_ERR_INVALID_ARGUMENT: throw DSPError.invalidSampleRate(captureRate)
            default: throw DSPError.engineFailure(String(cString: cm_status_description(status)))
            }
        }
        raw = handle
        self.captureRate = captureRate
        self.outputRate = outputRate
    }

    deinit { cm_engine_destroy(raw) }

    /// Full reset of DSP state. Must not be called while callbacks are running.
    public func reset() {
        lock.lock(); defer { lock.unlock() }
        cm_engine_reset(raw)
    }

    public func setConfig(_ config: ProcessingConfig) throws {
        lock.lock(); defer { lock.unlock() }
        var c = config.cmConfig
        let status = cm_engine_set_config(raw, &c)
        guard status == CM_OK else { throw DSPError.engineFailure(String(cString: cm_status_description(status))) }
    }

    public var requestedConfig: cm_config {
        var c = cm_config()
        cm_engine_get_requested_config(raw, &c)
        return c
    }

    public func metrics() -> EngineMetrics {
        var m = cm_metrics()
        cm_engine_get_metrics(raw, &m)
        return EngineMetrics(cm: m)
    }

    public func scopeInput(maxFrames: Int) -> [Float] {
        guard maxFrames > 0 else { return [] }
        var buffer = [Float](repeating: 0, count: maxFrames)
        let n = cm_engine_copy_scope_input(raw, &buffer, maxFrames)
        return Array(buffer[0..<Int(n)])
    }

    public func scopeOutput(maxFrames: Int) -> [Float] {
        guard maxFrames > 0 else { return [] }
        var buffer = [Float](repeating: 0, count: maxFrames)
        let n = cm_engine_copy_scope_output(raw, &buffer, maxFrames)
        return Array(buffer[0..<Int(n)])
    }

    public func recordingStart() { cm_engine_recording_start(raw) }
    public func recordingStop() { cm_engine_recording_stop(raw) }
    public func recordingClear() { cm_engine_recording_stop(raw); cm_engine_recording_clear(raw) }
    public var recordingFrames: Int { Int(cm_engine_recording_frames(raw)) }
    public static var recordingCapacity: Int { Int(cm_engine_recording_capacity()) }

    /// Returns a copy of the in-memory test recording (48 kHz, original pre-DSP and processed).
    public func recordingCopy() -> (original: [Float], processed: [Float]) {
        let frames = Int(cm_engine_recording_frames(raw))
        guard frames > 0 else { return ([], []) }
        var orig = [Float](repeating: 0, count: frames)
        var proc = [Float](repeating: 0, count: frames)
        let n = Int(cm_engine_recording_copy(raw, &orig, &proc, UInt32(frames)))
        return (Array(orig[0..<n]), Array(proc[0..<n]))
    }
}

/// Offline processing helper for tests, the CLI and calibration previews: runs the real
/// engine over a mono buffer at `sampleRate` and returns 48 kHz mono output. Non-bypass
/// output is delayed by `processingLatencySamples` (RNNoise 960 + transient look-ahead 24)
/// relative to the input; bypass has zero delay.
public enum OfflineProcessor {
    public static let processingLatencySamples: Int = Int(cm_delay_compensation_samples()) + 24

    public static func process(samples: [Float], sampleRate: Double, config: ProcessingConfig) -> [Float] {
        guard !samples.isEmpty else { return [] }
        var outPtr: UnsafeMutablePointer<Float>?
        var outCount = 0
        var c = config.cmConfig
        let status = samples.withUnsafeBufferPointer { buffer -> cm_status in
            cm_engine_process_offline(buffer.baseAddress, buffer.count, sampleRate, &c, &outPtr, &outCount)
        }
        guard status == CM_OK, let outPtr else { return [] }
        defer { cm_free(outPtr) }
        return Array(UnsafeBufferPointer(start: outPtr, count: outCount))
    }

    /// Processes a buffer and returns it time-aligned with the input (the pipeline delay is
    /// removed). Bypass is already aligned.
    public static func processAligned(samples: [Float], sampleRate: Double, config: ProcessingConfig) -> [Float] {
        let out = process(samples: samples, sampleRate: sampleRate, config: config)
        let latency = config.bypass ? 0 : processingLatencySamples
        guard out.count > latency else { return [] }
        return Array(out[latency..<min(out.count, samples.count + latency)])
    }
}
