import AppKit
import Combine
import DictationCore
import SwiftUI

/// What the pill shows. All layout (which lines, how wide) is decided here, in one
/// place, so the view only draws and animates between explicit sizes.
@MainActor
final class HUDModel: ObservableObject {
    enum State: Equatable {
        /// Recording; shows the live transcript once there is one.
        case listening
        /// Recording ended, final pass running.
        case finalizing
        case inserted
        case copied
        case nothingHeard
        case error(String)
    }

    struct Line: Identifiable, Equatable {
        /// Line number in the whole transcript (stable while the text scrolls); negative for status messages.
        let id: Int
        let text: AttributedString
    }

    /// Everything whose change should animate. Text edits inside a line are not part of it.
    struct LayoutKey: Equatable {
        var state: State
        var textSize: CGSize
        var lineIDs: [Int]
        var language: DictationLanguage?
    }

    @Published private(set) var state: State = .listening
    @Published private(set) var lines: [Line] = []
    @Published private(set) var textSize = CGSize(width: 0, height: HUDMetrics.lineHeight)
    /// nil while auto-detect has not decided yet.
    @Published private(set) var language: DictationLanguage?

    let meter = LevelMeter()

    private var committed = ""
    private var partial = ""
    /// The text area only grows during one dictation, so a shrinking partial never makes the pill twitch.
    private var widthFloor: CGFloat = 0
    /// A line start that can no longer move (see `layoutTranscript`); wrapping resumes from here.
    private var anchor = (offset: 0, lineIndex: 0)

    var layoutKey: LayoutKey {
        LayoutKey(state: state, textSize: textSize, lineIDs: lines.map(\.id), language: language)
    }

    var showsLanguageBadge: Bool {
        state == .listening || state == .finalizing
    }

    var isRightToLeft: Bool {
        language?.isRightToLeft ?? false
    }

    // MARK: - Input

    func begin(language: DictationLanguage?) {
        committed = ""
        partial = ""
        widthFloor = 0
        anchor = (0, 0)
        meter.reset()
        self.language = language
        state = .listening
        relayout()
    }

    func update(_ update: TranscriptUpdate) {
        committed = update.committed
        partial = update.partial
        if let detected = update.language, detected != language {
            language = detected
        }
        relayout()
    }

    func setState(_ newState: State) {
        state = newState
        relayout()
    }

    // MARK: - Layout

    private func relayout() {
        let transcript = TranscriptLayout.join(committed: committed, partial: partial)
        switch state {
        case .listening, .finalizing:
            if transcript.isEmpty {
                layoutMessage(state == .listening ? "Listening…" : "Finishing…", color: Self.dimColor)
            } else {
                layoutTranscript(transcript)
            }
        case .inserted:
            layoutMessage("Inserted", color: Self.primaryColor)
        case .copied:
            layoutMessage("Copied — press ⌘V to paste", color: Self.primaryColor)
        case .nothingHeard:
            layoutMessage("Didn't catch that", color: Self.primaryColor)
        case .error(let message):
            layoutMessage(message, color: Self.primaryColor)
        }
    }

    /// Shows the last lines of the transcript. Only the text after `anchor` is wrapped again:
    /// a line is settled once the line after it also starts inside the committed text, because
    /// then every word that decided its breaks is final.
    private func layoutTranscript(_ transcript: String) {
        let committedLength = committed.utf16.count
        if committedLength < anchor.offset {
            anchor = (0, 0)
        }
        let tail = (transcript as NSString).substring(from: anchor.offset) as NSString
        let committedInTail = committedLength - anchor.offset
        let wrapped = TranscriptLayout.wrap(tail as String, font: HUDMetrics.font, maxWidth: HUDMetrics.maxTextWidth)
        let visible = wrapped.suffix(HUDMetrics.maxVisibleLines)

        let newLines = visible.map { line -> Line in
            let committedCount = min(max(committedInTail - line.range.location, 0), line.range.length)
            let head = tail.substring(with: NSRange(location: line.range.location, length: committedCount))
            let rest = tail.substring(with: NSRange(location: line.range.location + committedCount,
                                                    length: line.range.length - committedCount))
            var text = AttributedString(rest.isEmpty ? Self.trimmingTrailingSpace(head) : head)
            text.foregroundColor = Self.primaryColor
            var tentative = AttributedString(Self.trimmingTrailingSpace(rest))
            tentative.foregroundColor = Self.dimColor
            return Line(id: anchor.lineIndex + line.index, text: text + tentative)
        }

        widthFloor = max(widthFloor, visible.map(\.width).max() ?? 0)
        publish(newLines, width: widthFloor)

        let settled = wrapped.filter { $0.range.location <= committedInTail }
        if settled.count >= 2 {
            let line = settled[settled.count - 2]
            anchor = (anchor.offset + line.range.location, anchor.lineIndex + line.index)
        }
    }

    private func layoutMessage(_ message: String, color: Color) {
        let text = message as NSString
        let wrapped = TranscriptLayout.wrap(message, font: HUDMetrics.font, maxWidth: HUDMetrics.maxTextWidth)
        let visible = wrapped.prefix(HUDMetrics.maxVisibleLines)
        let isCut = wrapped.count > visible.count

        let newLines = visible.map { line -> Line in
            var string = Self.trimmingTrailingSpace(text.substring(with: line.range))
            if isCut && line.index == visible.count - 1 {
                string += "…"
            }
            var attributed = AttributedString(string)
            attributed.foregroundColor = color
            return Line(id: -1 - line.index, text: attributed)
        }
        publish(newLines, width: visible.map(\.width).max() ?? 0)
    }

    private func publish(_ newLines: [Line], width: CGFloat) {
        // 2 pt of slack: SwiftUI's text measurement can differ from CoreText's by a fraction.
        let size = CGSize(width: ceil(min(width, HUDMetrics.maxTextWidth)) + 2,
                          height: HUDMetrics.lineHeight * CGFloat(max(1, newLines.count)))
        if lines != newLines { lines = newLines }
        if textSize != size { textSize = size }
    }

    private static let primaryColor = Color.white.opacity(0.96)
    private static let dimColor = Color.white.opacity(0.55)

    private static func trimmingTrailingSpace(_ string: String) -> String {
        var result = Substring(string)
        while let last = result.last, last.isWhitespace {
            result.removeLast()
        }
        return String(result)
    }
}
