import Foundation

/// One recognized word as the engine reports it.
struct EngineWord: Equatable {
    var text: String
    /// Written without a space before it (also set on the word after a line break).
    var join: Bool = false
}

/// One event of `tinyasr_session_push` / `tinyasr_session_finish`.
enum EngineEvent: Equatable {
    /// Final words, appended to what is committed.
    case commit([EngineWord])
    /// Replaces every committed word of the session (full-context paragraphs, at finish).
    case replace([EngineWord])
    /// Words that may still change: replaces the previous partial.
    case partial(open: [EngineWord], tail: [EngineWord])
    /// End-of-turn head: `p` > 0.5 means the sentence was finished.
    case eou(at: Double, p: Double)

    /// Parses the JSON array the engine returns. Unknown events are skipped; malformed JSON gives no events.
    static func parse(json: String) -> [EngineEvent] {
        guard let data = json.data(using: .utf8),
              let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        var events: [EngineEvent] = []
        events.reserveCapacity(array.count)
        for item in array {
            switch item["type"] as? String {
            case "commit": events.append(.commit(words(item["words"])))
            case "replace": events.append(.replace(words(item["words"])))
            case "partial": events.append(.partial(open: words(item["open"]), tail: words(item["tail"])))
            case "eou":
                events.append(.eou(at: (item["at"] as? NSNumber)?.doubleValue ?? 0,
                                   p: (item["p"] as? NSNumber)?.doubleValue ?? 0))
            default: break
            }
        }
        return events
    }

    private static func words(_ any: Any?) -> [EngineWord] {
        guard let list = any as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard let text = w["text"] as? String else { return nil }
            return EngineWord(text: text, join: (w["join"] as? Bool) ?? false)
        }
    }
}

/// Keeps the committed and tentative words of one session and turns them into clean text.
struct TranscriptAssembler {
    /// false: line / paragraph breaks from the engine become plain spaces.
    var keepsLineBreaks = true

    private(set) var committedWords: [EngineWord] = []
    private(set) var partialWords: [EngineWord] = []
    /// The last end-of-turn probability seen in the most recent batch of events (nil: none in that batch).
    private(set) var lastBatchEou: Double?

    private var committedCache: String?

    init(keepsLineBreaks: Bool = true) {
        self.keepsLineBreaks = keepsLineBreaks
    }

    mutating func apply(_ events: [EngineEvent]) {
        lastBatchEou = nil
        for event in events {
            switch event {
            case .commit(let words):
                committedWords.append(contentsOf: words)
                committedCache = nil
            case .replace(let words):
                committedWords = words
                committedCache = nil
            case .partial(let open, let tail):
                partialWords = open + tail
            case .eou(_, let p):
                lastBatchEou = p
            }
        }
    }

    mutating func apply(json: String) {
        apply(EngineEvent.parse(json: json))
    }

    /// Text that will not change any more.
    var committedText: String {
        mutating get {
            if let cached = committedCache { return cached }
            let text = Self.join(committedWords, keepsLineBreaks: keepsLineBreaks)
            committedCache = text
            return text
        }
    }

    /// Tentative text after the committed text.
    var partialText: String {
        Self.join(partialWords, keepsLineBreaks: keepsLineBreaks)
    }

    /// Everything, committed then tentative.
    var fullText: String {
        Self.join(committedWords + partialWords, keepsLineBreaks: keepsLineBreaks)
    }

    /// The text to insert once the session has finished. `finished` events must have been applied last.
    /// The engine writes "..." on the last word when its end-of-turn head thinks the speaker was cut off
    /// (an `eou` event with p <= 0.5 in the finish batch): that ellipsis is taken off. One the model heard stays.
    var finalText: String {
        var text = fullText
        if let p = lastBatchEou, p <= 0.5 {
            text = Self.strippingTrailingEllipsis(text)
        }
        return text
    }

    /// Words to text: a space between words unless `join`; "\n" / "\n\n" words are line / paragraph breaks.
    /// The result has single spaces, no space around line breaks, and no leading or trailing whitespace.
    static func join(_ words: [EngineWord], keepsLineBreaks: Bool = true) -> String {
        var out = ""
        var afterBreak = false
        for word in words {
            let isBreak = !word.text.isEmpty && word.text.allSatisfy { $0 == "\n" || $0 == "\r\n" }
            if isBreak {
                guard !out.isEmpty else { continue }
                if keepsLineBreaks {
                    while out.last == " " { out.removeLast() }
                    // never more than one blank line
                    let wanted = word.text.count >= 2 ? "\n\n" : "\n"
                    if out.hasSuffix("\n\n") { continue }
                    if out.hasSuffix("\n") {
                        if wanted == "\n\n" { out += "\n" }
                        continue
                    }
                    out += wanted
                }
                afterBreak = true
                continue
            }
            let text = collapseSpaces(word.text)
            guard !text.isEmpty else { continue }
            if !out.isEmpty, out.last != "\n", out.last != " " {
                // after a dropped line break the next word carries join = true, but it is a new sentence
                if !word.join || (afterBreak && !keepsLineBreaks) { out += " " }
            }
            out += text
            afterBreak = false
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func strippingTrailingEllipsis(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasSuffix("...") {
            t.removeLast(3)
        } else if t.hasSuffix("…") {
            t.removeLast()
        } else {
            return t
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Inner whitespace runs of one word (spaces, tabs, no-break spaces) to single spaces; edges trimmed.
    private static func collapseSpaces(_ s: String) -> String {
        if !s.contains(where: { $0.isWhitespace }) { return s }
        return s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
