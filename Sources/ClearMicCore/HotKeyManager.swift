import Carbon.HIToolbox
import Foundation

/// System-wide mute hotkey via Carbon RegisterEventHotKey. This does not require Accessibility
/// permission and does not use event taps (it never observes keystrokes, only this combination).
@MainActor
public final class HotKeyManager {
    public var onToggle: (() -> Void)?
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var registeredSpec: HotKeySpec?
    public private(set) var isRegistered = false
    private var installedHandler = false

    public init() {}

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    public func register(spec: HotKeySpec = .defaultSpec) -> Bool {
        unregister()
        if !installedHandler { installHandler() }
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(HotKeyIdentity.signature), id: HotKeyIdentity.id)
        let status = RegisterEventHotKey(spec.keyCode, spec.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            isRegistered = false
            return false
        }
        hotKeyRef = ref
        registeredSpec = spec
        isRegistered = true
        return true
    }

    public func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        registeredSpec = nil
        isRegistered = false
    }

    fileprivate func handleHotKey() {
        onToggle?()
    }

    private func installHandler() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var ref: EventHandlerRef?
        let status = InstallEventHandler(GetApplicationEventTarget(),
                                         hotKeyHandlerCallback, 1, &eventType, userData, &ref)
        if status == noErr {
            handlerRef = ref
            installedHandler = true
        }
    }
}

private func hotKeyHandlerCallback(_ nextHandler: EventHandlerCallRef?, _ event: EventRef?,
                                   _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
    guard status == noErr, hotKeyID.signature == OSType(HotKeyIdentity.signature), hotKeyID.id == HotKeyIdentity.id else {
        return OSStatus(eventNotHandledErr)
    }
    let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
    MainActor.assumeIsolated {
        manager.handleHotKey()
    }
    return noErr
}
