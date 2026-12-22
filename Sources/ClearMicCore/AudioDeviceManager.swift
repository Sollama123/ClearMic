import CoreAudio
import Combine
import Foundation

/// Real Core Audio HAL device enumeration with event-driven property listeners.
///
/// Listens to: device list changes, default input/output device changes, and per-device
/// alive + nominal sample-rate changes. Property changes are coalesced (250 ms debounce)
/// and forwarded through `onDevicesChanged`, which the engine controller uses to detect
/// unplugged microphones, sample-rate changes and BlackHole being installed or removed.
@MainActor
public final class AudioDeviceManager: ObservableObject {
    @Published public private(set) var devices: [AudioDeviceInfo] = []
    @Published public private(set) var defaultInputDeviceID: AudioDeviceID = 0
    @Published public private(set) var defaultOutputDeviceID: AudioDeviceID = 0

    /// Called (debounced, on the main actor) after any relevant Core Audio property change.
    public var onDevicesChanged: (() -> Void)?

    private struct ListenerEntry {
        var objectID: AudioObjectID
        var address: AudioObjectPropertyAddress
        var block: AudioObjectPropertyListenerBlock
    }

    private var systemListeners: [ListenerEntry] = []
    private var deviceListeners: [AudioDeviceID: [ListenerEntry]] = [:]
    private var debounceTask: Task<Void, Never>?
    private var debounceToken: UInt64 = 0
    private var started = false

    public init(startImmediately: Bool = true) {
        if startImmediately {
            start()
        }
    }

    /// A fixed device list without hardware listeners (offscreen view rendering).
    public init(fixedDevices: [AudioDeviceInfo]) {
        devices = fixedDevices
    }

    deinit {
        // Blocks capture self weakly, so a missed removal cannot resurrect the manager;
        // we still unregister to avoid leaking HAL listener registrations.
        Self.removeListeners(systemListeners)
        for entries in deviceListeners.values {
            Self.removeListeners(entries)
        }
    }

    private nonisolated static func removeListeners(_ entries: [ListenerEntry]) {
        for entry in entries {
            var address = entry.address
            AudioObjectRemovePropertyListenerBlock(entry.objectID, &address, DispatchQueue.main, entry.block)
        }
    }

    public func start() {
        guard !started else { return }
        started = true
        installSystemListeners()
        refresh()
        installDeviceListeners()
    }

    // MARK: - Derived views

    public var microphones: [AudioDeviceInfo] { DeviceSelection.microphones(from: devices) }
    public var virtualDevices: [AudioDeviceInfo] { DeviceSelection.virtualDevices(from: devices) }
    public var blackHole2ch: AudioDeviceInfo? { DeviceSelection.blackHoleOutput(from: devices) }

    public var defaultOutputDevice: AudioDeviceInfo? {
        devices.first { $0.id == defaultOutputDeviceID }
    }

    public var defaultInputDevice: AudioDeviceInfo? {
        devices.first { $0.id == defaultInputDeviceID }
    }

    /// True when the system's default output is a virtual device (e.g. BlackHole), meaning
    /// audible test playback would be routed somewhere unexpected and should be refused.
    public var isDefaultOutputVirtual: Bool {
        defaultOutputDevice?.isVirtual ?? false
    }

    public func device(uid: String) -> AudioDeviceInfo? {
        devices.first { $0.uid == uid }
    }

    public func device(id: AudioDeviceID) -> AudioDeviceInfo? {
        devices.first { $0.id == id }
    }

    // MARK: - Enumeration

    public func refresh() {
        devices = Self.enumerateDevices()
        defaultInputDeviceID = Self.readAudioDeviceID(kAudioHardwarePropertyDefaultInputDevice) ?? 0
        defaultOutputDeviceID = Self.readAudioDeviceID(kAudioHardwarePropertyDefaultOutputDevice) ?? 0
        installDeviceListeners()
    }

    nonisolated public static func enumerateDevices() -> [AudioDeviceInfo] {
        var address = propertyAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }

        var result: [AudioDeviceInfo] = []
        for id in ids {
            guard let uid = readCFString(id, kAudioDevicePropertyDeviceUID) else { continue }
            let name = readCFString(id, kAudioObjectPropertyName) ?? "Unknown device"
            let transportRaw = readUInt32(id, kAudioDevicePropertyTransportType) ?? 0
            let rate = readDouble(id, kAudioDevicePropertyNominalSampleRate) ?? 0
            let alive = (readUInt32(id, kAudioDevicePropertyDeviceIsAlive) ?? 1) != 0
            let inChannels = channelCount(id, scope: kAudioObjectPropertyScopeInput)
            let outChannels = channelCount(id, scope: kAudioObjectPropertyScopeOutput)
            result.append(AudioDeviceInfo(id: id, uid: uid, name: name, transport: TransportType(fourCC: transportRaw),
                                          inputChannels: inChannels, outputChannels: outChannels,
                                          nominalSampleRate: rate, isAlive: alive))
        }
        return result.sorted { ($0.name.lowercased(), $0.uid) < ($1.name.lowercased(), $1.uid) }
    }

    // MARK: - HAL property helpers

    nonisolated static func propertyAddress(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    nonisolated static func readAudioDeviceID(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = propertyAddress(selector)
        var value: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    nonisolated static func readCFString(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> String? {
        var address = propertyAddress(selector, scope: scope)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let string = value?.takeRetainedValue() else { return nil }
        return string as String
    }

    nonisolated static func readUInt32(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector,
                           scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = propertyAddress(selector, scope: scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    nonisolated static func readDouble(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector,
                           scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Double? {
        var address = propertyAddress(selector, scope: scope)
        var value: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        return status == noErr ? Double(value) : nil
    }

    nonisolated static func channelCount(_ deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = propertyAddress(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                                   alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        var total = 0
        for buffer in list { total += Int(buffer.mNumberChannels) }
        return total
    }

    // MARK: - Listeners

    private func makeListener(selector: AudioObjectPropertySelector, object: AudioObjectID) -> ListenerEntry {
        var address = Self.propertyAddress(selector)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.scheduleDebouncedRefresh() }
        }
        AudioObjectAddPropertyListenerBlock(object, &address, DispatchQueue.main, block)
        return ListenerEntry(objectID: object, address: address, block: block)
    }

    private func installSystemListeners() {
        guard systemListeners.isEmpty else { return }
        let system = AudioObjectID(kAudioObjectSystemObject)
        systemListeners = [
            makeListener(selector: kAudioHardwarePropertyDevices, object: system),
            makeListener(selector: kAudioHardwarePropertyDefaultInputDevice, object: system),
            makeListener(selector: kAudioHardwarePropertyDefaultOutputDevice, object: system),
        ]
    }

    private func installDeviceListeners() {
        let presentIDs = Set(devices.map { $0.id })
        for (deviceID, entries) in deviceListeners where !presentIDs.contains(deviceID) {
            Self.removeListeners(entries)
            deviceListeners.removeValue(forKey: deviceID)
        }
        for device in devices where deviceListeners[device.id] == nil {
            deviceListeners[device.id] = [
                makeListener(selector: kAudioDevicePropertyDeviceIsAlive, object: AudioObjectID(device.id)),
                makeListener(selector: kAudioDevicePropertyNominalSampleRate, object: AudioObjectID(device.id)),
            ]
        }
    }

    private func scheduleDebouncedRefresh() {
        debounceToken &+= 1
        let token = debounceToken
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self, self.debounceToken == token else { return }
            self.refresh()
            self.onDevicesChanged?()
        }
    }

    /// Test/runtime hook: force the debounce to settle immediately (used by wake handling).
    public func handleSystemWake() {
        debounceTask?.cancel()
        refresh()
        onDevicesChanged?()
    }
}
