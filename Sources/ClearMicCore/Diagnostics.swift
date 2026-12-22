import CDSP
import Foundation

/// Plain-text diagnostics report. Contains no audio, no speech content, no identifiers beyond
/// the names of local audio devices the user can already see in System Settings.
public enum DiagnosticsFormatter {
    public static func report(appVersion: String,
                              build: String,
                              osVersion: String,
                              architecture: String,
                              state: EngineState,
                              microphone: AudioDeviceInfo?,
                              virtualOutput: AudioDeviceInfo?,
                              config: ProcessingConfig,
                              metrics: EngineMetrics,
                              devices: [AudioDeviceInfo],
                              launchAtLogin: String,
                              hotKey: String,
                              recentLog: [String] = []) -> String {
        var lines: [String] = []
        lines.append("ClearMic Diagnostics")
        lines.append("====================")
        lines.append("App: ClearMic \(appVersion) (\(build))")
        lines.append("Engine: \(String(cString: cm_version_string())) | RNNoise model \(rnnoiseModelVersion())")
        lines.append("System: macOS \(osVersion) | \(architecture)")
        lines.append("State: \(describe(state))")
        lines.append("")
        lines.append("Routing")
        lines.append("  Microphone: \(microphone.map { "\($0.name) [\($0.transport.rawValue)] \(Int($0.nominalSampleRate)) Hz \($0.inputChannels) ch uid=\($0.uid)" } ?? "none")")
        lines.append("  Virtual output: \(virtualOutput.map { "\($0.name) \(Int($0.nominalSampleRate)) Hz \($0.outputChannels) ch uid=\($0.uid)" } ?? "none installed (ClearMic Virtual Mic / BlackHole 2ch not found)")")
        lines.append("  Launch at login: \(launchAtLogin)")
        lines.append("  Mute hotkey: \(hotKey)")
        lines.append("")
        lines.append("Processing")
        lines.append("  Isolation strength: \(String(format: "%.2f", config.isolationStrength)) | Transient suppression: \(config.transientEnabled ? String(format: "%.0f dB", config.transientDepthDb) : "off")")
        lines.append("  Gate threshold: \(String(format: "%.2f", config.gateThreshold)) hold \(Int(config.gateHoldMs)) ms floor \(String(format: "%.0f dB", config.gateFloorDb)) | HPF \(Int(config.hpfHz)) Hz")
        lines.append("  Leveler: \(config.levelerEnabled ? "on" : "off") | Limiter: \(config.limiterEnabled ? "on" : "off") | Low power: \(config.lowPower ? "on" : "off")")
        lines.append("  Output gain: \(String(format: "%+.1f dB", config.outputGainDb)) | Bypass: \(config.bypass ? "on" : "off") | Muted: \(config.muted ? "on" : "off")")
        lines.append("")
        lines.append("Live counters")
        lines.append("  Capture rate: \(Int(metrics.captureRate)) Hz | Output rate: \(Int(metrics.outputRate)) Hz")
        lines.append("  Frames processed: \(metrics.framesProcessed) | In \(String(format: "%.1f dBFS", metrics.inputRmsDb)) · Out \(String(format: "%.1f dBFS", metrics.outputRmsDb))")
        lines.append("  Speech probability: \(String(format: "%.2f", metrics.speechProbability)) | Gate: \(metrics.gateOpen ? "open" : "closed") (\(String(format: "%.1f dB", metrics.gateGainDb)))")
        lines.append("  Transient attenuation: \(String(format: "%.1f dB", metrics.transientGainDb)) | Leveler gain: \(String(format: "%+.1f dB", metrics.levelerGainDb)) | Wet mix: \(String(format: "%.2f", metrics.wetMix))")
        lines.append("  Ring: \(metrics.ringFillFrames)/\(metrics.ringTargetFrames) frames (\(String(format: "%.1f ms", metrics.ringFillMs))) | Drift correction: \(String(format: "%+.0f ppm", metrics.driftPpm))")
        lines.append("  Underruns: \(metrics.underrunEvents) events / \(metrics.underrunFrames) frames | Overruns: \(metrics.overrunEvents) events / \(metrics.droppedOutputFrames) frames dropped")
        lines.append("  Non-finite samples: \(metrics.nonfiniteSamples) | Clipped: \(metrics.clippedSamples) | Transients caught: \(metrics.transientTriggers) | Low-power skips: \(metrics.lowPowerSkips)")
        lines.append("  DSP time per 480-frame block: avg \(String(format: "%.0f µs", metrics.processTimeAvgUs)) max \(String(format: "%.0f µs", metrics.processTimeMaxUs))")
        lines.append("  Lock-free atomics: \(metrics.lockFreeAtomics ? "yes" : "NO (fallback lock in use)")")
        lines.append("")
        lines.append("Audio devices (\(devices.count))")
        for device in devices {
            let flags = [device.isAlive ? "alive" : "dead",
                         device.isSelectableAsMicrophone ? "mic-capable" : nil,
                         device.isSelectableAsVirtualOutput ? "virtual-output" : nil].compactMap { $0 }.joined(separator: ",")
            lines.append("  - \(device.name) | \(device.transport.rawValue) | in \(device.inputChannels) out \(device.outputChannels) | \(Int(device.nominalSampleRate)) Hz | \(flags)")
        }
        if !recentLog.isEmpty {
            lines.append("")
            lines.append("Recent events")
            for entry in recentLog.suffix(40) { lines.append("  \(entry)") }
        }
        lines.append("")
        lines.append("No audio content is included in this report.")
        return lines.joined(separator: "\n")
    }

    public static func describe(_ state: EngineState) -> String {
        switch state {
        case .stopped: return "Stopped"
        case .starting: return "Starting"
        case .running: return "Running"
        case .needsPermission: return "Microphone permission required"
        case .waitingForDevice(let message): return "Waiting for microphone — \(message)"
        case .missingVirtualMicrophone: return "Virtual microphone not installed"
        case .failed(let message): return "Failed — \(message)"
        }
    }

    public static func rnnoiseModelVersion() -> String {
        #if DEBUG
        return "0b50c45"
        #else
        return "0b50c45"
        #endif
    }
}

public enum SystemInfo {
    public static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.4.0-beta.1"
    }
    public static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "dev"
    }
    public static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
    public static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }
}
