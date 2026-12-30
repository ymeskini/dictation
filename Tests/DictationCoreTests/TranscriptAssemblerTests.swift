import XCTest
@testable import DictationCore

final class TranscriptAssemblerTests: XCTestCase {
    func testLanguageCodes() {
        XCTAssertEqual(DictationLanguage.french.rawValue, "fr")
        XCTAssertEqual(DictationLanguage.arabic.modelFileName, "ar.tzf")
        XCTAssertTrue(DictationLanguage.arabic.isRightToLeft)
    }

    func testParsesEngineEvents() {
        let json = #"[{"type":"partial","open":[{"text":"Hello,","start":0.08,"end":0.44},{"text":"this","start":0.72,"end":0.88}],"tail":[{"text":"is","start":0.9,"end":1.0}]},{"type":"eou","at":9.96,"p":0.721},{"type":"commit","words":[{"text":"Let's","start":7.12,"end":7.36},{"text":"\n\n","start":8.00,"end":8.00,"join":true}]},{"type":"future","x":1}]"#
        let events = EngineEvent.parse(json: json)
        XCTAssertEqual(events, [
            .partial(open: [EngineWord(text: "Hello,"), EngineWord(text: "this")], tail: [EngineWord(text: "is")]),
            .eou(at: 9.96, p: 0.721),
            .commit([EngineWord(text: "Let's"), EngineWord(text: "\n\n", join: true)]),
        ])
        XCTAssertEqual(EngineEvent.parse(json: "[]"), [])
        XCTAssertEqual(EngineEvent.parse(json: "not json"), [])
        XCTAssertEqual(EngineEvent.parse(json: ""), [])
    }

    func testCommitsAndPartials() {
        var a = TranscriptAssembler()
        a.apply(json: #"[{"type":"partial","open":[{"text":"Hello,","start":0,"end":1},{"text":"world.","start":1,"end":2}],"tail":[]}]"#)
        XCTAssertEqual(a.committedText, "")
        XCTAssertEqual(a.partialText, "Hello, world.")
        a.apply(json: #"[{"type":"commit","words":[{"text":"Hello,","start":0,"end":1},{"text":"world.","start":1,"end":2}]},{"type":"partial","open":[{"text":"Next","start":3,"end":4}],"tail":[{"text":"one","start":4,"end":5}]}]"#)
        XCTAssertEqual(a.committedText, "Hello, world.")
        XCTAssertEqual(a.partialText, "Next one")
        XCTAssertEqual(a.fullText, "Hello, world. Next one")
        a.apply(json: #"[{"type":"commit","words":[{"text":"Next","start":3,"end":4},{"text":"one.","start":4,"end":5}]},{"type":"partial","open":[],"tail":[]}]"#)
        XCTAssertEqual(a.committedText, "Hello, world. Next one.")
        XCTAssertEqual(a.partialText, "")
        XCTAssertEqual(a.finalText, "Hello, world. Next one.")
    }

    func testReplaceSwapsAllCommittedWords() {
        var a = TranscriptAssembler()
        a.apply([.commit([EngineWord(text: "One."), EngineWord(text: "Two.")])])
        a.apply([.commit([EngineWord(text: "Three.")]),
                 .replace([EngineWord(text: "One."), EngineWord(text: "Two."),
                           EngineWord(text: "\n\n", join: true), EngineWord(text: "Three.", join: true)]),
                 .partial(open: [], tail: [])])
        XCTAssertEqual(a.finalText, "One. Two.\n\nThree.")
    }

    func testJoinAndLineBreakWords() {
        let words = [
            EngineWord(text: " Hello "), EngineWord(text: "wor"), EngineWord(text: "ld.", join: true),
            EngineWord(text: "\n", join: true), EngineWord(text: "New", join: true), EngineWord(text: "line."),
            EngineWord(text: "\n\n", join: true), EngineWord(text: "Para.", join: true),
            EngineWord(text: "\n\n", join: true),
        ]
        XCTAssertEqual(TranscriptAssembler.join(words), "Hello world.\nNew line.\n\nPara.")
        XCTAssertEqual(TranscriptAssembler.join(words, keepsLineBreaks: false), "Hello world. New line. Para.")
        // no leading break, no doubled spaces, empty words dropped
        XCTAssertEqual(TranscriptAssembler.join([EngineWord(text: "\n", join: true), EngineWord(text: ""),
                                                 EngineWord(text: "a  b"), EngineWord(text: "c")]), "a b c")
        XCTAssertEqual(TranscriptAssembler.join([]), "")
    }

    func testEngineEllipsisIsStrippedOnlyWhenTheEngineAddedIt() {
        // cut off mid-thought: eou p <= 0.5 in the finish batch, the engine wrote "..."
        var cut = TranscriptAssembler()
        cut.apply(json: #"[{"type":"eou","at":2.0,"p":0.21},{"type":"commit","words":[{"text":"I","start":0,"end":1},{"text":"think...","start":1,"end":2}]},{"type":"partial","open":[],"tail":[]}]"#)
        XCTAssertEqual(cut.finalText, "I think")

        // finished sentence: a model-written ellipsis stays
        var kept = TranscriptAssembler()
        kept.apply(json: #"[{"type":"commit","words":[{"text":"Well...","start":0,"end":1}]},{"type":"partial","open":[],"tail":[]}]"#)
        XCTAssertEqual(kept.finalText, "Well...")

        var done = TranscriptAssembler()
        done.apply(json: #"[{"type":"eou","at":2.0,"p":0.9},{"type":"commit","words":[{"text":"Done.","start":0,"end":1}]}]"#)
        XCTAssertEqual(done.finalText, "Done.")

        XCTAssertEqual(TranscriptAssembler.strippingTrailingEllipsis("wait… "), "wait")
        XCTAssertEqual(TranscriptAssembler.strippingTrailingEllipsis("..."), "")
    }
}
