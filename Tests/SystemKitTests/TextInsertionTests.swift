import AppKit
import XCTest
@testable import SystemKit

final class TextChunkerTests: XCTestCase {
    private func texts(_ pieces: [TextChunker.Piece]) -> [String] {
        pieces.compactMap { if case .text(let text) = $0 { return text } else { return nil } }
    }

    private func rejoined(_ pieces: [TextChunker.Piece]) -> String {
        pieces.map { piece -> String in
            switch piece {
            case .text(let text): return text
            case .newline: return "\n"
            }
        }.joined()
    }

    func testShortTextIsOnePiece() {
        XCTAssertEqual(TextChunker.pieces(of: "Bonjour"), [.text("Bonjour")])
        XCTAssertEqual(TextChunker.pieces(of: ""), [])
    }

    func testChunksRespectTheLimitAndRejoin() {
        let text = String(repeating: "Ceci est une phrase assez longue, dictée à voix haute. ", count: 8)
        let pieces = TextChunker.pieces(of: text)
        XCTAssertGreaterThan(pieces.count, 10)
        XCTAssertEqual(rejoined(pieces), text)
        for chunk in texts(pieces) { XCTAssertLessThanOrEqual(chunk.utf16.count, 20) }
    }

    func testNeverSplitsSurrogatePairsOrGraphemeClusters() {
        // Emoji (surrogate pairs), a ZWJ family (11 units), a flag, a decomposed é, Arabic with harakat.
        let text = "aaaaaaaaaaaaaaaaaaa😀😀😀 👨‍👩‍👧‍👦👨‍👩‍👧‍👦 🇫🇷🇫🇷🇫🇷🇫🇷🇫🇷🇫🇷 e\u{301}e\u{301}e\u{301}e\u{301}e\u{301}e\u{301}e\u{301}e\u{301}e\u{301}e\u{301}e\u{301} السَّلَامُ عَلَيْكُمْ وَرَحْمَةُ اللهِ"
        for limit in [1, 2, 3, 5, 7, 20] {
            let pieces = TextChunker.pieces(of: text, maxUnits: limit)
            XCTAssertEqual(rejoined(pieces), text, "limit \(limit)")
            // Same grapheme clusters, in order: none was cut in two.
            XCTAssertEqual(texts(pieces).flatMap { Array($0) }, Array(text), "limit \(limit)")
            for chunk in texts(pieces) {
                let units = Array(chunk.utf16)
                XCTAssertFalse(UTF16.isTrailSurrogate(units.first!), "limit \(limit): chunk starts mid-pair")
                XCTAssertFalse(UTF16.isLeadSurrogate(units.last!), "limit \(limit): chunk ends mid-pair")
                XCTAssertTrue(units.count <= limit || chunk.count == 1, "limit \(limit): \(chunk)")
            }
        }
    }

    func testOversizedClusterIsItsOwnPiece() {
        let family = "👨‍👩‍👧‍👦"
        XCTAssertEqual(TextChunker.pieces(of: "ab\(family)cd", maxUnits: 4), [.text("ab"), .text(family), .text("cd")])
    }

    func testNewlinesAreSeparatePieces() {
        XCTAssertEqual(TextChunker.pieces(of: "un\ndeux\r\ntrois\r\n\nfin\n"),
                       [.text("un"), .newline, .text("deux"), .newline, .text("trois"), .newline, .newline,
                        .text("fin"), .newline])
    }

    func testArabicAndFrenchSurvive() {
        let text = "مرحبا بالعالم، كيف حالك اليوم؟ Ça va très bien, où êtes-vous né ?"
        let pieces = TextChunker.pieces(of: text)
        XCTAssertEqual(rejoined(pieces), text)
        XCTAssertEqual(texts(pieces).map { Array($0.unicodeScalars) }.flatMap { $0 }, Array(text.unicodeScalars))
    }
}

final class SmartSpacingTests: XCTestCase {
    private func needs(_ before: String?, _ insertion: String) -> Bool {
        SmartSpacing.needsLeadingSpace(precedingText: before, insertion: insertion)
    }

    func testNoSpaceWhenNothingOrUnknownPrecedes() {
        XCTAssertFalse(needs(nil, "bonjour"))
        XCTAssertFalse(needs("", "bonjour"))
        XCTAssertFalse(needs("abc", ""))
    }

    func testSpaceAfterWordsAndSentenceEnds() {
        XCTAssertTrue(needs("Hello", "world"))
        XCTAssertTrue(needs("Fin.", "Début"))
        XCTAssertTrue(needs("ok,", "then"))
        XCTAssertTrue(needs("(aside)", "next"))
        XCTAssertTrue(needs("مرحبا", "بالعالم"))
        XCTAssertTrue(needs("كيف حالك؟", "بخير"))
        XCTAssertTrue(needs("😀", "ok"))
    }

    func testNoSpaceAfterWhitespace() {
        XCTAssertFalse(needs("Hello ", "world"))
        XCTAssertFalse(needs("Hello\n", "world"))
        XCTAssertFalse(needs("Hello\t", "world"))
        XCTAssertFalse(needs("Hello\u{00A0}", "world"), "non-breaking space")
    }

    func testNoSpaceAfterOpeningPunctuation() {
        for opener in ["(", "[", "{", "«", "“", "‘", "l'", "l’", "http:/", "@", "#", "peut-"] {
            XCTAssertFalse(needs("x " + opener, "mot"), opener)
        }
    }

    func testNoSpaceWhenInsertionStartsWithSpaceOrClosingPunctuation() {
        XCTAssertFalse(needs("Hello", " world"))
        XCTAssertFalse(needs("Hello", "\nworld"))
        for start in [".", ",", ";", ":", "!", "?", ")", "]", "»", "…", "،", "؟"] {
            XCTAssertFalse(needs("Hello", start + " suite"), start)
        }
    }
}

final class PasteboardSnapshotTests: XCTestCase {
    private var pasteboard: NSPasteboard!

    override func setUp() {
        super.setUp()
        // A private pasteboard: the user's clipboard is never touched.
        pasteboard = NSPasteboard(name: NSPasteboard.Name("systemkit.tests.\(UUID().uuidString)"))
        pasteboard.clearContents()
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
        pasteboard = nil
        super.tearDown()
    }

    private let customType = NSPasteboard.PasteboardType("com.example.systemkit.custom")

    private func fillWithTwoRichItems() {
        let first = NSPasteboardItem()
        first.setString("premier élément", forType: .string)
        first.setData(Data("<b>premier</b>".utf8), forType: .html)
        first.setData(Data([0, 1, 2, 3, 254, 255]), forType: customType)
        let second = NSPasteboardItem()
        second.setString("العنصر الثاني", forType: .string)
        XCTAssertTrue(pasteboard.writeObjects([first, second]))
    }

    func testRoundTripKeepsAllItemsAndTypes() {
        fillWithTwoRichItems()
        let snapshot = PasteboardSnapshot(capturing: pasteboard)
        XCTAssertEqual(snapshot.items.count, 2)

        let ourChange = TransientPasteboard.write("texte dicté", to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "texte dicté")
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 1)

        XCTAssertTrue(snapshot.restore(to: pasteboard, ifChangeCountIs: ourChange))
        let items = pasteboard.pasteboardItems ?? []
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].string(forType: .string), "premier élément")
        XCTAssertEqual(items[0].data(forType: .html), Data("<b>premier</b>".utf8))
        XCTAssertEqual(items[0].data(forType: customType), Data([0, 1, 2, 3, 254, 255]))
        XCTAssertEqual(items[1].string(forType: .string), "العنصر الثاني")
        XCTAssertFalse(pasteboard.types?.contains(TransientPasteboard.transientType) ?? false)
    }

    func testTransientMarkerIsPresentWhileOurTextIsOnThePasteboard() {
        TransientPasteboard.write("abc", to: pasteboard)
        XCTAssertTrue(pasteboard.types?.contains(TransientPasteboard.transientType) ?? false)
        XCTAssertTrue(pasteboard.types?.contains(.string) ?? false)
    }

    func testRestoreIsSkippedWhenSomeoneElseChangedThePasteboard() {
        fillWithTwoRichItems()
        let snapshot = PasteboardSnapshot(capturing: pasteboard)
        let ourChange = TransientPasteboard.write("texte dicté", to: pasteboard)

        // The user copies something during the restore delay.
        pasteboard.clearContents()
        pasteboard.setString("copie de l'utilisateur", forType: .string)

        XCTAssertFalse(snapshot.restore(to: pasteboard, ifChangeCountIs: ourChange))
        XCTAssertEqual(pasteboard.string(forType: .string), "copie de l'utilisateur")
    }

    func testEmptyPasteboardRoundTrip() {
        let snapshot = PasteboardSnapshot(capturing: pasteboard)
        XCTAssertTrue(snapshot.items.isEmpty)
        let ourChange = TransientPasteboard.write("abc", to: pasteboard)
        XCTAssertTrue(snapshot.restore(to: pasteboard, ifChangeCountIs: ourChange))
        XCTAssertNil(pasteboard.string(forType: .string))
        XCTAssertEqual(pasteboard.pasteboardItems?.count ?? 0, 0)
    }
}

final class SystemKitMiscTests: XCTestCase {
    func testContractDefaults() {
        XCTAssertFalse(HotkeyTrigger.fn.displayName.isEmpty)
        let inserter = TextInserter()
        XCTAssertEqual(inserter.method, .paste)
        XCTAssertTrue(inserter.restoresClipboard)
        XCTAssertTrue(inserter.addsLeadingSpaceWhenNeeded)
        let monitor = HotkeyMonitor()
        XCTAssertEqual(monitor.trigger, .rightOption)
        XCTAssertEqual(monitor.mode, .holdOrTap)
        XCTAssertFalse(monitor.isActive)
        monitor.trigger = .fn
        monitor.mode = .toggleOnly
        monitor.resetGesture() // no tap installed: must be harmless
        monitor.stop()
    }

    func testPrivacyPaneURLs() {
        let urls = Permissions.privacyPaneURLs("Privacy_Microphone").map(\.absoluteString)
        XCTAssertEqual(urls.first, "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone")
        XCTAssertEqual(urls.count, 2)
    }

    func testLaunchAtLoginIsInertOutsideAnAppBundle() throws {
        XCTAssertFalse(LaunchAtLogin.isAvailable)
        XCTAssertFalse(LaunchAtLogin.isEnabled)
        LaunchAtLogin.isEnabled = true // must neither crash nor register anything
        try LaunchAtLogin.setEnabled(true)
        XCTAssertFalse(LaunchAtLogin.isEnabled)
    }

    func testTonesAreShortQuietWavFiles() {
        for sound in [FeedbackSound.start, .stop, .cancel, .error] {
            let samples = ToneSynth.samples(for: ToneSynth.notes(for: sound))
            let duration = Double(samples.count) / ToneSynth.sampleRate
            XCTAssertGreaterThan(duration, 0.05, "\(sound)")
            XCTAssertLessThan(duration, 0.2, "\(sound)")
            let peak = samples.map { abs(Int($0)) }.max() ?? 0
            XCTAssertGreaterThan(peak, 1000, "\(sound) is audible")
            XCTAssertLessThanOrEqual(Double(peak), ToneSynth.amplitude * Double(Int16.max) + 1, "\(sound) is quiet")
            XCTAssertEqual(samples.first, 0, "\(sound) starts without a click")
            XCTAssertLessThan(abs(Int(samples.last ?? 0)), 400, "\(sound) ends without a click")

            let wav = ToneSynth.wav(for: sound)
            XCTAssertEqual(wav.count, 44 + samples.count * 2)
            XCTAssertEqual(String(decoding: wav.prefix(4), as: UTF8.self), "RIFF")
            XCTAssertEqual(String(decoding: wav[8..<16], as: UTF8.self), "WAVEfmt ")
        }
    }

    @MainActor
    func testKeyCodeLookupForV() {
        // Reads the current keyboard layout only; posts nothing.
        if let keyCode = KeyboardLayout.keyCode(producing: "v") {
            XCTAssertLessThan(keyCode, 127)
            print("keyCode producing v in the current layout:", keyCode)
        }
    }
}
