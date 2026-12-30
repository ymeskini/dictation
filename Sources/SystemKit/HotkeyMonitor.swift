import AppKit
import ApplicationServices
import CoreGraphics

/// Marks the key events this process posts itself (paste / typing), so the hotkey tap ignores them.
enum SyntheticEventMarker {
    static let value: Int64 = 0x44_49_43_54 // "DICT"
}

/// Watches the trigger key globally (needs Accessibility permission) and turns it into commands.
///
/// Gestures:
/// - Trigger down while idle → `.start` at once.
/// - `holdOrTap`: release after ≥ 0.35 s → `.stop`; a shorter tap latches hands-free and the next press → `.stop`.
/// - `holdOnly`: release → `.stop` (a tap under 0.2 s → `.cancel`).
/// - `toggleOnly`: press starts, the next press stops.
/// - Another key pressed while the trigger is held (trigger used as a normal modifier) → `.cancel`.
///   The trigger is ignored when other modifiers are already down.
/// - Escape while recording → `.cancel`; that one Escape is not passed to the front app (`swallowsEscape`).
///
/// Notes for the settings UI:
/// - `.fn`: macOS may also run its own "Press 🌐 key to" action (emoji picker, input source, system
///   dictation). Tell the user to set System Settings › Keyboard › "Press 🌐 key to" → "Do Nothing".
/// - While a password field has focus (secure input), macOS hides key events from every tap.
///
/// The tap runs on its own thread so a busy main thread never delays the user's typing;
/// `onCommand` is always delivered on the main thread.
public final class HotkeyMonitor {
    public var trigger: HotkeyTrigger = .rightOption {
        didSet { core.configure { $0.trigger = trigger } }
    }
    public var mode: HotkeyMode = .holdOrTap {
        didSet { core.configure { $0.interpreter.mode = mode } }
    }
    public var onCommand: ((DictationCommand) -> Void)?

    /// Keep the Escape that cancels a recording away from the front app. Every other event passes untouched.
    public var swallowsEscape = true {
        didSet { core.configure(resetting: false) { $0.interpreter.swallowsEscape = swallowsEscape } }
    }

    private let core = TapCore()
    private var tapThread: TapThread?

    public init() {
        core.deliver = { [weak self] command in
            DispatchQueue.main.async { self?.onCommand?(command) }
        }
    }

    deinit {
        stop()
    }

    /// Installs the global event tap. Returns false when the permission is missing; call again once granted.
    /// Never shows a permission prompt by itself.
    @discardableResult
    public func start() -> Bool {
        if let tapThread {
            if !CGEvent.tapIsEnabled(tap: tapThread.port) {
                CGEvent.tapEnable(tap: tapThread.port, enable: true)
            }
            if CGEvent.tapIsEnabled(tap: tapThread.port) { return true }
            stop()
        }
        guard AXIsProcessTrusted() else { return false }

        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
        let retained = Unmanaged.passRetained(core)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: hotkeyTapCallback,
            userInfo: retained.toOpaque()
        ) else {
            retained.release()
            return false
        }
        core.configure { $0.port = port }
        let thread = TapThread(port: port, retainedCore: retained)
        thread.start()
        tapThread = thread
        return true
    }

    public func stop() {
        guard let thread = tapThread else { return }
        tapThread = nil
        core.configure { $0.port = nil }
        thread.shutDown()
    }

    public var isActive: Bool {
        guard let tapThread else { return false }
        return CGEvent.tapIsEnabled(tap: tapThread.port)
    }

    /// Tell the monitor that recording ended for another reason (menu click, error, engine stop),
    /// so its gesture state returns to idle.
    public func resetGesture() {
        core.configure(resetting: false) { $0.interpreter.reset() }
    }
}

/// State shared between the main thread and the tap thread.
private final class TapCore: @unchecked Sendable {
    struct State {
        var trigger: HotkeyTrigger = .rightOption
        var interpreter = GestureInterpreter()
        var port: CFMachPort?
    }

    private let lock = NSLock()
    private var state = State()
    var deliver: ((DictationCommand) -> Void)?

    func configure(resetting: Bool = true, _ change: (inout State) -> Void) {
        lock.lock()
        change(&state)
        if resetting { state.interpreter.reset() }
        lock.unlock()
    }

    /// Runs on the tap thread for every key event. Returns true when the event must be swallowed.
    func process(type: CGEventType, event: CGEvent) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port = state.port { CGEvent.tapEnable(tap: port, enable: true) }
            // We may have missed the release while disabled.
            if state.interpreter.triggerIsDown {
                let flags = CGEventSource.flagsState(.hidSystemState).rawValue
                if flags & TriggerKeys.genericMask(state.trigger) == 0 {
                    emit(state.interpreter.handle(.triggerUp, at: now))
                }
            }
            return false
        }
        if event.getIntegerValueField(.eventSourceUserData) == SyntheticEventMarker.value { return false }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let output: GestureInterpreter.Output
        switch type {
        case .flagsChanged:
            guard keyCode == TriggerKeys.keyCode(state.trigger) else { return false }
            let flags = event.flags.rawValue
            let down = TriggerKeys.isDown(state.trigger, flags: flags, wasDown: state.interpreter.triggerIsDown)
            let gesture: GestureInterpreter.Event = down
                ? .triggerDown(otherModifiersDown: TriggerKeys.otherModifiersDown(state.trigger, flags: flags))
                : .triggerUp
            output = state.interpreter.handle(gesture, at: now)
        case .keyDown:
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            output = state.interpreter.handle(
                .keyDown(isEscape: keyCode == TriggerKeys.escapeKeyCode, isRepeat: isRepeat), at: now)
        case .keyUp:
            output = state.interpreter.handle(.keyUp(isEscape: keyCode == TriggerKeys.escapeKeyCode), at: now)
        default:
            return false
        }
        emit(output)
        return output.swallow
    }

    private func emit(_ output: GestureInterpreter.Output) {
        if let command = output.command { deliver?(command) }
    }
}

private func hotkeyTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let core = Unmanaged<TapCore>.fromOpaque(userInfo).takeUnretainedValue()
    return core.process(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
}

/// Dedicated run loop for the event tap.
private final class TapThread: Thread, @unchecked Sendable {
    let port: CFMachPort
    private let retainedCore: Unmanaged<TapCore>
    private let ready = DispatchSemaphore(value: 0)
    private var runLoop: CFRunLoop?

    init(port: CFMachPort, retainedCore: Unmanaged<TapCore>) {
        self.port = port
        self.retainedCore = retainedCore
        super.init()
        name = "SystemKit.HotkeyTap"
        qualityOfService = .userInteractive
    }

    override func main() {
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        ready.signal()
        // Polling the cancel flag makes shutdown immune to a stop request that arrives before the loop runs.
        while !isCancelled {
            CFRunLoopRunInMode(.defaultMode, 0.5, false)
        }
        CFMachPortInvalidate(port)
        retainedCore.release()
    }

    func shutDown() {
        ready.wait()
        ready.signal()
        CGEvent.tapEnable(tap: port, enable: false)
        cancel()
        if let runLoop { CFRunLoopStop(runLoop) }
    }
}
