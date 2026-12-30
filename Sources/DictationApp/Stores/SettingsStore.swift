import Combine
import DictationCore
import Foundation
import SystemKit

/// Every user preference, persisted in UserDefaults. The single source of truth:
/// the UI binds to it and the coordinator forwards changes to the system components.
@MainActor
final class SettingsStore: ObservableObject {
    private enum Key {
        static let trigger = "hotkeyTrigger"
        static let mode = "hotkeyMode"
        static let language = "language"
        static let inputDeviceUID = "inputDeviceUID"
        static let insertionMethod = "insertionMethod"
        static let restoresClipboard = "restoresClipboard"
        static let appendsTrailingSpace = "appendsTrailingSpace"
        static let soundsEnabled = "soundsEnabled"
        static let keepsHistory = "keepsHistory"
        static let maxDuration = "maxDurationSeconds"
        static let hasSeenOnboarding = "hasSeenOnboarding"
    }

    static let maxDurationChoices: [TimeInterval] = [60, 120, 300, 600, 1800]

    private let defaults: UserDefaults

    @Published var trigger: HotkeyTrigger {
        didSet { defaults.set(trigger.rawValue, forKey: Key.trigger) }
    }
    @Published var mode: HotkeyMode {
        didSet { defaults.set(mode.rawValue, forKey: Key.mode) }
    }
    @Published var language: LanguageSelection {
        didSet { defaults.set(language.storageKey, forKey: Key.language) }
    }
    /// nil = system default input.
    @Published var inputDeviceUID: String? {
        didSet { defaults.set(inputDeviceUID, forKey: Key.inputDeviceUID) }
    }
    @Published var insertionMethod: InsertionMethod {
        didSet { defaults.set(insertionMethod.rawValue, forKey: Key.insertionMethod) }
    }
    @Published var restoresClipboard: Bool {
        didSet { defaults.set(restoresClipboard, forKey: Key.restoresClipboard) }
    }
    @Published var appendsTrailingSpace: Bool {
        didSet { defaults.set(appendsTrailingSpace, forKey: Key.appendsTrailingSpace) }
    }
    @Published var soundsEnabled: Bool {
        didSet { defaults.set(soundsEnabled, forKey: Key.soundsEnabled) }
    }
    @Published var keepsHistory: Bool {
        didSet { defaults.set(keepsHistory, forKey: Key.keepsHistory) }
    }
    /// Recording stops on its own after this many seconds.
    @Published var maxDuration: TimeInterval {
        didSet { defaults.set(maxDuration, forKey: Key.maxDuration) }
    }
    @Published var hasSeenOnboarding: Bool {
        didSet { defaults.set(hasSeenOnboarding, forKey: Key.hasSeenOnboarding) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.restoresClipboard: true,
            Key.appendsTrailingSpace: true,
            Key.soundsEnabled: true,
            Key.keepsHistory: true,
            Key.maxDuration: 300.0,
        ])
        trigger = defaults.string(forKey: Key.trigger).flatMap(HotkeyTrigger.init(rawValue:)) ?? .rightOption
        mode = defaults.string(forKey: Key.mode).flatMap(HotkeyMode.init(rawValue:)) ?? .holdOrTap
        language = LanguageSelection(storageKey: defaults.string(forKey: Key.language) ?? "")
        inputDeviceUID = defaults.string(forKey: Key.inputDeviceUID)
        insertionMethod = defaults.string(forKey: Key.insertionMethod).flatMap(InsertionMethod.init(rawValue:)) ?? .paste
        restoresClipboard = defaults.bool(forKey: Key.restoresClipboard)
        appendsTrailingSpace = defaults.bool(forKey: Key.appendsTrailingSpace)
        soundsEnabled = defaults.bool(forKey: Key.soundsEnabled)
        keepsHistory = defaults.bool(forKey: Key.keepsHistory)
        let storedDuration = defaults.double(forKey: Key.maxDuration)
        maxDuration = storedDuration >= 10 ? storedDuration : 300
        hasSeenOnboarding = defaults.bool(forKey: Key.hasSeenOnboarding)
    }
}
