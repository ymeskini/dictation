import AppKit

// PUBLIC CONTRACT of SystemKit (value types; the classes live in the sibling files:
// HotkeyMonitor.swift, TextInserter.swift, Permissions.swift, SoundFeedback.swift, LaunchAtLogin.swift). The app target is written against these
// signatures: bodies may change freely (and move to other files), signatures
// may only be added to. Everything is called from, and calls back on, the main thread.

// MARK: - Hotkey

/// The single key that drives dictation. Modifier-only keys, so normal typing is never swallowed.
public enum HotkeyTrigger: String, CaseIterable, Codable, Sendable {
    case rightOption
    case rightCommand
    case rightControl
    case fn

    public var displayName: String {
        switch self {
        case .rightOption: return "Right Option (⌥)"
        case .rightCommand: return "Right Command (⌘)"
        case .rightControl: return "Right Control (⌃)"
        case .fn: return "Fn / Globe (🌐)"
        }
    }
}

/// How the trigger key behaves.
public enum HotkeyMode: String, CaseIterable, Codable, Sendable {
    /// Hold to talk, release to insert. A short tap latches hands-free mode; tap again to finish.
    case holdOrTap
    /// Only hold to talk.
    case holdOnly
    /// Only tap to start, tap to finish.
    case toggleOnly
}

/// What the app should do, already decoded from raw key events.
public enum DictationCommand: Sendable, Equatable {
    /// Begin recording.
    case start
    /// Finish recording and insert the text.
    case stop
    /// Throw the recording away (Escape while recording, or the trigger used as a normal modifier chord).
    case cancel
}

// MARK: - Text insertion

public enum InsertionOutcome: Sendable, Equatable {
    /// Pasted into the focused app.
    case pasted
    /// Typed as synthetic key events.
    case typed
    /// Could not insert; the text was left on the clipboard for a manual paste.
    case copiedToClipboard
}

public enum InsertionMethod: String, CaseIterable, Codable, Sendable {
    /// Clipboard + Cmd-V, then the previous clipboard is restored. Fast and reliable for long text.
    case paste
    /// Unicode key events; never touches the clipboard.
    case type
}

// MARK: - Permissions

public enum PermissionState: Sendable, Equatable {
    case granted
    case denied
    case notDetermined
}

// MARK: - Sounds

public enum FeedbackSound: Sendable {
    case start
    case stop
    case cancel
    case error
}
