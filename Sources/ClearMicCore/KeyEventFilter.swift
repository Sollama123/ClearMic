import Foundation

/// Pure pass-through decision used by the app's local key-event monitor to suppress macOS alert
/// beeps for unhandled plain typing while preserving shortcuts, navigation keys, and text fields.
public enum KeyEventFilter {
    /// Virtual key codes that always pass through: Return (36), Tab (48), Space (49), Delete (51),
    /// Escape (53), Keypad Enter (76), Forward Delete (117), Home (115), Page Up (116), End (119),
    /// Page Down (121), Arrows (123–126), and F1–F12.
    public static let passThroughKeyCodes: Set<UInt16> = [
        36, 48, 49, 51, 53, 76, 117, 115, 116, 119, 121, 123, 124, 125, 126,
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
    ]

    /// Returns `true` when a keyDown/keyUp event should be swallowed to prevent `NSBeep()`.
    public static func shouldSwallow(
        keyCode: UInt16,
        hasShortcutModifier: Bool,
        isEditingText: Bool
    ) -> Bool {
        if hasShortcutModifier { return false }
        if passThroughKeyCodes.contains(keyCode) { return false }
        if isEditingText { return false }
        return true
    }
}
