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
    @Published private(set) var installingDriver = false
    @Published private(set) var driverInstallError: String?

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

    /// Launch path: no setup wizard. Ask macOS for microphone access once if it has not been
    /// decided, offer the one-time install of ClearMic's own virtual microphone driver (standard
    /// admin dialog, nothing downloaded), then start — opening the app is the whole flow.
    func onLaunch() {
        refreshPermission()
        Task { @MainActor in
            if permission == .notDetermined {
                let granted = await AVCaptureDevice.requestAccess(for: .audio)
                refreshPermission()
                log(granted ? "Microphone access granted" : "Microphone access denied")
            }
            // Let the HAL device list settle before deciding whether the driver is missing.
            try? await Task.sleep(nanoseconds: 300_000_000)
            devices.refresh()
            if virtualOutput == nil && AppModel.driverSourceURL() != nil {
                let defaults = UserDefaults.standard
                if !defaults.bool(forKey: "clearmic.driverAutoInstallOffered") {
                    defaults.set(true, forKey: "clearmic.driverAutoInstallOffered")
                    await installVirtualMic()
                    return
                }
            }
            if permission == .authorized, controller.state == .stopped { start() }
        }
    }

    /// True when the dashboard should offer the one-click driver install button.
    var canInstallVirtualMic: Bool { virtualOutput == nil && AppModel.driverSourceURL() != nil }

    /// Where ClearMic's own virtual microphone driver can be found: bundled inside the app
    /// (`Contents/Resources`, placed there by `Scripts/build.sh`), next to the app in the release
    /// folder (`driver/`), or in the source checkout (`build/Driver/`).
    static func driverSourceURL() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("ClearMicVirtualMic.driver"))
        }
        let parent = Bundle.main.bundleURL.deletingLastPathComponent()
        candidates.append(parent.appendingPathComponent("driver/ClearMicVirtualMic.driver"))
        candidates.append(parent.appendingPathComponent("ClearMicVirtualMic.driver"))
        var up = Bundle.main.bundleURL   // .../build/DerivedData/Build/Products/<config>/ClearMic.app
        for _ in 0..<4 { up = up.deletingLastPathComponent() }
        candidates.append(up.appendingPathComponent("Driver/ClearMicVirtualMic.driver"))
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    private static func shellQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptEscaped(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Copies ClearMic's bundled virtual microphone driver into /Library/Audio/Plug-Ins/HAL using
    /// the standard macOS admin-password dialog (`osascript … with administrator privileges`).
    /// Nothing is downloaded; the driver is inside the app. Returns true when macOS lists the device.
    @discardableResult
    func installVirtualMic() async -> Bool {
        guard !installingDriver else { return false }
        guard let src = AppModel.driverSourceURL() else {
            driverInstallError = "This build does not contain the virtual microphone driver (build/Driver/ClearMicVirtualMic.driver)."
            log("Virtual microphone install: driver not found in the app")
            return false
        }
        installingDriver = true
        driverInstallError = nil
        defer { installingDriver = false }

        log("Installing virtual microphone driver (admin prompt)")
        let dest = "/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver"
        let q = AppModel.shellQuoted
        let cmd = [
            "mkdir -p '/Library/Audio/Plug-Ins/HAL'",
            "rm -rf " + q(dest),
            "ditto " + q(src.path) + " " + q(dest),
            "chown -R root:wheel " + q(dest),
            "chmod -R go-w " + q(dest),
            "killall coreaudiod || true",
        ].joined(separator: "; ")
        let prompt = "ClearMic wants to install its own virtual microphone driver (one-time; nothing is downloaded)."
        let script = "do shell script \"\(AppModel.appleScriptEscaped(cmd))\" with administrator privileges with prompt \"\(AppModel.appleScriptEscaped(prompt))\""

        let result = await Task.detached(priority: .userInitiated) { () -> (Int32, String) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script]
            let errPipe = Pipe()
            p.standardError = errPipe
            p.standardOutput = Pipe()
            do { try p.run() } catch { return (-1, "\(error)") }
            let err = errPipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(data: err, encoding: .utf8) ?? "")
        }.value

        if result.0 != 0 {
            let msg = result.1.trimmingCharacters(in: .whitespacesAndNewlines)
            if msg.contains("User canceled") || msg.contains("-128") {
                driverInstallError = "Install was cancelled. Press Install Virtual Microphone to try again."
                log("Virtual microphone install cancelled")
            } else {
                driverInstallError = "Could not install the virtual microphone: \(msg.isEmpty ? "osascript exited \(result.0)" : msg)"
                log("Virtual microphone install failed: \(msg)")
            }
            return false
        }

        log("Virtual microphone driver copied; waiting for Core Audio to list it")
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            devices.refresh()
            if virtualOutput != nil { break }
        }
        recheckDevices()
        if virtualOutput != nil {
            driverInstallError = nil
            log("Virtual microphone ready: \(virtualOutput?.name ?? "")")
            if controller.state == .stopped || controller.state == .missingVirtualMicrophone { start() }
            return true
        }
        driverInstallError = "The driver was copied, but macOS has not listed “ClearMic Virtual Mic” yet. Press Check Again."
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

    /// No network access from ClearMic: the virtual microphone is our own driver shipped inside
    /// the app (Driver/ in the source tree). Installing it copies it to the one folder macOS
    /// loads virtual audio drivers from; the app handles that with the standard admin dialog.
    static let virtualMicInstallSteps: [String] = [
        "Press “Install Virtual Microphone…” on the dashboard. macOS asks for your admin password once — the driver is already inside ClearMic, nothing is downloaded.",
        "Prefer doing it by hand? Double-click “Install Virtual Mic.command” in the ClearMic release folder, or run bash Scripts/install-driver.sh in the source folder.",
        "The driver is copied to /Library/Audio/Plug-Ins/HAL (the only place macOS loads virtual audio devices from) and coreaudiod restarts.",
        "Press Check Again. “ClearMic Virtual Mic” then appears in every call app's microphone list.",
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
            banner = "ClearMic's virtual microphone is not installed yet. It ships with ClearMic — press Install Virtual Microphone… to install it (macOS asks for your admin password once)."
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
