import AppKit
import ApplicationServices
import AVFoundation

public enum Permissions {
    public static var microphone: PermissionState {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }

    /// Shows the system microphone prompt if not yet decided.
    public static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .denied, .restricted: return false
        case .notDetermined: break
        @unknown default: return false
        }
        // macOS kills an app bundle that asks without a usage description.
        if Bundle.main.bundleURL.pathExtension == "app",
           Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") == nil {
            NSLog("SystemKit: NSMicrophoneUsageDescription is missing from Info.plist; not requesting the microphone")
            return false
        }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }

    /// Accessibility covers both the global hotkey and synthetic paste/typing.
    /// macOS only reports granted or not, so this is never `.notDetermined`.
    public static var accessibility: PermissionState {
        AXIsProcessTrusted() ? .granted : .denied
    }

    /// Shows the system "would like to control this computer" prompt.
    public static func promptAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    public static func openMicrophoneSettings() {
        openPrivacyPane("Privacy_Microphone")
    }

    public static func openAccessibilitySettings() {
        openPrivacyPane("Privacy_Accessibility")
    }

    /// System Settings URLs for a Privacy & Security pane: current identifier first, pre-Ventura one as fallback.
    static func privacyPaneURLs(_ anchor: String) -> [URL] {
        [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)",
            "x-apple.systempreferences:com.apple.preference.security?\(anchor)",
        ].compactMap(URL.init(string:))
    }

    private static func openPrivacyPane(_ anchor: String) {
        for url in privacyPaneURLs(anchor) where NSWorkspace.shared.open(url) {
            return
        }
    }
}
