import DictationCore
import Foundation
import SystemKit

// User-facing names and one-line explanations for the library enums,
// shared by the menu, the settings and the onboarding.

extension LanguageSelection {
    static let allChoices: [LanguageSelection] = [.auto] + DictationLanguage.allCases.map(LanguageSelection.fixed)

    /// "auto" or the language code; also what is stored in UserDefaults.
    var storageKey: String {
        switch self {
        case .auto: return "auto"
        case .fixed(let language): return language.rawValue
        }
    }

    /// Unknown keys fall back to auto-detect.
    init(storageKey: String) {
        self = DictationLanguage(rawValue: storageKey).map(LanguageSelection.fixed) ?? .auto
    }

    var displayName: String {
        switch self {
        case .auto: return "Auto-detect"
        case .fixed(let language): return language.displayName
        }
    }

    /// nil for auto-detect.
    var fixedLanguage: DictationLanguage? {
        switch self {
        case .auto: return nil
        case .fixed(let language): return language
        }
    }

    /// Models to load ahead of time for this choice.
    var languagesToPreload: [DictationLanguage] {
        switch self {
        case .auto: return DictationLanguage.allCases
        case .fixed(let language): return [language]
        }
    }
}

extension DictationLanguage {
    /// "EN", "FR", "AR".
    var badge: String { rawValue.uppercased() }
}

extension HotkeyMode {
    var title: String {
        switch self {
        case .holdOrTap: return "Hold or tap"
        case .holdOnly: return "Hold only"
        case .toggleOnly: return "Tap only"
        }
    }

    var explanation: String {
        switch self {
        case .holdOrTap: return "Hold to talk and release to insert, or tap once for hands-free and tap again to finish."
        case .holdOnly: return "Dictation runs only while the key is held."
        case .toggleOnly: return "Tap to start, tap again to finish."
        }
    }

    /// Short instruction for the menu, e.g. "Hold or tap Right Option (⌥)".
    func hint(for trigger: HotkeyTrigger) -> String {
        switch self {
        case .holdOrTap: return "Hold or tap \(trigger.displayName)"
        case .holdOnly: return "Hold \(trigger.displayName)"
        case .toggleOnly: return "Tap \(trigger.displayName)"
        }
    }
}

extension InsertionMethod {
    var title: String {
        switch self {
        case .paste: return "Paste"
        case .type: return "Type"
        }
    }

    var explanation: String {
        switch self {
        case .paste: return "Pastes with ⌘V. Fast and reliable for long text."
        case .type: return "Types the characters as key events. Never touches the clipboard."
        }
    }
}

extension TimeInterval {
    /// "1 minute", "5 minutes".
    var minutesLabel: String {
        let minutes = Int((self / 60).rounded())
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }
}
