import XCTest
@testable import SystemKit

final class GestureInterpreterTests: XCTestCase {
    private typealias Output = GestureInterpreter.Output

    private let down = GestureInterpreter.Event.triggerDown(otherModifiersDown: false)
    private let up = GestureInterpreter.Event.triggerUp
    private let key = GestureInterpreter.Event.keyDown(isEscape: false, isRepeat: false)
    private let escape = GestureInterpreter.Event.keyDown(isEscape: true, isRepeat: false)
    private let escapeUp = GestureInterpreter.Event.keyUp(isEscape: true)

    /// Feeds (event, time) pairs and returns the commands that came out.
    private func run(_ interpreter: inout GestureInterpreter,
                     _ events: [(GestureInterpreter.Event, TimeInterval)]) -> [DictationCommand] {
        events.compactMap { interpreter.handle($0.0, at: $0.1).command }
    }

    // MARK: holdOrTap

    func testStartIsImmediateOnPress() {
        var g = GestureInterpreter(mode: .holdOrTap)
        XCTAssertEqual(g.handle(down, at: 10), Output(command: .start))
        XCTAssertTrue(g.isRecording)
    }

    func testHoldOrTapLongHoldStopsOnRelease() {
        var g = GestureInterpreter(mode: .holdOrTap)
        XCTAssertEqual(run(&g, [(down, 0), (up, 1.2)]), [.start, .stop])
        XCTAssertEqual(g.phase, .idle)
    }

    func testHoldOrTapThresholdBoundary() {
        var g = GestureInterpreter(mode: .holdOrTap)
        XCTAssertEqual(run(&g, [(down, 0), (up, 0.35)]), [.start, .stop], "exactly the threshold is a hold")
        var h = GestureInterpreter(mode: .holdOrTap)
        XCTAssertEqual(run(&h, [(down, 0), (up, 0.34)]), [.start])
        XCTAssertEqual(h.phase, .latched)
    }

    func testHoldOrTapShortTapLatchesAndSecondPressStops() {
        var g = GestureInterpreter(mode: .holdOrTap)
        XCTAssertEqual(run(&g, [(down, 0), (up, 0.1)]), [.start])
        XCTAssertEqual(g.phase, .latched)
        XCTAssertEqual(g.handle(down, at: 5), Output(command: .stop))
        XCTAssertEqual(g.phase, .idle)
        XCTAssertEqual(g.handle(up, at: 9), .none, "release of the stopping press is ignored, however long")
        XCTAssertEqual(run(&g, [(down, 10), (up, 11)]), [.start, .stop], "usable again afterwards")
    }

    func testTypingWhileLatchedDoesNotCancel() {
        var g = GestureInterpreter(mode: .holdOrTap)
        XCTAssertEqual(run(&g, [(down, 0), (up, 0.1), (key, 1), (key, 2)]), [.start])
        XCTAssertEqual(g.phase, .latched)
    }

    // MARK: holdOnly

    func testHoldOnlyStopsOnRelease() {
        var g = GestureInterpreter(mode: .holdOnly)
        XCTAssertEqual(run(&g, [(down, 0), (up, 0.25)]), [.start, .stop])
        XCTAssertEqual(g.phase, .idle)
    }

    func testHoldOnlyAccidentalTapCancels() {
        var g = GestureInterpreter(mode: .holdOnly)
        XCTAssertEqual(run(&g, [(down, 0), (up, 0.19)]), [.start, .cancel])
        var h = GestureInterpreter(mode: .holdOnly)
        XCTAssertEqual(run(&h, [(down, 0), (up, 0.2)]), [.start, .stop])
    }

    // MARK: toggleOnly

    func testToggleOnlyPressStartsNextPressStops() {
        var g = GestureInterpreter(mode: .toggleOnly)
        XCTAssertEqual(run(&g, [(down, 0), (up, 3)]), [.start], "a long first press still only starts")
        XCTAssertEqual(g.phase, .latched)
        XCTAssertEqual(run(&g, [(down, 5), (up, 5.1)]), [.stop])
        XCTAssertEqual(g.phase, .idle)
        XCTAssertEqual(run(&g, [(down, 6), (up, 6.05), (down, 7), (up, 9)]), [.start, .stop])
    }

    // MARK: chords

    func testOtherKeyWhileHeldCancelsAndIgnoresUntilRelease() {
        for mode in HotkeyMode.allCases {
            var g = GestureInterpreter(mode: mode)
            XCTAssertEqual(g.handle(down, at: 0), Output(command: .start))
            XCTAssertEqual(g.handle(key, at: 0.1), Output(command: .cancel, swallow: false), "\(mode)")
            XCTAssertEqual(g.handle(key, at: 0.2), .none, "\(mode): second chord key")
            XCTAssertEqual(g.handle(up, at: 2), .none, "\(mode): release after a chord")
            XCTAssertEqual(g.phase, .idle)
            XCTAssertEqual(g.handle(down, at: 3), Output(command: .start), "\(mode): works again")
        }
    }

    func testOtherModifiersAlreadyDownDoesNotStart() {
        var g = GestureInterpreter(mode: .holdOrTap)
        XCTAssertEqual(run(&g, [(.triggerDown(otherModifiersDown: true), 0), (key, 0.1), (up, 1)]), [])
        XCTAssertEqual(g.phase, .idle)
        XCTAssertEqual(g.handle(down, at: 2), Output(command: .start))
    }

    func testAutoRepeatOfAnEarlierKeyIsNotAChord() {
        var g = GestureInterpreter(mode: .holdOrTap)
        let repeated = GestureInterpreter.Event.keyDown(isEscape: false, isRepeat: true)
        XCTAssertEqual(run(&g, [(down, 0), (repeated, 0.1), (repeated, 0.2), (up, 1)]), [.start, .stop])
    }

    func testKeysWhileIdlePassThrough() {
        var g = GestureInterpreter(mode: .holdOrTap)
        XCTAssertEqual(g.handle(key, at: 0), .none)
        XCTAssertEqual(g.handle(escape, at: 1), .none)
        XCTAssertEqual(g.handle(escapeUp, at: 1.1), .none)
        XCTAssertEqual(g.handle(up, at: 2), .none, "release without a press")
    }

    // MARK: escape

    func testEscapeWhileHeldCancelsAndIsSwallowed() {
        var g = GestureInterpreter(mode: .holdOrTap)
        XCTAssertEqual(g.handle(down, at: 0), Output(command: .start))
        XCTAssertEqual(g.handle(escape, at: 1), Output(command: .cancel, swallow: true))
        XCTAssertEqual(g.handle(.keyDown(isEscape: true, isRepeat: true), at: 1.5), Output(command: nil, swallow: true))
        XCTAssertEqual(g.handle(escapeUp, at: 1.6), Output(command: nil, swallow: true))
        XCTAssertEqual(g.handle(up, at: 2), .none, "trigger release after Escape")
        XCTAssertEqual(g.phase, .idle)
        // The next Escape belongs to the front app again.
        XCTAssertEqual(g.handle(escape, at: 3), .none)
        XCTAssertEqual(g.handle(escapeUp, at: 3.1), .none)
    }

    func testEscapeWhileLatchedCancels() {
        for mode in [HotkeyMode.holdOrTap, .toggleOnly] {
            var g = GestureInterpreter(mode: mode)
            XCTAssertEqual(run(&g, [(down, 0), (up, 0.1)]), [.start])
            XCTAssertEqual(g.handle(escape, at: 1), Output(command: .cancel, swallow: true), "\(mode)")
            XCTAssertEqual(g.handle(escapeUp, at: 1.1), Output(command: nil, swallow: true))
            XCTAssertEqual(run(&g, [(down, 2), (up, 3)]), mode == .holdOrTap ? [.start, .stop] : [.start])
        }
    }

    func testEscapeNotSwallowedWhenDisabled() {
        var g = GestureInterpreter(mode: .holdOrTap)
        g.swallowsEscape = false
        _ = g.handle(down, at: 0)
        XCTAssertEqual(g.handle(escape, at: 1), Output(command: .cancel, swallow: false))
        XCTAssertEqual(g.handle(escapeUp, at: 1.1), .none)
    }

    // MARK: duplicates and reset

    func testRepeatedTriggerDownNeverStartsTwice() {
        var g = GestureInterpreter(mode: .holdOrTap)
        XCTAssertEqual(run(&g, [(down, 0), (down, 0.01), (down, 0.5), (up, 1), (up, 1.01)]), [.start, .stop])
    }

    func testResetWhileLatchedReturnsToIdle() {
        var g = GestureInterpreter(mode: .holdOrTap)
        XCTAssertEqual(run(&g, [(down, 0), (up, 0.1)]), [.start])
        g.reset()
        XCTAssertEqual(g.phase, .idle)
        XCTAssertEqual(g.handle(down, at: 5), Output(command: .start), "a press after reset starts, not stops")
    }

    func testResetWhileHeldIgnoresTheRelease() {
        var g = GestureInterpreter(mode: .holdOrTap)
        XCTAssertEqual(g.handle(down, at: 0), Output(command: .start))
        g.reset()
        XCTAssertEqual(g.handle(key, at: 0.5), .none)
        XCTAssertEqual(g.handle(up, at: 1), .none)
        XCTAssertEqual(run(&g, [(down, 2), (up, 3)]), [.start, .stop])
    }

    func testResetWhenIdleIsHarmless() {
        var g = GestureInterpreter(mode: .holdOnly)
        g.reset()
        XCTAssertEqual(run(&g, [(down, 0), (up, 1)]), [.start, .stop])
    }

    // MARK: flag decoding

    func testTriggerKeyCodes() {
        XCTAssertEqual(TriggerKeys.keyCode(.rightOption), 61)
        XCTAssertEqual(TriggerKeys.keyCode(.rightCommand), 54)
        XCTAssertEqual(TriggerKeys.keyCode(.rightControl), 62)
        XCTAssertEqual(TriggerKeys.keyCode(.fn), 63)
        XCTAssertEqual(TriggerKeys.option, CGEventFlags.maskAlternate.rawValue)
        XCTAssertEqual(TriggerKeys.command, CGEventFlags.maskCommand.rawValue)
        XCTAssertEqual(TriggerKeys.control, CGEventFlags.maskControl.rawValue)
        XCTAssertEqual(TriggerKeys.shift, CGEventFlags.maskShift.rawValue)
        XCTAssertEqual(TriggerKeys.fn, CGEventFlags.maskSecondaryFn.rawValue)
    }

    func testIsDownTellsLeftFromRight() {
        let nonCoalesced: UInt64 = 0x100
        let rightDown = TriggerKeys.option | TriggerKeys.rightOption | nonCoalesced
        let leftOnly = TriggerKeys.option | TriggerKeys.leftOption | nonCoalesced
        XCTAssertTrue(TriggerKeys.isDown(.rightOption, flags: rightDown, wasDown: false))
        XCTAssertFalse(TriggerKeys.isDown(.rightOption, flags: nonCoalesced, wasDown: true))
        // Right released while left is still held: the generic bit stays set.
        XCTAssertFalse(TriggerKeys.isDown(.rightOption, flags: leftOnly, wasDown: true))
        // No device bits at all: fall back to toggling.
        XCTAssertTrue(TriggerKeys.isDown(.rightOption, flags: TriggerKeys.option, wasDown: false))
        XCTAssertFalse(TriggerKeys.isDown(.rightOption, flags: TriggerKeys.option, wasDown: true))
        XCTAssertTrue(TriggerKeys.isDown(.fn, flags: TriggerKeys.fn, wasDown: false))
        XCTAssertFalse(TriggerKeys.isDown(.fn, flags: 0, wasDown: true))
        XCTAssertTrue(TriggerKeys.isDown(.rightCommand, flags: TriggerKeys.command | TriggerKeys.rightCommand, wasDown: false))
        XCTAssertTrue(TriggerKeys.isDown(.rightControl, flags: TriggerKeys.control | TriggerKeys.rightControl, wasDown: false))
    }

    func testOtherModifiersDown() {
        let alone = TriggerKeys.option | TriggerKeys.rightOption | 0x100
        XCTAssertFalse(TriggerKeys.otherModifiersDown(.rightOption, flags: alone))
        XCTAssertFalse(TriggerKeys.otherModifiersDown(.rightOption, flags: alone | CGEventFlags.maskAlphaShift.rawValue),
                       "Caps Lock does not count")
        XCTAssertTrue(TriggerKeys.otherModifiersDown(.rightOption, flags: alone | TriggerKeys.leftOption))
        XCTAssertTrue(TriggerKeys.otherModifiersDown(.rightOption, flags: alone | TriggerKeys.shift))
        XCTAssertTrue(TriggerKeys.otherModifiersDown(.rightOption, flags: alone | TriggerKeys.command | TriggerKeys.leftCommand))
        XCTAssertFalse(TriggerKeys.otherModifiersDown(.fn, flags: TriggerKeys.fn))
        XCTAssertTrue(TriggerKeys.otherModifiersDown(.fn, flags: TriggerKeys.fn | TriggerKeys.control | TriggerKeys.leftControl))
    }
}
