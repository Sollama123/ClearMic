import CDSP
import Foundation

public enum BackendError: Error, LocalizedError, Equatable {
    case microphoneUnavailable(String)
    case virtualOutputUnavailable
    case captureFailed(String)
    case playbackFailed(String)
    case engineFailed(String)

    public var errorDescription: String? {
        switch self {
        case .microphoneUnavailable(let name): return "Microphone unavailable: \(name)"
        case .virtualOutputUnavailable: return "Virtual microphone is not installed (ClearMic Virtual Mic or BlackHole 2ch)"
        case .captureFailed(let detail): return "Could not start microphone capture: \(detail)"
        case .playbackFailed(let detail): return "Could not start virtual microphone output: \(detail)"
        case .engineFailed(let detail): return "Audio engine failed: \(detail)"
        }
    }
}

/// A started audio graph (capture -> DSP -> virtual output). `stop()` must be idempotent.
public protocol RunningEngine: AnyObject {
    func updateConfig(_ config: ProcessingConfig)
    func metrics() -> EngineMetrics
    func scopeInput(maxFrames: Int) -> [Float]
    func scopeOutput(maxFrames: Int) -> [Float]
    func recordingStart()
    func recordingStop()
    func recordingClear()
    var recordingFrames: Int { get }
    func recordingCopy() -> (original: [Float], processed: [Float])
    func stop()
}

/// Abstracts the real Core Audio graph so lifecycle logic is unit-testable with a fake.
public protocol AudioBackend: AnyObject {
    func start(engineHandle: DSPEngineHandle, microphone: AudioDeviceInfo, virtualOutput: AudioDeviceInfo) throws -> RunningEngine
}

/// Real backend: AUHAL input unit on the selected microphone + AUHAL output unit on the virtual
/// microphone (ClearMic Virtual Mic, or BlackHole 2ch as a fallback),
/// both driven by the C engine's lock-free callbacks (no Swift in the audio path).
public final class CoreAudioBackend: AudioBackend {
    public init() {}

    public func start(engineHandle: DSPEngineHandle, microphone: AudioDeviceInfo, virtualOutput: AudioDeviceInfo) throws -> RunningEngine {
        let config = ProcessingConfig(engineHandle.requestedConfig)
        var capture: OpaquePointer?
        let capStatus = cm_capture_create(&capture, microphone.id)
        guard capStatus == CM_OK, let capture else {
            throw BackendError.captureFailed(String(cString: cm_status_description(capStatus)))
        }
        let engine = RunningCoreAudioEngine(handle: engineHandle, capture: capture)
        do {
            try engine.openOutput(deviceID: virtualOutput.id)
            try engine.start(config: config)
        } catch {
            engine.stop()
            throw error
        }
        return engine
    }
}

public final class RunningCoreAudioEngine: RunningEngine {
    private var handle: DSPEngineHandle
    private var capture: OpaquePointer?
    private var playback: OpaquePointer?
    private var stopped = false
    private let lock = NSLock()

    init(handle: DSPEngineHandle, capture: OpaquePointer) {
        self.handle = handle
        self.capture = capture
        cm_capture_attach_engine(capture, handle.raw)
    }

    func openOutput(deviceID: UInt32) throws {
        var pb: OpaquePointer?
        let st = cm_playback_create(&pb, deviceID)
        guard st == CM_OK, let pb else {
            throw BackendError.playbackFailed(String(cString: cm_status_description(st)))
        }
        playback = pb
        cm_playback_attach_engine(pb, handle.raw)
    }

    func start(config: ProcessingConfig) throws {
        guard let capture else { throw BackendError.captureFailed("capture not created") }
        guard let playback else { throw BackendError.virtualOutputUnavailable }
        // Engine must know the real device rates before the first callback is processed.
        let capRate = cm_capture_sample_rate(capture)
        let outRate = cm_playback_sample_rate(playback)
        guard capRate > 0, outRate > 0 else { throw BackendError.captureFailed("invalid device sample rate") }
        // The device list can lag the hardware (Bluetooth microphones change rate when
        // opened): build the engine for the rates the units actually report.
        if capRate != handle.captureRate || outRate != handle.outputRate {
            let fresh = try DSPEngineHandle(captureRate: capRate, outputRate: outRate, config: config)
            cm_capture_attach_engine(capture, fresh.raw)
            cm_playback_attach_engine(playback, fresh.raw)
            handle = fresh
        }
        let stCap = cm_capture_start(capture)
        guard stCap == CM_OK else { throw BackendError.captureFailed(String(cString: cm_status_description(stCap))) }
        let stOut = cm_playback_start(playback)
        guard stOut == CM_OK else {
            _ = cm_capture_stop(capture)
            throw BackendError.playbackFailed(String(cString: cm_status_description(stOut)))
        }
    }

    public func updateConfig(_ config: ProcessingConfig) {
        try? handle.setConfig(config)
    }

    public func metrics() -> EngineMetrics { handle.metrics() }
    public func scopeInput(maxFrames: Int) -> [Float] { handle.scopeInput(maxFrames: maxFrames) }
    public func scopeOutput(maxFrames: Int) -> [Float] { handle.scopeOutput(maxFrames: maxFrames) }
    public func recordingStart() { handle.recordingStart() }
    public func recordingStop() { handle.recordingStop() }
    public func recordingClear() { handle.recordingClear() }
    public var recordingFrames: Int { handle.recordingFrames }
    public func recordingCopy() -> (original: [Float], processed: [Float]) { handle.recordingCopy() }

    public func stop() {
        lock.lock()
        if stopped { lock.unlock(); return }
        stopped = true
        let cap = capture
        let pb = playback
        capture = nil
        playback = nil
        lock.unlock()
        // Order matters: stop callbacks before destroying anything, capture first.
        if let cap { _ = cm_capture_stop(cap) }
        if let pb { _ = cm_playback_stop(pb) }
        if let cap { cm_capture_destroy(cap) }
        if let pb { cm_playback_destroy(pb) }
    }

    deinit { stop() }
}
