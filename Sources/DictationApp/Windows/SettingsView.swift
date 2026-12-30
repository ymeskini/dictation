import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var history: HistoryStore
    @ObservedObject var permissions: PermissionsMonitor

    var body: some View {
        TabView {
            GeneralSettingsView(settings: settings)
                .tabItem { Label("General", systemImage: "gearshape") }
            PermissionsSettingsView(permissions: permissions)
                .tabItem { Label("Permissions", systemImage: "lock.shield") }
            HistorySettingsView(history: history, keepsHistory: settings.keepsHistory)
                .tabItem { Label("History", systemImage: "clock") }
            AboutSettingsView()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 560, height: 600)
    }
}

private struct PermissionsSettingsView: View {
    @ObservedObject var permissions: PermissionsMonitor

    var body: some View {
        Form {
            Section {
                MicrophonePermissionRow(permissions: permissions)
                AccessibilityPermissionRow(permissions: permissions)
            } footer: {
                Text("The status updates on its own after you change a switch in System Settings.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct AboutSettingsView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "mic.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text("Dictation").font(.title2.bold())
            Text("On-device speech recognition by TinyASR (Apache-2.0). Nothing you say leaves this Mac.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
