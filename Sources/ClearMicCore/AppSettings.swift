import Combine
import Foundation

/// User settings persisted in UserDefaults (no files, no cloud). Every key is namespaced so the
/// app never collides with other defaults. Changing any published value saves immediately and
/// notifies `onChange` so the engine controller can hot-apply the new configuration.
@MainActor
public final class AppSettings: ObservableObject {
    public enum Key {
        public static let microphoneUID = "clearmic.microphoneUID"
        public static let profile = "clearmic.profile"
        public static let isolationStrength = "clearmic.isolationStrength"
        public static let isolationCustomized = "clearmic.isolationCustomized"
        public static let levelerEnabled = "clearmic.levelerEnabled"
        public static let transientSuppression = "clearmic.transientSuppression"
        public static let lowPower = "clearmic.lowPower"
        public static let outputGainDb = "clearmic.outputGainDb"
        public static let bypass = "clearmic.bypass"
        public static let muted = "clearmic.muted"
        public static let hotkeyEnabled = "clearmic.hotkeyEnabled"
        public static let testRecordingSeconds = "clearmic.testRecordingSeconds"
        public static let meterRefreshReduced = "clearmic.meterRefreshReduced"
        public static let simpleMode = "clearmic.simpleMode"
    }

    private let defaults: UserDefaults
    private var isLoading = false

    @Published public var microphoneUID: String? { didSet { persist() } }
    @Published public private(set) var profile: ProcessingProfile { didSet { persist() } }
    @Published public var isolationStrength: Double { didSet { persist() } }
    @Published public private(set) var isolationCustomized: Bool { didSet { persist() } }
    @Published public var levelerEnabled: Bool { didSet { persist() } }
    @Published public var transientSuppressionEnabled: Bool { didSet { persist() } }
    @Published public var lowPowerMode: Bool { didSet { persist() } }
    @Published public var outputGainDb: Double { didSet { persist() } }
    @Published public var bypass: Bool { didSet { persist() } }
    @Published public var muted: Bool { didSet { persist() } }
    @Published public var hotkeyEnabled: Bool { didSet { persist() } }
    @Published public var testRecordingSeconds: Int { didSet { persist() } }
    @Published public var meterRefreshReduced: Bool { didSet { persist() } }
    /// Simple dashboard (fewer controls). New installs start simple; the full dashboard is one click away.
    @Published public var simpleMode: Bool { didSet { persist() } }

    public var onChange: (() -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let d = defaults
        let savedProfile = (d.string(forKey: Key.profile).flatMap(ProcessingProfile.init(rawValue:))) ?? .balanced
        profile = savedProfile
        let preset = savedProfile.presetConfig
        let savedStrength = d.object(forKey: Key.isolationStrength) as? Double
        isolationCustomized = (d.object(forKey: Key.isolationCustomized) as? Bool) ?? false
        isolationStrength = savedStrength ?? Double(preset.isolationStrength)
        levelerEnabled = (d.object(forKey: Key.levelerEnabled) as? Bool) ?? preset.levelerEnabled
        transientSuppressionEnabled = (d.object(forKey: Key.transientSuppression) as? Bool) ?? preset.transientEnabled
        lowPowerMode = (d.object(forKey: Key.lowPower) as? Bool) ?? preset.lowPower
        outputGainDb = (d.object(forKey: Key.outputGainDb) as? Double) ?? Double(preset.outputGainDb)
        bypass = (d.object(forKey: Key.bypass) as? Bool) ?? false
        // Mute is a live control, not a preference: a relaunch always starts unmuted.
        // (Recordings and the hotkey used to leave it on, so the next launch started silent.)
        muted = false
        d.removeObject(forKey: Key.muted)
        hotkeyEnabled = (d.object(forKey: Key.hotkeyEnabled) as? Bool) ?? true
        let savedSeconds = (d.object(forKey: Key.testRecordingSeconds) as? Int) ?? 8
        testRecordingSeconds = min(max(savedSeconds, 3), 20)
        meterRefreshReduced = (d.object(forKey: Key.meterRefreshReduced) as? Bool) ?? false
        simpleMode = (d.object(forKey: Key.simpleMode) as? Bool) ?? true
        microphoneUID = d.string(forKey: Key.microphoneUID)
    }

    private func persist() {
        guard !isLoading else { return }
        let d = defaults
        if let uid = microphoneUID { d.set(uid, forKey: Key.microphoneUID) } else { d.removeObject(forKey: Key.microphoneUID) }
        d.set(profile.rawValue, forKey: Key.profile)
        d.set(isolationStrength, forKey: Key.isolationStrength)
        d.set(isolationCustomized, forKey: Key.isolationCustomized)
        d.set(levelerEnabled, forKey: Key.levelerEnabled)
        d.set(transientSuppressionEnabled, forKey: Key.transientSuppression)
        d.set(lowPowerMode, forKey: Key.lowPower)
        d.set(outputGainDb, forKey: Key.outputGainDb)
        d.set(bypass, forKey: Key.bypass)
        d.set(hotkeyEnabled, forKey: Key.hotkeyEnabled)
        d.set(testRecordingSeconds, forKey: Key.testRecordingSeconds)
        d.set(meterRefreshReduced, forKey: Key.meterRefreshReduced)
        d.set(simpleMode, forKey: Key.simpleMode)
        onChange?()
    }

    /// Selecting a profile resets the sliders to that profile's preset defaults.
    public func selectProfile(_ newProfile: ProcessingProfile) {
        guard newProfile != profile else { return }
        profile = newProfile
        let preset = newProfile.presetConfig
        isLoading = true
        isolationStrength = Double(preset.isolationStrength)
        levelerEnabled = preset.levelerEnabled
        transientSuppressionEnabled = preset.transientEnabled
        lowPowerMode = preset.lowPower
        isLoading = false
        isolationCustomized = false
        persist()
    }

    public func setIsolationStrength(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        let presetValue = profile.defaultIsolationStrength
        isolationStrength = clamped
        isolationCustomized = abs(clamped - presetValue) > 0.005
    }

    public func resetProfileDefaults() {
        let preset = profile.presetConfig
        isLoading = true
        isolationStrength = Double(preset.isolationStrength)
        levelerEnabled = preset.levelerEnabled
        transientSuppressionEnabled = preset.transientEnabled
        lowPowerMode = preset.lowPower
        outputGainDb = 0
        isLoading = false
        isolationCustomized = false
        persist()
    }

    public var effectiveConfig: ProcessingConfig {
        ConfigBuilder.make(profile: profile,
                           isolationStrength: isolationStrength,
                           levelerEnabled: levelerEnabled,
                           transientSuppressionEnabled: transientSuppressionEnabled,
                           lowPowerMode: lowPowerMode,
                           outputGainDb: outputGainDb,
                           bypass: bypass,
                           muted: muted)
    }
}
