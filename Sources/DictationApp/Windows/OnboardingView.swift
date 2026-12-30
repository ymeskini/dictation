import SwiftUI
import SystemKit

/// Shown on first launch and whenever a required permission is missing.
struct OnboardingView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var permissions: PermissionsMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set up Dictation")
                    .font(.title2.bold())
                Text("Two permissions, then you can dictate into any app.")
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 10) {
                MicrophonePermissionRow(permissions: permissions)
                Divider()
                AccessibilityPermissionRow(permissions: permissions)
            }
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 8) {
                Text("How to use").font(.headline)
                ForEach(instructions, id: \.self) { line in
                    Label(line, systemImage: "circle.fill")
                        .labelStyle(BulletLabelStyle())
                }
            }

            HStack {
                Text(permissions.allGranted ? "Ready. Dictation lives in the menu bar." : "Waiting for permissions…")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { NSApp.keyWindow?.performClose(nil) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var instructions: [String] {
        let key = settings.trigger.displayName
        let hold = "Hold \(key) and speak; release to insert the text at the cursor."
        let tap = "Tap \(key) once for hands-free dictation; tap again to finish."
        let escape = "Press Esc while dictating to cancel."
        switch settings.mode {
        case .holdOrTap: return [hold, tap, escape]
        case .holdOnly: return [hold, escape]
        case .toggleOnly: return [tap, escape]
        }
    }
}

private struct BulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon
                .font(.system(size: 5))
                .foregroundStyle(.secondary)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            configuration.title
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
