import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics

/// Puts text where the cursor is, in whatever app is frontmost.
///
/// `.paste`: saves the whole clipboard, writes the text (flagged transient so clipboard managers skip
/// it), posts Cmd-V, then restores the clipboard if nobody else changed it meanwhile.
/// `.type`: posts Unicode key events in small chunks and never touches the clipboard.
/// Without Accessibility permission the text is left on the clipboard (`.copiedToClipboard`).
public final class TextInserter {
    public var method: InsertionMethod = .paste
    /// Restore what was on the clipboard after pasting.
    public var restoresClipboard = true
    /// Prepend a space when the character before the caret is not whitespace or an opening bracket/quote.
    /// Best effort through the Accessibility API; when the front app does not answer, the text goes in as-is.
    public var addsLeadingSpaceWhenNeeded = true
    /// How long the pasted text stays on the clipboard before the previous contents come back.
    public var clipboardRestoreDelay: TimeInterval = 0.4

    private var pendingRestore: PendingRestore?

    public init() {}

    public func insert(_ text: String) async -> InsertionOutcome {
        await performInsert(text)
    }

    // MARK: Flow

    @MainActor
    private func performInsert(_ text: String) async -> InsertionOutcome {
        guard !text.isEmpty else { return method == .paste ? .pasted : .typed }
        guard AXIsProcessTrusted() else {
            copyToClipboard(text)
            return .copiedToClipboard
        }

        var text = text
        if addsLeadingSpaceWhenNeeded,
           SmartSpacing.needsLeadingSpace(precedingText: FocusedText.textBeforeCaret(), insertion: text) {
            text = " " + text
        }

        // The trigger key may still be down: Cmd-V would turn into Cmd-Opt-V.
        await waitForModifiersReleased(timeout: 0.6)

        switch method {
        case .paste:
            return paste(text) ? .pasted : fallBackToClipboard(text)
        case .type:
            return await type(text) ? .typed : fallBackToClipboard(text)
        }
    }

    @MainActor
    private func fallBackToClipboard(_ text: String) -> InsertionOutcome {
        copyToClipboard(text)
        return .copiedToClipboard
    }

    @MainActor
    private func copyToClipboard(_ text: String) {
        // The user will paste by hand, so the previous clipboard is not brought back.
        pendingRestore?.task.cancel()
        pendingRestore = nil
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @MainActor
    private func waitForModifiersReleased(timeout: TimeInterval) async {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            let flags = CGEventSource.flagsState(.combinedSessionState).rawValue
            if flags & TriggerKeys.allGeneric == 0 { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: Paste

    @MainActor
    private func paste(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general

        // A restore of an earlier insertion is still waiting: the clipboard holds our own text,
        // so keep the snapshot taken back then instead of saving our text as "the user's clipboard".
        var snapshot: PasteboardSnapshot?
        if let pending = pendingRestore {
            pending.task.cancel()
            pendingRestore = nil
            if pasteboard.changeCount == pending.changeCount { snapshot = pending.snapshot }
        }
        if restoresClipboard, snapshot == nil {
            snapshot = PasteboardSnapshot(capturing: pasteboard)
        }

        let changeCount = TransientPasteboard.write(text, to: pasteboard)
        guard postCommandV() else { return false }

        if restoresClipboard, let snapshot {
            let delay = max(0.05, clipboardRestoreDelay)
            let task = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.pendingRestore = nil
                snapshot.restore(to: pasteboard, ifChangeCountIs: changeCount)
            }
            pendingRestore = PendingRestore(snapshot: snapshot, changeCount: changeCount, task: task)
        }
        return true
    }

    @MainActor
    private func postCommandV() -> Bool {
        let keyCode = KeyboardLayout.keyCode(producing: "v") ?? CGKeyCode(kVK_ANSI_V)
        let source = CGEventSource(stateID: .combinedSessionState)
        // Keys the user hits during the paste must not mix into it.
        source?.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return false }
        for event in [down, up] {
            event.flags = .maskCommand // exactly Command, whatever is physically held
            event.setIntegerValueField(.eventSourceUserData, value: SyntheticEventMarker.value)
            event.post(tap: .cgSessionEventTap)
        }
        return true
    }

    // MARK: Type

    @MainActor
    private func type(_ text: String) async -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        for piece in TextChunker.pieces(of: text) {
            let posted: Bool
            switch piece {
            case .text(let chunk):
                posted = postUnicode(chunk, source: source)
            case .newline:
                // Shift-Return: a line break everywhere, and never "send" in chat apps.
                posted = postKey(CGKeyCode(kVK_Return), flags: .maskShift, source: source)
            }
            guard posted else { return false }
            try? await Task.sleep(nanoseconds: 6_000_000)
        }
        return true
    }

    @MainActor
    private func postUnicode(_ chunk: String, source: CGEventSource?) -> Bool {
        let units = Array(chunk.utf16)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
        else { return false }
        for event in [down, up] {
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event.setIntegerValueField(.eventSourceUserData, value: SyntheticEventMarker.value)
            event.post(tap: .cgSessionEventTap)
        }
        return true
    }

    @MainActor
    private func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags, source: CGEventSource?) -> Bool {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return false }
        for event in [down, up] {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: SyntheticEventMarker.value)
            event.post(tap: .cgSessionEventTap)
        }
        return true
    }
}

private struct PendingRestore {
    let snapshot: PasteboardSnapshot
    let changeCount: Int
    let task: Task<Void, Never>
}

// MARK: - Pasteboard

/// Everything on a pasteboard: all items, all types.
struct PasteboardSnapshot {
    let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]

    init(capturing pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            }
        }
    }

    /// Puts the snapshot back, unless somebody else wrote to the pasteboard in between.
    @discardableResult
    func restore(to pasteboard: NSPasteboard, ifChangeCountIs expected: Int? = nil) -> Bool {
        if let expected, pasteboard.changeCount != expected { return false }
        pasteboard.clearContents()
        let restored: [NSPasteboardItem] = items.compactMap { entries in
            guard !entries.isEmpty else { return nil }
            let item = NSPasteboardItem()
            for entry in entries { item.setData(entry.data, forType: entry.type) }
            return item
        }
        if !restored.isEmpty { pasteboard.writeObjects(restored) }
        return true
    }
}

/// Our short-lived clipboard contents, marked per nspasteboard.org so clipboard managers ignore them.
enum TransientPasteboard {
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let autoGeneratedType = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")

    /// Writes the text and returns the pasteboard's change count afterwards.
    @discardableResult
    static func write(_ text: String, to pasteboard: NSPasteboard) -> Int {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: transientType)
        item.setData(Data(), forType: autoGeneratedType)
        pasteboard.writeObjects([item])
        return pasteboard.changeCount
    }
}

// MARK: - Typing chunks

enum TextChunker {
    enum Piece: Equatable {
        case text(String)
        case newline
    }

    /// Splits text into pieces of at most `maxUnits` UTF-16 units without ever cutting a grapheme
    /// cluster (a cluster longer than the limit becomes its own piece). Line breaks are separate pieces.
    static func pieces(of text: String, maxUnits: Int = 20) -> [Piece] {
        var pieces: [Piece] = []
        var current = ""
        var currentUnits = 0

        func flush() {
            if !current.isEmpty { pieces.append(.text(current)) }
            current = ""
            currentUnits = 0
        }

        for character in text {
            if character.isNewline { // "\n", "\r", "\r\n" (one Character), U+2028, U+2029…
                flush()
                pieces.append(.newline)
                continue
            }
            let units = character.utf16.count
            if currentUnits + units > maxUnits { flush() }
            current.append(character)
            currentUnits += units
        }
        flush()
        return pieces
    }
}

// MARK: - Smart spacing

enum SmartSpacing {
    /// After these, the dictated text follows directly.
    private static let noSpaceAfter: Set<Character> = [
        "(", "[", "{", "«", "“", "‘", "‹", "„", "‚", "¿", "¡",
        "'", "’", // apostrophe: l'… / l’…
        "/", "\\", "@", "#", "_", "-",
    ]
    /// Text starting with these attaches to what precedes it.
    private static let noSpaceBefore: Set<Character> = [
        ".", ",", ";", ":", "!", "?", ")", "]", "}", "»", "”", "’", "'", "…", "%",
        "،", "؛", "؟", // Arabic comma, semicolon, question mark
    ]

    static func needsLeadingSpace(precedingText: String?, insertion: String) -> Bool {
        guard let previous = precedingText?.last, let first = insertion.first else { return false }
        if previous.isWhitespace || previous.isNewline { return false }
        if noSpaceAfter.contains(previous) { return false }
        if previous.unicodeScalars.allSatisfy({
            $0.properties.generalCategory == .openPunctuation || $0.properties.generalCategory == .control
                || $0.properties.generalCategory == .format
        }) { return false }
        if first.isWhitespace || first.isNewline { return false }
        if noSpaceBefore.contains(first) { return false }
        return true
    }
}

/// Reads the text just before the caret of the focused element. Bounded to ~50 ms in total.
enum FocusedText {
    @MainActor
    static func textBeforeCaret() -> String? {
        let start = ProcessInfo.processInfo.systemUptime
        let budget: TimeInterval = 0.05
        func timeLeft() -> Bool { ProcessInfo.processInfo.systemUptime - start < budget }

        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.02)

        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID()
        else { return nil }
        let element = focusedRef as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.02)

        guard timeLeft() else { return nil }
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID()
        else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &selection), selection.location >= 0 else { return nil }
        if selection.location == 0 { return "" }

        guard timeLeft() else { return nil }
        // Two UTF-16 units, so a surrogate pair before the caret comes back whole.
        let length = min(2, selection.location)
        var before = CFRange(location: selection.location - length, length: length)
        if let rangeValue = AXValueCreate(.cfRange, &before) {
            var textRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, rangeValue, &textRef) == .success,
               let text = textRef as? String {
                return text
            }
        }

        guard timeLeft() else { return nil }
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
              let value = valueRef as? String
        else { return nil }
        let units = value.utf16
        guard selection.location <= units.count else { return nil }
        let end = units.index(units.startIndex, offsetBy: selection.location)
        let begin = units.index(end, offsetBy: -length)
        return String(utf16CodeUnits: Array(units[begin..<end]), count: length)
    }
}

// MARK: - Keyboard layout

enum KeyboardLayout {
    /// The key that yields `character` in the current layout, as a Cmd shortcut would see it
    /// (so "Dvorak – QWERTY ⌘" and non-Latin layouts resolve correctly). Main thread only.
    @MainActor
    static func keyCode(producing character: String) -> CGKeyCode? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        let keyboardType = UInt32(LMGetKbdType())
        let commandState = UInt32((cmdKey >> 8) & 0xFF)

        return layoutData.withUnsafeBytes { raw -> CGKeyCode? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for modifiers in [commandState, 0] {
                for keyCode in UInt16(0)..<UInt16(127) {
                    var deadKeys: UInt32 = 0
                    var length = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(
                        layout, keyCode, UInt16(kUCKeyActionDown), modifiers, keyboardType,
                        OptionBits(1 << kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
                    guard status == noErr, length > 0 else { continue }
                    if String(utf16CodeUnits: chars, count: length).lowercased() == character {
                        return CGKeyCode(keyCode)
                    }
                }
            }
            return nil
        }
    }
}
