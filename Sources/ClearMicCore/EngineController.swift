import Combine
import Foundation

public enum EngineState: Equatable, Sendable {
    case stopped
    case starting
    case running
    case needsPermission
    case waitingForDevice(String)
    case missingVirtualMicrophone
    case failed(String)

    public var isRunning: Bool { self == .running }
}

/// Owns the engine lifecycle on the main actor. All start/stop paths are serialised through a
/// single task and a monotonically increasing generation token, so a late completion from an
/// earlier start can never stop a newer engine (or leave an orphan engine running).
@MainActor
public final class EngineController: ObservableObject {
    @Published public private(set) var state: EngineState = .stopped
    @Published public private(set) var metrics = EngineMetrics()
    @Published public private(set) var reconnectAttempts = 0

    public var devicesProvider: () -> [AudioDeviceInfo]
    public var permissionProvider: () -> MicPermissionStatus
    public var backend: AudioBackend
    public var policy: ReconnectPolicy
    /// Injectable sleep so reconnect backoff is testable without real delays.
    public var sleeper: (TimeInterval) async -> Void = { delay in
        try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
    }
    public var makeHandle: (Double, Double, ProcessingConfig) throws -> DSPEngineHandle

    private let settings: AppSettings
    private var running: RunningEngine?
    /// The devices the running engine was opened on.
    private var runningDevices: (mic: AudioDeviceInfo, output: AudioDeviceInfo)?
    private var generation: UInt64 = 0
    private var lifecycleTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    /// True while the reconnect loop itself is driving `performStart()`. Prevents the
    /// `.microphoneUnavailable` path from scheduling a second loop from inside the first
    /// (which used to reset the attempt counter and retry forever).
    private var reconnecting = false
    private var reconnectToken: UInt64 = 0

    public init(settings: AppSettings,
                backend: AudioBackend,
                devicesProvider: @escaping () -> [AudioDeviceInfo],
                permissionProvider: @escaping () -> MicPermissionStatus,
                policy: ReconnectPolicy = .default) {
        self.settings = settings
        self.backend = backend
        self.devicesProvider = devicesProvider
        self.permissionProvider = permissionProvider
        self.policy = policy
        self.makeHandle = { capRate, outRate, config in
            try DSPEngineHandle(captureRate: capRate, outputRate: outRate, config: config)
        }
        settings.onChange = { [weak self] in self?.applySettings() }
    }

    // MARK: - Public control

    /// Starts capture/enhancement. Idempotent while starting or running.
    public func start() {
        guard state != .starting, !state.isRunning else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectToken &+= 1
        reconnecting = false
        reconnectAttempts = 0
        performStart()
        if case .waitingForDevice = state { scheduleReconnect() }
    }

    /// Stops the engine. Cancels any pending reconnect and clears the state to `.stopped`.
    public func stop() {
        generation &+= 1
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectToken &+= 1
        reconnecting = false
        lifecycleTask?.cancel()
        lifecycleTask = nil
        running?.stop()
        running = nil
        state = .stopped
    }

    public func toggle() {
        if state.isRunning || state == .starting { stop() } else { start() }
    }

    /// Re-reads devices/permission and starts if stopped. Safe to call after system wake.
    public func handleWake() {
        switch state {
        case .running:
            // Audio units do not reliably survive sleep: always reopen.
            restart()
        case .waitingForDevice, .missingVirtualMicrophone:
            start()
        case .stopped, .starting, .needsPermission, .failed:
            break
        }
    }

    /// Re-evaluates after any Core Audio device-list change.
    public func handleDevicesChanged() {
        switch state {
        case .running:
            // Restart when a device vanished, came back under a new ID (replug, coreaudiod
            // restart: the old units would stay silent) or changed its sample rate.
            // Rates are compared with what the engine actually runs at, not with what the list
            // said before opening: a Bluetooth microphone that changes rate when opened would
            // otherwise be reopened again.
            if let devices = resolveCurrentDevices(), let open = runningDevices, let m = running?.metrics(),
               devices.0.id == open.mic.id, devices.1.id == open.output.id,
               abs(m.captureRate - devices.0.nominalSampleRate) <= 1,
               abs(m.outputRate - devices.1.nominalSampleRate) <= 1 {
                running?.updateConfig(settings.effectiveConfig)
            } else {
                restart()
            }
        case .waitingForDevice, .missingVirtualMicrophone:
            if resolveCurrentDevices() != nil { start() }
        default:
            break
        }
    }

    /// Hot-applies settings changes to the running engine (no restart, no glitch). Choosing
    /// another microphone is the one change that reopens the devices.
    public func applySettings() {
        guard let running else {
            // Choosing another microphone ends the wait for the missing one.
            if case .waitingForDevice = state, resolveCurrentDevices() != nil { start() }
            return
        }
        if let uid = settings.microphoneUID, let open = runningDevices, uid != open.mic.uid {
            restart()
        } else {
            running.updateConfig(settings.effectiveConfig)
        }
    }

    private func restart() {
        running?.stop()
        running = nil
        state = .stopped   // performStart refuses to run while state == .running
        performStart()
        if case .waitingForDevice = state { scheduleReconnect() }
    }

    /// Pulls a fresh metrics snapshot from the running engine (no-op when stopped).
    public func refreshMetrics() {
        guard let running else { return }
        metrics = running.metrics()
    }

    public var activeEngine: RunningEngine? { running }

    // MARK: - Internals

    /// Returns the (microphone, virtual output) pair for the current settings, or nil if any
    /// required device is absent. Never falls back to a different microphone than the one saved.
    private func resolveCurrentDevices() -> (AudioDeviceInfo, AudioDeviceInfo)? {
        let devices = devicesProvider()
        let mic: AudioDeviceInfo?
        if let uid = settings.microphoneUID, !uid.isEmpty {
            mic = DeviceSelection.resolveMicrophone(uid: uid, from: devices)
        } else {
            mic = DeviceSelection.preferredFirstRunMicrophone(from: devices)
        }
        guard let mic, let bh = DeviceSelection.virtualOutput(from: devices) else { return nil }
        return (mic, bh)
    }

    private func performStart() {
        guard state != .running, state != .starting else { return }
        generation &+= 1
        let token = generation

        switch permissionProvider() {
        case .authorized:
            break
        case .denied, .restricted:
            state = .needsPermission
            return
        case .notDetermined, .unknown:
            state = .needsPermission
            return
        }

        let devices = devicesProvider()
        let mic: AudioDeviceInfo?
        if let uid = settings.microphoneUID, !uid.isEmpty {
            mic = DeviceSelection.resolveMicrophone(uid: uid, from: devices)
        } else {
            mic = DeviceSelection.preferredFirstRunMicrophone(from: devices)
        }
        guard let mic else {
            state = .waitingForDevice("The selected microphone is disconnected. Reconnect it or choose another microphone in Settings.")
            return
        }
        guard let virtualOutput = DeviceSelection.virtualOutput(from: devices) else {
            state = .missingVirtualMicrophone
            return
        }
        if settings.microphoneUID == nil { settings.microphoneUID = mic.uid }

        state = .starting
        let config = settings.effectiveConfig
        let handle: DSPEngineHandle
        do {
            handle = try makeHandle(mic.nominalSampleRate, virtualOutput.nominalSampleRate, config)
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? "Could not create the audio engine.")
            return
        }
        lifecycleTask?.cancel()
        lifecycleTask = Task { [weak self, backend] in
            // Yield once so a stop() issued immediately after start() wins the race.
            await Task.yield()
            guard let self, self.generation == token else { return }
            do {
                let engine = try backend.start(engineHandle: handle, microphone: mic, virtualOutput: virtualOutput)
                guard self.generation == token else {
                    engine.stop()
                    return
                }
                self.running = engine
                self.runningDevices = (mic, virtualOutput)
                self.state = .running
                self.reconnectAttempts = 0
            } catch {
                guard self.generation == token else { return }
                if let be = error as? BackendError, case .virtualOutputUnavailable = be {
                    self.state = .missingVirtualMicrophone
                } else if let be = error as? BackendError, case .microphoneUnavailable = be {
                    self.state = .waitingForDevice(be.errorDescription ?? "Microphone unavailable")
                    if !self.reconnecting { self.scheduleReconnect() }
                } else {
                    self.state = .failed((error as? LocalizedError)?.errorDescription ?? "Could not start audio.")
                }
            }
        }
    }

    private func scheduleReconnect() {
        reconnectTask?.cancel()
        reconnectToken &+= 1
        let token = reconnectToken
        reconnecting = true
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.reconnectToken == token { self.reconnecting = false } }
            var attempt = 0
            while !Task.isCancelled && self.policy.shouldRetry(afterFailedAttempts: attempt) {
                attempt += 1
                self.reconnectAttempts = attempt
                await self.sleeper(self.policy.delay(forAttempt: attempt))
                if Task.isCancelled { return }
                self.state = .stopped   // allow performStart to run again
                self.performStart()
                if let task = self.lifecycleTask { await task.value }
                if Task.isCancelled { return }
                switch self.state {
                case .waitingForDevice:
                    continue
                case .missingVirtualMicrophone, .needsPermission, .failed:
                    return
                default:
                    return
                }
            }
            // Out of retries: stay in .waitingForDevice so plugging the microphone back in
            // (a device-change event) still resumes by itself.
        }
    }
}
