import Carbon.HIToolbox
import Foundation

/// Pure description of the global mute hotkey (tested without Carbon).
public struct HotKeySpec: Equatable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32

    /// Default: ⌃⌥⌘M (Control-Option-Command-M).
    public static let defaultSpec = HotKeySpec(keyCode: UInt32(kVK_ANSI_M),
                                               modifiers: UInt32(controlKey | optionKey | cmdKey))

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var displayString: String {
        var parts = ""
        if modifiers & UInt32(controlKey) != 0 { parts += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { parts += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { parts += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { parts += "⌘" }
        return parts + Self.keyName(for: keyCode)
    }

    public static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_K: return "K"
        case kVK_Space: return "Space"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        default: return "Key \(keyCode)"
        }
    }
}

/// EventHotKeyID.signature ('CLMC') and id used by the Carbon registration.
public enum HotKeyIdentity {
    public static let signature: UInt32 = 0x434C_4D43 // 'CLMC'
    public static let id: UInt32 = 1
}
