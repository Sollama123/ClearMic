import Foundation
import ServiceManagement

/// Launch-at-login through SMAppService (macOS 13+). No helper tool, no privileged install.
@MainActor
public enum LaunchAtLogin {
    public enum Status: String, Sendable {
        case enabled = "On"
        case disabled = "Off"
        case requiresApproval = "Needs approval in System Settings"
        case notFound = "Unavailable"
        case unknown = "Unknown"
    }

    public static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public static var status: Status {
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .notRegistered: return .disabled
        case .requiresApproval: return .requiresApproval
        case .notFound: return .notFound
        @unknown default: return .unknown
        }
    }

    public static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
        } else {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
        }
    }
}
