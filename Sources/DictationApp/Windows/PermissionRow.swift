import SwiftUI
import SystemKit

/// One permission with its live status and the buttons that grant it.
/// Used by the onboarding window and by Settings › Permissions.
struct PermissionRow<Buttons: View>: View {
    let symbol: String
    let title: String
    let reason: String
    let state: PermissionState
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if state == .granted {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                VStack(alignment: .trailing, spacing: 6, content: buttons)
            }
        }
        .padding(.vertical, 4)
    }
}

struct MicrophonePermissionRow: View {
    @ObservedObject var permissions: PermissionsMonitor

    var body: some View {
        PermissionRow(symbol: "mic.fill",
                      title: "Microphone",
                      reason: "To hear you. Audio is recognized on this Mac and never stored.",
                      state: permissions.microphone) {
            if permissions.microphone == .notDetermined {
                Button("Allow…") {
                    Task {
                        _ = await Permissions.requestMicrophone()
                        permissions.refresh()
                    }
                }
            } else {
                Button("Open System Settings") { Permissions.openMicrophoneSettings() }
            }
        }
    }
}

struct AccessibilityPermissionRow: View {
    @ObservedObject var permissions: PermissionsMonitor

    var body: some View {
        PermissionRow(symbol: "accessibility",
                      title: "Accessibility",
                      reason: "For the global hotkey, and for typing the text into other apps.",
                      state: permissions.accessibility) {
            Button("Allow…") { Permissions.promptAccessibility() }
            Button("Open System Settings") { Permissions.openAccessibilitySettings() }
        }
    }
}
