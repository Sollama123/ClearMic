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
    @Published private(set) var changingDriver = false
    @Published private(set) var driverError: String?
    private var launched = false
    private let permissionProvider: () -> MicPermissionStatus

    private var cancellables: Set<AnyCancellable> = []
    private var lastState: EngineState = .stopped
    private var lastLoggedProfile: ProcessingProfile

    /// The parameters exist so views can be rendered offscreen without touching audio hardware.
    init(devices: AudioDeviceManager? = nil,
         backend: AudioBackend = CoreAudioBackend(),
         permission: @escaping () -> MicPermissionStatus = currentMicPermission) {
        let settings = AppSettings()
        let devices = devices ?? AudioDeviceManager()
        self.permissionProvider = permission
        self.settings = settings
        self.devices = devices
        self.permission = permission()
        self.lastLoggedProfile = settings.profile
        self.controller = EngineController(
            settings: settings,
            backend: backend,
            devicesProvider: { devices.devices },
            permissionProvider: permission,
            policy: .default
        )
        devices.onDevicesChanged = { [weak self] in
            guard let self else { return }
            self.controller.handleDevicesChanged()
            self.refreshPermission()
        }
        // Views observe this object only: pass on changes from the objects it owns.
        for publisher in [controller.objectWillChange, devices.objectWillChange, settings.objectWillChange] {
            publisher.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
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
        // Permission is granted in System Settings: pick it up when the user comes back.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshPermission()
                if self.permission == .authorized, self.controller.state == .needsPermission { self.start() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.shutdown() }
        }
        meters.start(engine: { [weak self] in self?.controller.activeEngine })
    }

    // MARK: - Lifecycle

    /// Runs once per launch: ask for the microphone if undecided, then turn on. The driver is
    /// never installed unasked; the window explains it and offers the button.
    func onLaunch() {
        guard !launched else { return }
        launched = true
        Task { @MainActor in
            refreshPermission()
            if permission == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                refreshPermission()
            }
            devices.refresh()
            if permission == .authorized, virtualOutput != nil, controller.state == .stopped { start() }
        }
    }

    /// True when this build carries the driver.
    var canInstallVirtualMic: Bool { AppModel.driverSourceURL() != nil }

    /// Where ClearMic's own virtual microphone driver can be found: bundled inside the app
    /// (`Contents/Resources`, placed there by `Scripts/build.sh`), next to the app in the release
    /// folder (`driver/`), or in the source checkout (`build/Driver/`).
    static func driverSourceURL() -> URL? {
        DriverInstall.findSourceURL(bundleURL: Bundle.main.bundleURL, resourceURL: Bundle.main.resourceURL)
    }

    /// Copies the bundled driver into /Library/Audio/Plug-Ins/HAL through the standard macOS
    /// administrator dialog. Nothing is downloaded.
    func installVirtualMic() async {
        guard let src = AppModel.driverSourceURL() else {
            driverError = "This build does not include the virtual microphone driver."
            return
        }
        guard await runAdminScript(DriverInstall.installAppleScript(sourcePath: src.path), label: "install") else { return }
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            devices.refresh()
            if virtualOutput != nil { break }
        }
        if virtualOutput != nil {
            if controller.state != .running { start() }
        } else {
            driverError = "The driver was copied, but macOS has not listed it yet. Press Check Again, or restart your Mac."
        }
    }

    func removeVirtualMic() async {
        let wasOn = controller.state.isOnOrStarting
        stop()
        guard await runAdminScript(DriverInstall.uninstallAppleScript(), label: "removal") else {
            if wasOn { start() }   // cancelled or failed: nothing changed
            return
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        recheckDevices()
    }

    private func runAdminScript(_ script: String, label: String) async -> Bool {
        guard !changingDriver else { return false }
        changingDriver = true
        driverError = nil
        defer { changingDriver = false }
        log("Virtual microphone \(label): admin prompt")

        let result = await Task.detached(priority: .userInitiated) { () -> (Int32, String) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script]
            let errPipe = Pipe()
            p.standardError = errPipe
            p.standardOutput = FileHandle.nullDevice
            do { try p.run() } catch { return (-1, "\(error)") }
            let err = errPipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(data: err, encoding: .utf8) ?? "")
        }.value

        guard result.0 != 0 else { return true }
        driverError = DriverInstall.failureMessage(exitStatus: result.0, stderr: result.1)
        log("Virtual microphone \(label) failed: \(result.1.trimmingCharacters(in: .whitespacesAndNewlines))")
        return false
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
        if controller.state.isOnOrStarting { stop() } else { start() }
    }

    func shutdown() {
        meters.stop()
        hotKey.unregister()
        controller.stop()
    }

    func refreshPermission() {
        let p = permissionProvider()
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
