import XCTest
@testable import DictationCore

final class EngineTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let models = root.appendingPathComponent("Resources/Models", isDirectory: true)
    static let fixtures = root.appendingPathComponent("Tests/Fixtures", isDirectory: true)
    // one engine: the models stay loaded across tests
    static let engine = DictationEngine(modelsDirectory: models)

    var engine: DictationEngine { Self.engine }

    override func setUpWithError() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Self.models.appendingPathComponent("silero_vad.onnx").path),
                          "models not found in \(Self.models.path)")
    }

    func samples(_ name: String, seconds: Double? = nil) throws -> [Float] {
        let all = try AudioFileReader.loadSamples(from: Self.fixtures.appendingPathComponent("\(name).wav"))
        guard let seconds else { return all }
        return Array(all.prefix(Int(seconds * 16_000)))
    }

    /// Lowercased, without punctuation or Arabic diacritics / hamza variants.
    func normalized(_ s: String) -> String {
        var t = s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        for (a, b) in [("أ", "ا"), ("إ", "ا"), ("آ", "ا"), ("ى", "ي"), ("ة", "ه")] { t = t.replacingOccurrences(of: a, with: b) }
        return t
    }

    func assertContains(_ text: String, _ words: [String], atLeast: Int, file: StaticString = #filePath, line: UInt = #line) {
        let t = normalized(text)
        let found = words.filter { t.contains(normalized($0)) }
        XCTAssertGreaterThanOrEqual(found.count, atLeast, "found only \(found) of \(words) in: \(text)", file: file, line: line)
    }

    func assertClean(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(text, text.trimmingCharacters(in: .whitespacesAndNewlines), file: file, line: line)
        XCTAssertFalse(text.contains("  "), "double space in: \(text)", file: file, line: line)
        XCTAssertFalse(text.hasSuffix("..."), file: file, line: line)
    }

    static let english = ["hello", "quick", "test", "dictation", "punctuation", "schedule", "meeting", "tuesday"]
    static let french = ["bonjour", "moteur", "est-ce que", "fonctionne", "correctement", "verrons", "demain", "matin"]
    static let arabic = ["مرحبا", "اختبار", "سريع", "تعمل", "علامات", "الترقيم", "صحيح"]

    // MARK: fixed language

    func testEnglishFixed() async throws {
        let r = try await engine.transcribe(samples: samples("en"), language: .fixed(.english))
        XCTAssertEqual(r.language, .english)
        assertContains(r.text, Self.english, atLeast: 6)
        assertClean(r.text)
        XCTAssertEqual(r.audioDuration, 9.93, accuracy: 0.1)
        XCTAssertLessThan(r.finalizeDuration, 2)
    }

    func testFrenchFixed() async throws {
        let r = try await engine.transcribe(samples: samples("fr"), language: .fixed(.french))
        XCTAssertEqual(r.language, .french)
        assertContains(r.text, Self.french, atLeast: 5)
        assertClean(r.text)
    }

    func testArabicFixed() async throws {
        let r = try await engine.transcribe(samples: samples("ar"), language: .fixed(.arabic))
        XCTAssertEqual(r.language, .arabic)
        assertContains(r.text, Self.arabic, atLeast: 4)
        assertClean(r.text)
    }

    // MARK: auto language

    func testAutoPicksTheLanguageWhateverWasUsedBefore() async throws {
        let cases: [(String, DictationLanguage, [String], Int)] = [
            ("en", .english, Self.english, 6), ("fr", .french, Self.french, 5), ("ar", .arabic, Self.arabic, 4),
        ]
        for (name, language, words, atLeast) in cases {
            let audio = try samples(name)
            for previous in [DictationLanguage?.none] + DictationLanguage.allCases.map(Optional.some) {
                engine.initialAutoLanguage = previous
                let r = try await engine.transcribe(samples: audio, language: .auto)
                XCTAssertEqual(r.language, language, "\(name) after \(previous?.rawValue ?? "nothing")")
                assertContains(r.text, words, atLeast: atLeast)
                assertClean(r.text)
                // the language of a dictation is where the next one starts
                XCTAssertEqual(engine.initialAutoLanguage, language)
            }
        }
    }

    /// Under the first detection tier (1.5 s of speech): only the check at the end can choose the language.
    func testAutoShortUtteranceInAnotherLanguage() async throws {
        let cases: [(String, DictationLanguage, DictationLanguage, [String])] = [
            ("en", .english, .arabic, ["hello"]),
            ("fr", .french, .english, ["bonjour"]),
            ("ar", .arabic, .french, ["مرحبا"]),
        ]
        for (name, language, previous, words) in cases {
            engine.initialAutoLanguage = previous
            let r = try await engine.transcribe(samples: samples(name, seconds: 1.4), language: .auto)
            XCTAssertEqual(r.language, language, "short \(name) after \(previous.rawValue): \(r.text)")
            assertContains(r.text, words, atLeast: 1)
            assertClean(r.text)
        }
    }

    func testAutoRespectsCandidates() async throws {
        engine.initialAutoLanguage = .arabic   // not a candidate: ignored
        let r = try await engine.transcribe(samples: samples("fr"), language: .auto,
                                            autoCandidates: [.english, .french], onUpdate: nil)
        XCTAssertEqual(r.language, .french)
        let only = try await engine.transcribe(samples: samples("en"), language: .auto,
                                               autoCandidates: [.english], onUpdate: nil)
        XCTAssertEqual(only.language, .english)
    }

    func testLiveUpdatesGrowTowardsTheFinalText() async throws {
        engine.initialAutoLanguage = .french
        var updates: [TranscriptUpdate] = []
        let r = try await engine.transcribe(samples: samples("en"), language: .auto,
                                            autoCandidates: DictationLanguage.allCases) { updates.append($0) }
        await MainActor.run {}   // updates are delivered on the main thread: let the last ones land
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(updates.isEmpty)
        XCTAssertEqual(updates.last?.language, .english)
        XCTAssertTrue(updates.contains { !$0.committed.isEmpty }, "nothing was committed while streaming")
        for u in updates {
            XCTAssertEqual(u.committed, u.committed.trimmingCharacters(in: .whitespacesAndNewlines))
            XCTAssertEqual(u.partial, u.partial.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        assertContains(r.text, Self.english, atLeast: 6)
    }

    // MARK: nothing said

    func testSilenceAndEmptyInput() async throws {
        for selection in [LanguageSelection.fixed(.english), .auto] {
            let empty = try await engine.transcribe(samples: [], language: selection)
            XCTAssertEqual(empty.text, "")
            XCTAssertEqual(empty.audioDuration, 0)
            let silence = try await engine.transcribe(samples: [Float](repeating: 0, count: 16_000 * 3), language: selection)
            XCTAssertEqual(silence.text, "")
            XCTAssertEqual(silence.audioDuration, 3, accuracy: 0.01)
            let tiny = try await engine.transcribe(samples: [Float](repeating: 0, count: 37), language: selection)
            XCTAssertEqual(tiny.text, "")
        }
        var noise = [Float](repeating: 0, count: 16_000 * 2)
        var seed: UInt32 = 12345
        for i in noise.indices {
            seed = seed &* 1664525 &+ 1013904223
            noise[i] = (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.01
        }
        let r = try await engine.transcribe(samples: noise, language: .auto)
        XCTAssertEqual(r.text, "")
    }

    // MARK: models and state

    func testMissingModelsAreReported() async {
        let nowhere = DictationEngine(modelsDirectory: URL(fileURLWithPath: "/nonexistent/models"))
        do {
            try await nowhere.preload([.english])
            XCTFail("preload should throw")
        } catch DictationError.modelMissing(let path) {
            XCTAssertTrue(path.contains("en-ru-uk.tzf"), path)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testBrokenModelIsReported() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-broken-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("not a model".utf8).write(to: dir.appendingPathComponent("en-ru-uk.tzf"))
        try FileManager.default.copyItem(at: Self.models.appendingPathComponent("silero_vad.onnx"),
                                         to: dir.appendingPathComponent("silero_vad.onnx"))
        do {
            try await DictationEngine(modelsDirectory: dir).preload([.english])
            XCTFail("preload should throw")
        } catch DictationError.modelLoadFailed(let reason) {
            XCTAssertFalse(reason.isEmpty)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testPreloadAndIdleState() async throws {
        try await engine.preload(DictationLanguage.allCases)
        try await engine.preload([.english])
        XCTAssertFalse(engine.isRunning)
        let r = await engine.stop()   // not running: empty, no crash
        XCTAssertEqual(r.text, "")
        await engine.cancel()
        XCTAssertFalse(engine.isRunning)
    }

    func testInputDevicesListing() {
        let devices = DictationEngine.inputDevices()
        XCTAssertEqual(Set(devices.map(\.id)).count, devices.count)
        XCTAssertLessThanOrEqual(devices.filter(\.isDefault).count, 1)
        for d in devices { XCTAssertFalse(d.name.isEmpty) }
    }
}
