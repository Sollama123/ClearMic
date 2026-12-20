import AVFoundation
import AppKit
import ClearMicCore
import Combine
import Foundation

/// Reads the system microphone authorization without prompting.
func currentMicPermission() -> MicPermissionStatus {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: return .authorized
    case .denied: return .denied
    case .restricted: return .restricted
    case .notDetermined: return .notDetermined
    @unknown default: return .unknown
    }
}

/// Application-wide state owner. Everything here runs on the main actor; audio callbacks
/// live entirely in the C engine and never call into Swift.
@MainActor
final class AppModel: ObservableObject {
    let settings: AppSettings
    let devices: AudioDeviceManager
    let controller: EngineController
    let hotKey = HotKeyManager()
    let meters = MeterStore()

    @Published private(set) var permission: MicPermissionStatus
    @Published private(set) var eventLog: [String] = []
    @Published private(set) var hotKeyRegistered = false
    @Published var banner: String?

    private var cancellables: Set<AnyCancellable> = []
    private var lastState: EngineState = .stopped
    private var lastLoggedProfile: ProcessingProfile

    init() {
        let settings = AppSettings()
        let devices = AudioDeviceManager(startImmediately: true)
        self.settings = settings
        self.devices = devices
        self.permission = currentMicPermission()
        self.lastLoggedProfile = settings.profile
        self.controller = EngineController(
            settings: settings,
            backend: CoreAudioBackend(),
            devicesProvider: { devices.devices },
            permissionProvider: { currentMicPermission() },
            policy: .default
        )
        devices.onDevicesChanged = { [weak self] in
            guard let self else { return }
            self.controller.handleDevicesChanged()
            self.refreshPermission()
        }
        controller.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] state in self?.stateChanged(state) }
            .store(in: &cancellables)
        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applySideEffects() }
            .store(in: &cancellables)

        hotKey.onToggle = { [weak self] in
            guard let self else { return }
            self.settings.muted.toggle()
            self.log(self.settings.muted ? "Muted via hotkey" : "Unmuted via hotkey")
        }
        applySideEffects()

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.log("System woke — re-checking audio devices")
                self?.devices.refresh()
                self?.controller.handleWake()
                self?.refreshPermission()
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.shutdown() }
        }
        meters.start(engine: { [weak self] in self?.controller.activeEngine },
                     interval: { [weak self] in (self?.settings.meterRefreshReduced ?? false) ? 200_000_000 : 50_000_000 })
    }

    // MARK: - Lifecycle

    /// Launch path: no setup wizard. Ask macOS for microphone access once (the system prompt)
    /// if it has not been decided, then start — opening the app is the whole flow.
    func onLaunch() {
        refreshPermission()
        switch permission {
        case .notDetermined: requestMicrophonePermission()
        case .authorized: if controller.state == .stopped { start() }
        default: break
        }
    }

    func start() {
        refreshPermission()
        log("Start requested (profile \(settings.profile.displayName))")
        controller.start()
    }

    func stop() {
        controller.stop()
        log("Stopped")
    }

    func toggleRunning() {
        if controller.state.isRunning || controller.state == .starting { stop() } else { start() }
    }

    func shutdown() {
        meters.stop()
        hotKey.unregister()
        controller.stop()
    }

    func refreshPermission() {
        let p = currentMicPermission()
        if p != permission { permission = p }
    }

    /// Prompts for microphone access (first time only; afterwards the system returns the
    /// existing decision and we point the user at System Settings).
    func requestMicrophonePermission() {
        refreshPermission()
        switch permission {
        case .notDetermined:
            Task { @MainActor in
                let granted = await AVCaptureDevice.requestAccess(for: .audio)
                self.refreshPermission()
                self.log(granted ? "Microphone access granted" : "Microphone access denied")
                if granted { self.start() }
            }
        case .denied, .restricted:
            openMicrophonePrivacySettings()
        case .authorized:
            start()
        case .unknown:
            refreshPermission()
        }
    }

    func openMicrophonePrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    /// No network access from ClearMic: the virtual microphone is our own driver shipped with
    /// the project (Driver/). Installing it is a one-time admin step the user runs themselves
    /// (Scripts/install-driver.sh or "Install Virtual Mic.command" in the release folder).
    static let virtualMicInstallSteps: [String] = [
        "Open the ClearMic folder (or the downloaded ClearMic release folder).",
        "Double-click “Install Virtual Mic.command” — or, from the source folder, run: bash Scripts/install-driver.sh",
        "Enter your macOS admin password when asked. macOS only loads virtual audio drivers from /Library/Audio/Plug-Ins/HAL, so this one-time step is required.",
        "Come back here and press Check Again. “ClearMic Virtual Mic” appears in every call app's microphone list.",
        "To remove it again: double-click “Uninstall Virtual Mic.command” (or run bash Scripts/uninstall-driver.sh)."
    ]

    /// Re-reads the device list after the user installed (or removed) the virtual microphone.
    func recheckDevices() {
        devices.refresh()
        refreshPermission()
        let found = virtualOutput.map { "\($0.name)" } ?? "none"
        log("Devices re-checked: \(devices.devices.count) audio devices, virtual microphone: \(found)")
        if controller.state == .missingVirtualMicrophone || { if case .waitingForDevice = controller.state { return true } else { return false } }() {
            controller.handleDevicesChanged()
        }
    }

    // MARK: - Settings side effects

    private func applySideEffects() {
        // Hotkey registration follows the setting; failure is surfaced, never silent.
        if settings.hotkeyEnabled {
            if !hotKey.isRegistered {
                let ok = hotKey.register(spec: .defaultSpec)
                if hotKeyRegistered != ok { hotKeyRegistered = ok }
                if !ok { log("Could not register hotkey \(HotKeySpec.defaultSpec.displayString) — it may be in use by another app") }
            }
        } else if hotKey.isRegistered {
            hotKey.unregister()
            if hotKeyRegistered { hotKeyRegistered = false }
        }
        if settings.profile != lastLoggedProfile {
            lastLoggedProfile = settings.profile
            log("Profile changed to \(settings.profile.displayName)")
        }
        if settings.bypass != lastLoggedBypass {
            lastLoggedBypass = settings.bypass
            log(settings.bypass ? "Bypass on" : "Bypass off")
        }
        if settings.muted != lastLoggedMuted {
            lastLoggedMuted = settings.muted
            log(settings.muted ? "Muted" : "Unmuted")
        }
    }
    private var lastLoggedBypass = false
    private var lastLoggedMuted = false

    private func stateChanged(_ state: EngineState) {
        guard state != lastState else { return }
        lastState = state
        log("State: \(DiagnosticsFormatter.describe(state))")
        if case .failed(let message) = state { banner = message }
        if state == .missingVirtualMicrophone {
            banner = "ClearMic's virtual microphone is not installed yet. It ships with ClearMic — no download needed; it just needs a one-time install (press How…)."
        }
        if state.isRunning { banner = nil }
        refreshPermission()
    }

    func log(_ message: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        let line = "\(f.string(from: Date()))  \(message)"
        eventLog.append(line)
        if eventLog.count > 200 { eventLog.removeFirst(eventLog.count - 200) }
    }

    // MARK: - Derived values for the UI

    var selectedMicrophone: AudioDeviceInfo? {
        if let uid = settings.microphoneUID, !uid.isEmpty {
            return devices.device(uid: uid).flatMap { $0.isSelectableAsMicrophone ? $0 : nil }
        }
        return DeviceSelection.preferredFirstRunMicrophone(from: devices.devices, defaultInputID: devices.defaultInputDeviceID)
    }

    /// The virtual microphone ClearMic feeds: its own driver when installed, else BlackHole 2ch.
    var virtualOutput: AudioDeviceInfo? { DeviceSelection.virtualOutput(from: devices.devices) }

    /// True when the installed virtual microphone is ClearMic's own driver.
    var isOwnVirtualMic: Bool { virtualOutput?.isClearMicVirtualMic ?? false }

    var hotKeyDisplay: String { hotKeyRegistered ? HotKeySpec.defaultSpec.displayString : "off" }

    var launchAtLoginLabel: String { LaunchAtLogin.status.rawValue }

    func diagnosticsReport() -> String {
        DiagnosticsFormatter.report(
            appVersion: SystemInfo.appVersion,
            build: SystemInfo.build,
            osVersion: SystemInfo.osVersion,
            architecture: SystemInfo.architecture,
            state: controller.state,
            microphone: selectedMicrophone,
            virtualOutput: virtualOutput,
            config: settings.effectiveConfig,
            metrics: controller.metrics,
            devices: devices.devices,
            launchAtLogin: launchAtLoginLabel,
            hotKey: hotKeyDisplay,
            recentLog: eventLog
        )
    }
}
