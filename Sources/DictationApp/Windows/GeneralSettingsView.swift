import DictationCore
import SwiftUI
import SystemKit

struct GeneralSettingsView: View {
    @ObservedObject var settings: SettingsStore
    @State private var microphones: [AudioInputDevice] = []
    @State private var launchesAtLogin = LaunchAtLogin.isEnabled

    var body: some View {
        Form {
            hotkeySection
            recognitionSection
            insertionSection
            appSection
        }
        .formStyle(.grouped)
        .onAppear {
            microphones = DictationEngine.inputDevices()
            launchesAtLogin = LaunchAtLogin.isEnabled
        }
    }

    private var hotkeySection: some View {
        Section("Hotkey") {
            Picker("Key", selection: $settings.trigger) {
                ForEach(HotkeyTrigger.allCases, id: \.self) { trigger in
                    Text(trigger.displayName).tag(trigger)
                }
            }
            if settings.trigger == .fn {
                caption("The Fn / Globe key may also trigger macOS's own Globe-key action. "
                        + "Change it in System Settings › Keyboard › “Press 🌐 key to”.")
            }
            Picker("Behavior", selection: $settings.mode) {
                ForEach(HotkeyMode.allCases, id: \.self) { mode in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(mode.title)
                        caption(mode.explanation)
                    }
                    .tag(mode)
                }
            }
            .pickerStyle(.radioGroup)
        }
    }

    private var recognitionSection: some View {
        Section("Recognition") {
            Picker("Language", selection: languageKey) {
                ForEach(LanguageSelection.allChoices, id: \.storageKey) { choice in
                    Text(choice.displayName).tag(choice.storageKey)
                }
            }
            Picker("Microphone", selection: $settings.inputDeviceUID) {
                Text("System Default").tag(String?.none)
                ForEach(microphones) { device in
                    Text(device.name).tag(String?.some(device.id))
                }
                if let uid = settings.inputDeviceUID, !microphones.contains(where: { $0.id == uid }) {
                    Text("Disconnected microphone").tag(String?.some(uid))
                }
            }
            Picker("Stop automatically after", selection: $settings.maxDuration) {
                ForEach(durationChoices, id: \.self) { duration in
                    Text(duration.minutesLabel).tag(duration)
                }
            }
        }
    }

    private var insertionSection: some View {
        Section("Text insertion") {
            Picker("Method", selection: $settings.insertionMethod) {
                ForEach(InsertionMethod.allCases, id: \.self) { method in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(method.title)
                        caption(method.explanation)
                    }
                    .tag(method)
                }
            }
            .pickerStyle(.radioGroup)
            Toggle("Restore the clipboard after pasting", isOn: $settings.restoresClipboard)
                .disabled(settings.insertionMethod != .paste)
            Toggle("Add a space after the inserted text", isOn: $settings.appendsTrailingSpace)
        }
    }

    private var appSection: some View {
        Section("App") {
            Toggle("Play sounds", isOn: $settings.soundsEnabled)
            Toggle("Launch at login", isOn: launchAtLogin)
                .disabled(!LaunchAtLogin.isAvailable)
            Toggle("Keep a history of transcripts", isOn: $settings.keepsHistory)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var languageKey: Binding<String> {
        Binding(get: { settings.language.storageKey },
                set: { settings.language = LanguageSelection(storageKey: $0) })
    }

    /// The system owns this setting; read it back so the toggle shows what actually happened.
    private var launchAtLogin: Binding<Bool> {
        Binding(get: { launchesAtLogin },
                set: { enabled in
                    LaunchAtLogin.isEnabled = enabled
                    launchesAtLogin = LaunchAtLogin.isEnabled
                })
    }

    /// The standard choices, plus the stored value if it was set to something else.
    private var durationChoices: [TimeInterval] {
        let choices = SettingsStore.maxDurationChoices
        return choices.contains(settings.maxDuration) ? choices : (choices + [settings.maxDuration]).sorted()
    }
}
