import CoreAudio
import Foundation

public enum TransportType: String, Sendable {
    case builtIn = "Built-in"
    case usb = "USB"
    case bluetooth = "Bluetooth"
    case bluetoothLE = "Bluetooth LE"
    case airPlay = "AirPlay"
    case aggregate = "Aggregate"
    case virtual = "Virtual"
    case thunderbolt = "Thunderbolt"
    case hdmi = "HDMI"
    case displayPort = "DisplayPort"
    case pci = "PCI"
    case fireWire = "FireWire"
    case avb = "AVB"
    case unknown = "Unknown"

    public init(fourCC: UInt32) {
        switch fourCC {
        case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
        case kAudioDeviceTransportTypeUSB: self = .usb
        case kAudioDeviceTransportTypeBluetooth: self = .bluetooth
        case kAudioDeviceTransportTypeBluetoothLE: self = .bluetoothLE
        case kAudioDeviceTransportTypeAirPlay: self = .airPlay
        case kAudioDeviceTransportTypeAggregate: self = .aggregate
        case kAudioDeviceTransportTypeVirtual: self = .virtual
        case kAudioDeviceTransportTypeThunderbolt: self = .thunderbolt
        case kAudioDeviceTransportTypeHDMI: self = .hdmi
        case kAudioDeviceTransportTypeDisplayPort: self = .displayPort
        case kAudioDeviceTransportTypePCI: self = .pci
        case kAudioDeviceTransportTypeFireWire: self = .fireWire
        case kAudioDeviceTransportTypeAVB: self = .avb
        default: self = .unknown
        }
    }
}

/// A Core Audio device. `uid` is the persistent identifier (kAudioDevicePropertyDeviceUID):
/// selection and persistence never depend on the human-readable name, so two devices with
/// identical names stay distinguishable.
public struct AudioDeviceInfo: Equatable, Hashable, Identifiable, Sendable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let transport: TransportType
    public let inputChannels: Int
    public let outputChannels: Int
    public let nominalSampleRate: Double
    public let isAlive: Bool

    public init(id: AudioDeviceID, uid: String, name: String, transport: TransportType,
                inputChannels: Int, outputChannels: Int, nominalSampleRate: Double, isAlive: Bool = true) {
        self.id = id
        self.uid = uid
        self.name = name
        self.transport = transport
        self.inputChannels = inputChannels
        self.outputChannels = outputChannels
        self.nominalSampleRate = nominalSampleRate
        self.isAlive = isAlive
    }

    public var isVirtual: Bool { transport == .virtual }

    public var isBlackHole2ch: Bool {
        uid.lowercased().contains("blackhole2ch") || name.lowercased().contains("blackhole 2ch")
    }

    /// ClearMic's own virtual microphone (Driver/cmm_virtual_mic.c: UID "ClearMicVirtualMic_UID",
    /// name "ClearMic Virtual Mic").
    public var isClearMicVirtualMic: Bool {
        uid.lowercased().contains("clearmicvirtualmic") || name.lowercased() == "clearmic virtual mic"
    }

    /// Physical microphones usable as ClearMic's input. Virtual devices (BlackHole etc.) and
    /// aggregate devices are excluded to prevent routing loops.
    public var isSelectableAsMicrophone: Bool {
        guard isAlive, inputChannels > 0, !isBlackHole2ch else { return false }
        switch transport {
        case .virtual, .aggregate: return false
        default: return true
        }
    }

    /// A virtual output ClearMic can feed: its own driver or BlackHole 2ch, with an output stream.
    public var isSelectableAsVirtualOutput: Bool {
        isAlive && (isClearMicVirtualMic || isBlackHole2ch) && outputChannels >= 1
    }

    public var displayLabel: String { "\(name) — \(transport.rawValue)" }
}

public enum MicPermissionStatus: String, Sendable {
    case authorized
    case denied
    case restricted
    case notDetermined
    case unknown
}

/// Pure selection logic (unit-tested without Core Audio hardware).
public enum DeviceSelection {
    /// Resolves a saved device strictly by UID. Returns nil when that device is absent:
    /// callers must never silently fall back to a different microphone.
    public static func resolveMicrophone(uid: String?, from devices: [AudioDeviceInfo]) -> AudioDeviceInfo? {
        guard let uid, !uid.isEmpty else { return nil }
        return devices.first { $0.uid == uid && $0.isSelectableAsMicrophone }
    }

    /// First-run default: the built-in microphone when present, else the system default
    /// input if selectable, else the first selectable physical input.
    public static func preferredFirstRunMicrophone(from devices: [AudioDeviceInfo],
                                                   defaultInputID: AudioDeviceID = 0) -> AudioDeviceInfo? {
        let candidates = devices.filter { $0.isSelectableAsMicrophone }
        if let builtIn = candidates.first(where: { $0.transport == .builtIn }) { return builtIn }
        if defaultInputID != 0, let def = candidates.first(where: { $0.id == defaultInputID }) { return def }
        return candidates.first
    }

    public static func microphones(from devices: [AudioDeviceInfo]) -> [AudioDeviceInfo] {
        devices
            .filter { $0.isSelectableAsMicrophone }
            .sorted { lhs, rhs in
                if (lhs.transport == .builtIn) != (rhs.transport == .builtIn) { return lhs.transport == .builtIn }
                if lhs.name != rhs.name { return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending }
                return lhs.uid < rhs.uid
            }
    }

    public static func blackHoleOutputs(from devices: [AudioDeviceInfo]) -> [AudioDeviceInfo] {
        devices.filter { $0.isSelectableAsVirtualOutput && $0.isBlackHole2ch }
    }

    public static func blackHoleOutput(from devices: [AudioDeviceInfo]) -> AudioDeviceInfo? {
        let outputs = blackHoleOutputs(from: devices)
        return outputs.first(where: { $0.uid.lowercased().contains("blackhole2ch") }) ?? outputs.first
    }

    /// ClearMic's own virtual microphone driver, when installed.
    public static func clearMicVirtualMic(from devices: [AudioDeviceInfo]) -> AudioDeviceInfo? {
        devices.first { $0.isSelectableAsVirtualOutput && $0.isClearMicVirtualMic }
    }

    /// Every device ClearMic can feed: its own driver and any BlackHole 2ch install.
    public static func virtualOutputs(from devices: [AudioDeviceInfo]) -> [AudioDeviceInfo] {
        devices.filter { $0.isSelectableAsVirtualOutput }
    }

    /// The virtual microphone ClearMic feeds: its own driver when installed (preferred — it is
    /// ours, MIT-licensed and tested with ClearMic), otherwise BlackHole 2ch as a fallback for
    /// people who already have it. nil when neither is present.
    public static func virtualOutput(from devices: [AudioDeviceInfo]) -> AudioDeviceInfo? {
        clearMicVirtualMic(from: devices) ?? blackHoleOutput(from: devices)
    }

    /// All virtual audio devices (for detection / display only).
    public static func virtualDevices(from devices: [AudioDeviceInfo]) -> [AudioDeviceInfo] {
        devices.filter { $0.transport == .virtual && $0.isAlive }
    }
}
