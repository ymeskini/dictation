import Foundation
import ServiceManagement

public enum LaunchAtLogin {
    /// False when not running from an .app bundle (e.g. `swift run`): the login item cannot be registered.
    public static var isAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public static var isEnabled: Bool {
        get {
            guard isAvailable else { return false }
            return SMAppService.mainApp.status == .enabled
        }
        set {
            do {
                try setEnabled(newValue)
            } catch {
                NSLog("SystemKit: launch at login could not be %@: %@",
                      newValue ? "enabled" : "disabled", error.localizedDescription)
            }
        }
    }

    /// Same as setting `isEnabled`, but reports the failure. Does nothing when `isAvailable` is false.
    public static func setEnabled(_ enabled: Bool) throws {
        guard isAvailable else { return }
        let service = SMAppService.mainApp
        if enabled {
            if service.status != .enabled { try service.register() }
        } else if service.status == .enabled || service.status == .requiresApproval {
            try service.unregister()
        }
    }
}
