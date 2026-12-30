import AppKit
import CoreText

/// Greedy line breaking with CoreText. Breaking from the start of the text is
/// prefix-stable: appending words never moves words in earlier lines, which is
/// what keeps the live transcript from reflowing as partials change.
enum TranscriptLayout {
    struct Line: Equatable {
        let index: Int
        /// UTF-16 range in the wrapped text.
        let range: NSRange
        /// Width without trailing whitespace.
        let width: CGFloat
    }

    static func wrap(_ text: String, font: NSFont, maxWidth: CGFloat) -> [Line] {
        guard !text.isEmpty else { return [] }
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let length = attributed.length

        var lines: [Line] = []
        var start = 0
        while start < length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(maxWidth)))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
            lines.append(Line(index: lines.count, range: NSRange(location: start, length: count), width: CGFloat(width)))
            start += count
        }
        return lines
    }

    /// Committed text followed by the partial, with one space between them when neither brings its own.
    static func join(committed: String, partial: String) -> String {
        guard let last = committed.last else { return partial }
        guard let first = partial.first else { return committed }
        return last.isWhitespace || first.isWhitespace ? committed + partial : committed + " " + partial
    }
}
