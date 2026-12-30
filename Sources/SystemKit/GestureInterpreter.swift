import Foundation

/// Pure gesture logic of the trigger key: raw key transitions in, dictation commands out.
/// No CGEvent, no clock: every event carries its own timestamp, so it is fully unit-testable.
struct GestureInterpreter {
    enum Event: Equatable {
        /// The trigger key went down. `otherModifiersDown`: some other modifier was already held.
        case triggerDown(otherModifiersDown: Bool)
        case triggerUp
        /// Any non-modifier key went down.
        case keyDown(isEscape: Bool, isRepeat: Bool)
        case keyUp(isEscape: Bool)
    }

    struct Output: Equatable {
        var command: DictationCommand?
        /// The event must not reach the front app (only ever true for an Escape that cancelled a recording).
        var swallow = false

        static let none = Output()
    }

    enum Phase: Equatable {
        case idle
        /// Recording, and the trigger is still down from the press that started it.
        case holding(since: TimeInterval)
        /// Recording hands-free; the trigger is up.
        case latched
    }

    var mode: HotkeyMode
    /// In `holdOrTap`: a press at least this long is push-to-talk, a shorter one latches.
    var holdThreshold: TimeInterval = 0.35
    /// In `holdOnly`: a press shorter than this is an accident and cancels.
    var accidentalTapThreshold: TimeInterval = 0.2
    var swallowsEscape = true

    private(set) var phase: Phase = .idle
    /// Physical state of the trigger key as far as we have seen.
    private(set) var triggerIsDown = false
    /// Ignore everything about the current physical press until the trigger is released.
    private(set) var ignoringUntilRelease = false
    /// An Escape key-down was swallowed, so its repeats and key-up are swallowed too.
    private var escapeSwallowed = false

    init(mode: HotkeyMode = .holdOrTap) {
        self.mode = mode
    }

    var isRecording: Bool { phase != .idle }

    /// Recording ended for another reason. A trigger that is still down stays ignored until released.
    mutating func reset() {
        phase = .idle
        ignoringUntilRelease = triggerIsDown
    }

    mutating func handle(_ event: Event, at time: TimeInterval) -> Output {
        switch event {
        case .triggerDown(let otherModifiersDown):
            // Repeated flagsChanged for a key we already know is down: never a second start.
            guard !triggerIsDown else { return .none }
            triggerIsDown = true
            switch phase {
            case .idle:
                if otherModifiersDown {
                    ignoringUntilRelease = true
                    return .none
                }
                phase = .holding(since: time)
                return Output(command: .start)
            case .latched:
                phase = .idle
                ignoringUntilRelease = true
                return Output(command: .stop)
            case .holding:
                return .none
            }

        case .triggerUp:
            guard triggerIsDown else { return .none }
            triggerIsDown = false
            if ignoringUntilRelease {
                ignoringUntilRelease = false
                return .none
            }
            guard case .holding(let since) = phase else { return .none }
            let held = time - since
            switch mode {
            case .holdOrTap:
                if held >= holdThreshold {
                    phase = .idle
                    return Output(command: .stop)
                }
                phase = .latched
                return .none
            case .holdOnly:
                phase = .idle
                return Output(command: held < accidentalTapThreshold ? .cancel : .stop)
            case .toggleOnly:
                phase = .latched
                return .none
            }

        case .keyDown(let isEscape, let isRepeat):
            if isEscape {
                if phase != .idle {
                    phase = .idle
                    ignoringUntilRelease = triggerIsDown
                    escapeSwallowed = swallowsEscape
                    return Output(command: .cancel, swallow: swallowsEscape)
                }
                // Auto-repeat of the Escape we swallowed.
                if escapeSwallowed && isRepeat { return Output(command: nil, swallow: true) }
                escapeSwallowed = false
                return .none
            }
            // A key that was already held before the trigger went down keeps repeating: not a chord.
            guard !isRepeat else { return .none }
            if case .holding = phase, triggerIsDown {
                // The trigger is being used as an ordinary modifier (e.g. right-option + e).
                phase = .idle
                ignoringUntilRelease = true
                return Output(command: .cancel)
            }
            return .none

        case .keyUp(let isEscape):
            if isEscape && escapeSwallowed {
                escapeSwallowed = false
                return Output(command: nil, swallow: true)
            }
            return .none
        }
    }
}

/// Decodes modifier flags of `flagsChanged` events for the trigger keys. Pure, works on raw flag bits.
enum TriggerKeys {
    // Device-independent masks (CGEventFlags).
    static let shift: UInt64 = 0x0002_0000
    static let control: UInt64 = 0x0004_0000
    static let option: UInt64 = 0x0008_0000
    static let command: UInt64 = 0x0010_0000
    static let fn: UInt64 = 0x0080_0000
    static let allGeneric: UInt64 = shift | control | option | command | fn

    // Device-dependent masks (NX_DEVICE…KEYMASK), which tell left from right.
    static let leftControl: UInt64 = 0x0001
    static let leftShift: UInt64 = 0x0002
    static let rightShift: UInt64 = 0x0004
    static let leftCommand: UInt64 = 0x0008
    static let rightCommand: UInt64 = 0x0010
    static let leftOption: UInt64 = 0x0020
    static let rightOption: UInt64 = 0x0040
    static let rightControl: UInt64 = 0x2000
    static let allDevice: UInt64 = leftControl | leftShift | rightShift | leftCommand | rightCommand
        | leftOption | rightOption | rightControl

    static let escapeKeyCode: Int64 = 53

    static func keyCode(_ trigger: HotkeyTrigger) -> Int64 {
        switch trigger {
        case .rightOption: return 61
        case .rightCommand: return 54
        case .rightControl: return 62
        case .fn: return 63
        }
    }

    static func genericMask(_ trigger: HotkeyTrigger) -> UInt64 {
        switch trigger {
        case .rightOption: return option
        case .rightCommand: return command
        case .rightControl: return control
        case .fn: return fn
        }
    }

    /// (own side, other side) device masks; fn has none.
    static func deviceMasks(_ trigger: HotkeyTrigger) -> (own: UInt64, sibling: UInt64) {
        switch trigger {
        case .rightOption: return (rightOption, leftOption)
        case .rightCommand: return (rightCommand, leftCommand)
        case .rightControl: return (rightControl, leftControl)
        case .fn: return (0, 0)
        }
    }

    /// Is the trigger down after a `flagsChanged` event that carried the trigger's keycode?
    static func isDown(_ trigger: HotkeyTrigger, flags: UInt64, wasDown: Bool) -> Bool {
        guard flags & genericMask(trigger) != 0 else { return false }
        let (own, sibling) = deviceMasks(trigger)
        if own == 0 { return true }
        if flags & own != 0 { return true }
        // The generic bit is explained by the key on the other side.
        if flags & sibling != 0 { return false }
        // Event without device bits (some remappers): the keycode matched, so it is a transition.
        return !wasDown
    }

    /// Any modifier other than the trigger itself is held (Caps Lock does not count).
    static func otherModifiersDown(_ trigger: HotkeyTrigger, flags: UInt64) -> Bool {
        let (own, _) = deviceMasks(trigger)
        if flags & allDevice & ~own != 0 { return true }
        return flags & allGeneric & ~genericMask(trigger) != 0
    }
}
