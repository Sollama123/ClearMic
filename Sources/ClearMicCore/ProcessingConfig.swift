import CDSP
import Foundation

/// The five built-in processing profiles. Each maps to a distinct C preset table entry
/// (see Sources/CDSP/src/engine.c, kPresets) — they are not aliases.
public enum ProcessingProfile: String, CaseIterable, Identifiable, Sendable {
    case natural
    case balanced
    case maximum
    case teaching
    case lowPower = "low_power"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .natural: return "Natural"
        case .balanced: return "Balanced"
        case .maximum: return "Maximum"
        case .teaching: return "Teaching"
        case .lowPower: return "Low Power"
        }
    }

    public var detail: String {
        switch self {
        case .natural: return "Light touch. Preserves room tone and quiet detail."
        case .balanced: return "Everyday calls. Solid noise and keyboard reduction."
        case .maximum: return "Strongest noise removal. May soften quiet speech."
        case .teaching: return "Priority on typing while speaking. Strongest click suppression."
        case .lowPower: return "Skips neural inference on silence. Saves battery."
        }
    }

    public var symbolName: String {
        switch self {
        case .natural: return "leaf"
        case .balanced: return "dial.medium"
        case .maximum: return "shield.lefthalf.filled"
        case .teaching: return "keyboard"
        case .lowPower: return "battery.50percent"
        }
    }

    /// Raw C enum index used by cm_config_preset().
    public var cIndex: Int32 {
        switch self {
        case .natural: return 0
        case .balanced: return 1
        case .maximum: return 2
        case .teaching: return 3
        case .lowPower: return 4
        }
    }

    public var cValue: cm_profile { cm_profile(rawValue: UInt32(cIndex)) }

    /// Preset defaults straight from the C engine (single source of truth).
    public var presetConfig: ProcessingConfig {
        ProcessingConfig(cm_config_preset(cValue, -1))
    }

    public var defaultIsolationStrength: Double { Double(cm_config_preset(cValue, -1).isolation_strength) }
}

public extension Notification.Name {
    static let clearMicProfileWillChange = Notification.Name("ClearMic.profileWillChange")
}

/// Swift-friendly mirror of the C `cm_config` struct.
public struct ProcessingConfig: Equatable, Sendable {
    public var isolationStrength: Double
    public var transientDepthDb: Double
    public var transientEnabled: Bool
    public var gateFloorDb: Double
    public var gateThreshold: Double
    public var gateHoldMs: Double
    public var hpfHz: Double
    public var levelerEnabled: Bool
    public var levelerTargetDb: Double
    public var levelerMaxBoostDb: Double
    public var limiterEnabled: Bool
    public var lowPower: Bool
    public var outputGainDb: Double
    public var bypass: Bool
    public var muted: Bool

    public init(_ c: cm_config) {
        isolationStrength = Double(c.isolation_strength)
        transientDepthDb = Double(c.transient_depth_db)
        transientEnabled = c.transient_enabled != 0
        gateFloorDb = Double(c.gate_floor_db)
        gateThreshold = Double(c.gate_threshold)
        gateHoldMs = Double(c.gate_hold_ms)
        hpfHz = Double(c.hpf_hz)
        levelerEnabled = c.leveler_enabled != 0
        levelerTargetDb = Double(c.leveler_target_db)
        levelerMaxBoostDb = Double(c.leveler_max_boost_db)
        limiterEnabled = c.limiter_enabled != 0
        lowPower = c.low_power != 0
        outputGainDb = Double(c.output_gain_db)
        bypass = c.bypass != 0
        muted = c.muted != 0
    }

    public init(isolationStrength: Double, transientDepthDb: Double, transientEnabled: Bool,
                gateFloorDb: Double, gateThreshold: Double, gateHoldMs: Double, hpfHz: Double,
                levelerEnabled: Bool, levelerTargetDb: Double, levelerMaxBoostDb: Double,
                limiterEnabled: Bool, lowPower: Bool, outputGainDb: Double, bypass: Bool, muted: Bool) {
        self.isolationStrength = isolationStrength
        self.transientDepthDb = transientDepthDb
        self.transientEnabled = transientEnabled
        self.gateFloorDb = gateFloorDb
        self.gateThreshold = gateThreshold
        self.gateHoldMs = gateHoldMs
        self.hpfHz = hpfHz
        self.levelerEnabled = levelerEnabled
        self.levelerTargetDb = levelerTargetDb
        self.levelerMaxBoostDb = levelerMaxBoostDb
        self.limiterEnabled = limiterEnabled
        self.lowPower = lowPower
        self.outputGainDb = outputGainDb
        self.bypass = bypass
        self.muted = muted
    }

    public var defaultConfig: ProcessingConfig { ProcessingConfig(cm_config_default()) }

    public var cmConfig: cm_config {
        var c = cm_config()
        c.isolation_strength = Float(isolationStrength)
        c.transient_depth_db = Float(transientDepthDb)
        c.transient_enabled = transientEnabled ? 1 : 0
        c.gate_floor_db = Float(gateFloorDb)
        c.gate_threshold = Float(gateThreshold)
        c.gate_hold_ms = Float(gateHoldMs)
        c.hpf_hz = Float(hpfHz)
        c.leveler_enabled = levelerEnabled ? 1 : 0
        c.leveler_target_db = Float(levelerTargetDb)
        c.leveler_max_boost_db = Float(levelerMaxBoostDb)
        c.limiter_enabled = limiterEnabled ? 1 : 0
        c.low_power = lowPower ? 1 : 0
        c.output_gain_db = Float(outputGainDb)
        c.bypass = bypass ? 1 : 0
        c.muted = muted ? 1 : 0
        return c
    }

    public var clamped: ProcessingConfig {
        var c = cmConfig
        _ = cm_config_clamp(&c)
        return ProcessingConfig(c)
    }

    /// Human-readable description of what the isolation strength control changes.
    public static let isolationStrengthExplanation =
        "Isolation strength sets a delay-aligned blend between your original microphone signal (0%) and the full RNNoise neural denoiser output (100%). It is a dry/wet mix, not a change to the model's internals."
}

/// Builds the effective engine configuration from user settings + profile preset.
public enum ConfigBuilder {
    public static func make(profile: ProcessingProfile,
                            isolationStrength: Double,
                            levelerEnabled: Bool,
                            transientSuppressionEnabled: Bool,
                            lowPowerMode: Bool,
                            outputGainDb: Double,
                            bypass: Bool,
                            muted: Bool) -> ProcessingConfig {
        let strength = Float(min(max(isolationStrength, 0), 1))
        var c = cm_config_preset(profile.cValue, strength)
        c.leveler_enabled = levelerEnabled ? 1 : 0
        c.transient_enabled = transientSuppressionEnabled ? 1 : 0
        c.low_power = lowPowerMode ? 1 : 0
        c.output_gain_db = Float(min(max(outputGainDb, -24), 24))
        c.bypass = bypass ? 1 : 0
        c.muted = muted ? 1 : 0
        _ = cm_config_clamp(&c)
        return ProcessingConfig(c)
    }
}
