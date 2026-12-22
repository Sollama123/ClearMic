import ClearMicCore
import Foundation
import XCTest

/// Records every lifecycle call the controller makes on a started engine.
final class FakeRunningEngine: RunningEngine {
    var configs: [ProcessingConfig] = []
    var stopCount = 0
    var metricsValue = EngineMetrics()
    var recordingFramesValue = 0

    func updateConfig(_ config: ProcessingConfig) { configs.append(config) }
    func metrics() -> EngineMetrics { metricsValue }
    func scopeInput(maxFrames: Int) -> [Float] { [] }
    func scopeOutput(maxFrames: Int) -> [Float] { [] }
    func recordingStart() {}
    func recordingStop() {}
    func recordingClear() {}
    var recordingFrames: Int { recordingFramesValue }
    func recordingCopy() -> (original: [Float], processed: [Float]) { ([], []) }
    func stop() { stopCount += 1 }
}

final class FakeBackend: AudioBackend {
    struct StartCall {
        var handle: DSPEngineHandle
        var microphone: AudioDeviceInfo
        var virtualOutput: AudioDeviceInfo
    }
    var calls: [StartCall] = []
    var errorToThrow: Error?
    var created: [FakeRunningEngine] = []

    func start(engineHandle: DSPEngineHandle, microphone: AudioDeviceInfo, virtualOutput: AudioDeviceInfo) throws -> RunningEngine {
        calls.append(StartCall(handle: engineHandle, microphone: microphone, virtualOutput: virtualOutput))
        if let errorToThrow { throw errorToThrow }
        let e = FakeRunningEngine()
        // Like the real engine, report the rates it was opened at.
        e.metricsValue.captureRate = microphone.nominalSampleRate
        e.metricsValue.outputRate = virtualOutput.nominalSampleRate
        created.append(e)
        return e
    }
}

@MainActor
final class EngineControllerTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "clearmic.engine.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    private func mic(_ uid: String = "BuiltInMic", id: UInt32 = 1, rate: Double = 48000) -> AudioDeviceInfo {
        AudioDeviceInfo(id: id, uid: uid, name: "Test Mic", transport: .builtIn, inputChannels: 1,
                        outputChannels: 0, nominalSampleRate: rate, isAlive: true)
    }

    private func blackHole(rate: Double = 48000) -> AudioDeviceInfo {
        AudioDeviceInfo(id: 5, uid: "BlackHole2ch_UID", name: "BlackHole 2ch", transport: .virtual,
                        inputChannels: 2, outputChannels: 2, nominalSampleRate: rate, isAlive: true)
    }

    private struct Harness {
        var settings: AppSettings
        var backend: FakeBackend
        var controller: EngineController
        var devices: Box
        var permission: Box2
        var sleeps: SleepLog
    }

    final class Box { var value: [AudioDeviceInfo]; init(_ v: [AudioDeviceInfo]) { value = v } }
    final class Box2 { var value: MicPermissionStatus; init(_ v: MicPermissionStatus) { value = v } }
    final class SleepLog { var delays: [TimeInterval] = [] }

    private func makeHarness(devices: [AudioDeviceInfo]? = nil,
                             permission: MicPermissionStatus = .authorized,
                             policy: ReconnectPolicy = ReconnectPolicy(maxAttempts: 3, baseDelay: 0.01, maxDelay: 0.02),
                             makeHandle: ((Double, Double, ProcessingConfig) throws -> DSPEngineHandle)? = nil) -> Harness {
        let settings = AppSettings(defaults: defaults)
        settings.muted = false
        let backend = FakeBackend()
        let deviceBox = Box(devices ?? [mic(), blackHole()])
        let permBox = Box2(permission)
        let sleeps = SleepLog()
        let controller = EngineController(settings: settings, backend: backend,
                                          devicesProvider: { deviceBox.value },
                                          permissionProvider: { permBox.value },
                                          policy: policy)
        controller.sleeper = { delay in
            sleeps.delays.append(delay)
            await Task.yield()
        }
        if let makeHandle { controller.makeHandle = makeHandle }
        return Harness(settings: settings, backend: backend, controller: controller, devices: deviceBox, permission: permBox, sleeps: sleeps)
    }

    /// Lets the controller's lifecycle task(s) run on the main actor.
    private func settle(_ ticks: Int = 20) async {
        try? await Task.sleep(nanoseconds: UInt64(ticks) * 2_000_000)
    }

    func testStartRunsAndRecordsTheChosenMicrophone() async {
        let h = makeHarness()
        h.controller.start()
        XCTAssertEqual(h.controller.state, .starting)
        await settle()
        XCTAssertEqual(h.controller.state, .running)
        XCTAssertNotNil(h.controller.activeEngine)
        XCTAssertEqual(h.backend.calls.count, 1)
        XCTAssertEqual(h.backend.calls.first?.microphone.uid, "BuiltInMic")
        XCTAssertEqual(h.backend.calls.first?.virtualOutput.uid, "BlackHole2ch_UID")
        XCTAssertEqual(h.settings.microphoneUID, "BuiltInMic", "first run saves the chosen microphone UID")
    }

    func testStartIsIgnoredWhileStartingOrRunning() async {
        let h = makeHarness()
        h.controller.start()
        h.controller.start()
        await settle()
        XCTAssertEqual(h.controller.state, .running)
        h.controller.start()
        await settle()
        XCTAssertEqual(h.backend.calls.count, 1, "a second start must not open a second engine")
    }

    func testStopStopsTheEngineAndReturnsToStopped() async {
        let h = makeHarness()
        h.controller.start()
        await settle()
        guard let engine = h.backend.created.first else { return XCTFail("no engine started") }
        h.controller.stop()
        XCTAssertEqual(h.controller.state, .stopped)
        XCTAssertNil(h.controller.activeEngine)
        XCTAssertEqual(engine.stopCount, 1)
        XCTAssertEqual(EngineState.stopped.isRunning, false)
    }

    func testStopImmediatelyAfterStartWinsTheRace() async {
        let h = makeHarness()
        h.controller.start()
        h.controller.stop()
        await settle()
        XCTAssertEqual(h.controller.state, .stopped)
        XCTAssertTrue(h.backend.calls.isEmpty, "the stale start must not reach the backend")
        XCTAssertNil(h.controller.activeEngine)
    }

    func testMissingPermissionNeverTouchesTheBackend() async {
        for status in [MicPermissionStatus.denied, .restricted, .notDetermined, .unknown] {
            let h = makeHarness(permission: status)
            h.controller.start()
            await settle()
            XCTAssertEqual(h.controller.state, .needsPermission, "\(status)")
            XCTAssertTrue(h.backend.calls.isEmpty, "\(status)")
        }
    }

    func testMissingVirtualMicrophoneIsReportedClearly() async {
        let h = makeHarness(devices: [mic()])
        h.controller.start()
        await settle()
        XCTAssertEqual(h.controller.state, .missingVirtualMicrophone)
        XCTAssertTrue(h.backend.calls.isEmpty)
        XCTAssertEqual(DiagnosticsFormatter.describe(.missingVirtualMicrophone), "Virtual microphone not installed")
    }

    func testMissingSavedMicrophoneRetriesThenResumesWhenReplugged() async {
        let h = makeHarness(devices: [mic(), blackHole()])
        h.settings.microphoneUID = "USB-Mic-That-Is-Gone"
        let policy = ReconnectPolicy(maxAttempts: 3, baseDelay: 0.01, maxDelay: 0.02)
        h.controller.policy = policy
        h.controller.start()
        await settle(200)
        XCTAssertTrue(h.backend.calls.isEmpty, "no fallback to another microphone is allowed")
        XCTAssertEqual(h.controller.reconnectAttempts, 3)
        XCTAssertEqual(h.sleeps.delays.map { Int(($0 * 1000).rounded()) }, [10, 20, 20])
        guard case .waitingForDevice = h.controller.state else {
            return XCTFail("expected to keep waiting, got \(h.controller.state)")
        }
        h.devices.value = [mic("USB-Mic-That-Is-Gone", id: 9), blackHole()]
        h.controller.handleDevicesChanged()
        await settle(50)
        XCTAssertEqual(h.controller.state, .running)
    }

    func testReconnectSucceedsWhenTheMicrophoneComesBack() async {
        let h = makeHarness(devices: [blackHole()])
        h.settings.microphoneUID = "USB-Mic"
        h.controller.policy = ReconnectPolicy(maxAttempts: 5, baseDelay: 0.01, maxDelay: 0.02)
        h.controller.sleeper = { [deviceBox = h.devices] delay in
            if deviceBox.value.count == 1 { deviceBox.value = [self.mic("USB-Mic", id: 2), self.blackHole()] }
            await Task.yield()
        }
        h.controller.start()
        await settle(200)
        XCTAssertEqual(h.controller.state, .running)
        XCTAssertEqual(h.backend.calls.count, 1)
        XCTAssertEqual(h.backend.calls.first?.microphone.uid, "USB-Mic")
        XCTAssertEqual(h.controller.reconnectAttempts, 0, "attempts reset after a successful start")
    }

    func testStopCancelsAPendingReconnect() async {
        let h = makeHarness(devices: [blackHole()])
        h.settings.microphoneUID = "USB-Mic"
        h.controller.policy = ReconnectPolicy(maxAttempts: 50, baseDelay: 0.01, maxDelay: 0.02)
        var resumeSleep: (() -> Void)?
        h.controller.sleeper = { delay in
            h.sleeps.delays.append(delay)
            if h.sleeps.delays.count == 1 {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in resumeSleep = { c.resume() } }
            } else {
                await Task.yield()
            }
        }
        h.controller.start()
        await settle()
        XCTAssertEqual(h.controller.reconnectAttempts, 1)
        XCTAssertEqual(h.sleeps.delays.count, 1)
        h.controller.stop()
        resumeSleep?()
        await settle(50)
        XCTAssertEqual(h.controller.state, .stopped)
        XCTAssertEqual(h.sleeps.delays.count, 1, "no further retry after stop")
        XCTAssertEqual(h.controller.reconnectAttempts, 1)
    }

    func testBackendErrorsMapToTheRightStates() async {
        let h = makeHarness()
        h.backend.errorToThrow = BackendError.virtualOutputUnavailable
        h.controller.start()
        await settle()
        XCTAssertEqual(h.controller.state, .missingVirtualMicrophone)

        let h2 = makeHarness()
        h2.backend.errorToThrow = BackendError.captureFailed("device busy")
        h2.controller.start()
        await settle()
        guard case .failed(let m1) = h2.controller.state else { return XCTFail("expected failed, got \(h2.controller.state)") }
        XCTAssertTrue(m1.contains("device busy"), m1)

        let h3 = makeHarness()
        h3.backend.errorToThrow = BackendError.engineFailed("core audio -50")
        h3.controller.start()
        await settle()
        guard case .failed(let m2) = h3.controller.state else { return XCTFail("expected failed") }
        XCTAssertTrue(m2.contains("core audio -50"), m2)

        // A transiently unavailable microphone reconnects instead of failing immediately.
        let h4 = makeHarness()
        h4.backend.errorToThrow = BackendError.microphoneUnavailable("Test Mic")
        h4.controller.policy = ReconnectPolicy(maxAttempts: 2, baseDelay: 0.01, maxDelay: 0.01)
        h4.controller.start()
        await settle(200)
        XCTAssertGreaterThanOrEqual(h4.backend.calls.count, 2, "mic-unavailable must trigger retries")
        guard case .waitingForDevice = h4.controller.state else { return XCTFail("expected to keep waiting, got \(h4.controller.state)") }
    }

    func testEngineHandleFailureIsReported() async {
        let h = makeHarness(makeHandle: { _, _, _ in throw DSPError.invalidSampleRate(0) })
        h.controller.start()
        await settle()
        guard case .failed(let message) = h.controller.state else { return XCTFail("expected failed, got \(h.controller.state)") }
        XCTAssertTrue(message.contains("Unsupported sample rate"), message)
        XCTAssertTrue(h.backend.calls.isEmpty)
    }

    func testSettingsChangesHotApplyWithoutRestart() async {
        let h = makeHarness()
        h.controller.start()
        await settle()
        guard let engine = h.backend.created.first else { return XCTFail("no engine") }
        h.settings.selectProfile(.maximum)
        // One profile change writes several keys, so one or more config updates arrive; what
        // matters is that the running engine got the new values and was never restarted.
        XCTAssertGreaterThanOrEqual(engine.configs.count, 1)
        XCTAssertEqual(engine.configs.last?.isolationStrength ?? 0, ProcessingProfile.maximum.defaultIsolationStrength, accuracy: 1e-6)
        h.settings.muted = true
        XCTAssertEqual(engine.configs.last?.muted, true)
        XCTAssertEqual(h.backend.calls.count, 1, "hot-apply must not restart the engine")
    }

    func testDeviceRateChangeWhileRunningRestartsTheEngine() async {
        let h = makeHarness()
        h.controller.start()
        await settle()
        guard let first = h.backend.created.first else { return XCTFail("no engine") }
        h.devices.value = [mic(rate: 44100), blackHole()]
        h.controller.handleDevicesChanged()
        await settle(50)
        XCTAssertEqual(first.stopCount, 1, "rate change requires stopping the old graph")
        XCTAssertEqual(h.backend.calls.count, 2)
        XCTAssertEqual(h.controller.state, .running)
    }

    func testDevicesChangedWithoutRateChangeOnlyUpdatesConfig() async {
        let h = makeHarness()
        h.controller.start()
        await settle()
        guard let engine = h.backend.created.first else { return XCTFail("no engine") }
        h.controller.handleDevicesChanged()
        await settle()
        XCTAssertEqual(h.backend.calls.count, 1)
        XCTAssertEqual(engine.configs.count, 1)
        XCTAssertEqual(h.controller.state, .running)
    }

    func testDevicesChangedRestartsWhenARunningDeviceDisappears() async {
        let h = makeHarness()
        h.controller.start()
        await settle()
        guard let first = h.backend.created.first else { return XCTFail("no engine") }
        // The microphone is unplugged while running (BlackHole still present).
        h.devices.value = [blackHole()]
        h.controller.policy = ReconnectPolicy(maxAttempts: 0, baseDelay: 0.01, maxDelay: 0.01)
        h.controller.handleDevicesChanged()
        await settle(100)
        XCTAssertEqual(first.stopCount, 1)
        XCTAssertNotEqual(h.controller.state, .running)
    }

    func testHandleWakeReopensTheDevices() async {
        let h = makeHarness()
        h.controller.start()
        await settle()
        guard let first = h.backend.created.first else { return XCTFail("no engine") }
        h.controller.handleWake()
        await settle()
        XCTAssertEqual(first.stopCount, 1)
        XCTAssertEqual(h.backend.calls.count, 2)
        XCTAssertEqual(h.controller.state, .running)
    }

    func testHandleWakeRestartsWhenADeviceVanished() async {
        let h = makeHarness()
        h.controller.start()
        await settle()
        guard let first = h.backend.created.first else { return XCTFail("no engine") }
        h.devices.value = [blackHole()] // microphone gone across sleep
        h.controller.policy = ReconnectPolicy(maxAttempts: 0)
        h.controller.handleWake()
        await settle(30)
        XCTAssertEqual(first.stopCount, 1)
        XCTAssertNotEqual(h.controller.state, .running)
    }

    func testHandleWakeRetriesInAWaitingOrMissingDeviceState() async {
        let h = makeHarness(devices: [blackHole()])
        h.settings.microphoneUID = "USB-Mic"
        h.controller.policy = ReconnectPolicy(maxAttempts: 0)
        h.controller.start()
        await settle()
        guard case .waitingForDevice = h.controller.state else { return XCTFail("expected waiting, got \(h.controller.state)") }
        h.devices.value = [mic("USB-Mic", id: 2), blackHole()]
        h.controller.handleWake()
        await settle(30)
        XCTAssertEqual(h.controller.state, .running)
        XCTAssertEqual(h.backend.calls.count, 1)

        // BlackHole installed while the app was waiting for it: wake picks it up.
        let h2 = makeHarness(devices: [mic()])
        h2.settings.microphoneUID = nil
        h2.controller.policy = ReconnectPolicy(maxAttempts: 0)
        h2.controller.start()
        await settle()
        XCTAssertEqual(h2.controller.state, .missingVirtualMicrophone)
        h2.devices.value = [mic(), blackHole()]
        h2.controller.handleWake()
        await settle(30)
        XCTAssertEqual(h2.controller.state, .running)
    }

    func testSameDeviceUnderANewIDReopensTheEngine() async {
        let h = makeHarness()
        h.controller.start()
        await settle()
        h.devices.value = [mic(id: 42), blackHole()]
        h.controller.handleDevicesChanged()
        await settle()
        XCTAssertEqual(h.backend.created.first?.stopCount, 1)
        XCTAssertEqual(h.backend.calls.last?.microphone.id, 42)
        XCTAssertEqual(h.controller.state, .running)
    }

    func testChoosingAnotherMicrophoneEndsTheWaitForAMissingOne() async {
        let h = makeHarness(devices: [mic("USB", id: 2), blackHole()],
                            policy: ReconnectPolicy(maxAttempts: 0, baseDelay: 0.01, maxDelay: 0.01))
        h.settings.microphoneUID = "Gone"
        h.controller.start()
        h.settings.microphoneUID = "USB"
        await settle(50)
        XCTAssertEqual(h.controller.state, .running)
    }

    func testAMicrophoneThatChangesRateWhenOpenedIsNotReopened() async {
        let h = makeHarness()
        h.controller.start()
        await settle()
        h.backend.created.first?.metricsValue.captureRate = 24000
        h.devices.value = [mic(rate: 24000), blackHole()]
        h.controller.handleDevicesChanged()
        await settle()
        XCTAssertEqual(h.backend.calls.count, 1)
    }

    func testChoosingAnotherMicrophoneWhileRunningSwitchesToIt() async {
        let h = makeHarness(devices: [mic(), mic("USB", id: 2), blackHole()])
        h.controller.start()
        await settle()
        h.settings.microphoneUID = "USB"
        await settle()
        XCTAssertEqual(h.backend.calls.map(\.microphone.uid), ["BuiltInMic", "USB"])
        XCTAssertEqual(h.backend.created.first?.stopCount, 1)
    }

    func testToggleAndRefreshMetrics() async {
        let h = makeHarness()
        XCTAssertEqual(h.controller.state, .stopped)
        h.controller.toggle()
        await settle()
        XCTAssertEqual(h.controller.state, .running)
        guard let engine = h.backend.created.first else { return XCTFail("no engine") }
        engine.metricsValue.framesProcessed = 4242
        h.controller.refreshMetrics()
        XCTAssertEqual(h.controller.metrics.framesProcessed, 4242)
        h.controller.toggle()
        XCTAssertEqual(h.controller.state, .stopped)
        engine.metricsValue.framesProcessed = 9999
        h.controller.refreshMetrics()
        XCTAssertEqual(h.controller.metrics.framesProcessed, 4242, "refresh is a no-op when stopped")
    }

    func testWaitingStateMessageIsUserReadable() async {
        let h = makeHarness(devices: [blackHole()])
        h.settings.microphoneUID = "No-Such-Mic"
        h.controller.policy = ReconnectPolicy(maxAttempts: 0)
        h.controller.start()
        await settle()
        guard case .waitingForDevice(let message) = h.controller.state else { return XCTFail("expected waiting, got \(h.controller.state)") }
        XCTAssertTrue(message.contains("disconnected"), message)
    }
}
