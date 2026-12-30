import CTinyASR
import Foundation

/// One dictation: all its audio, the engine session, and (in auto mode) the choice of language.
/// Not thread-safe: every call is made on the engine's recognition queue.
final class RecognitionPipeline {
    static let sampleRate = 16_000

    /// Auto mode: seconds of speech at which the language is (re)checked. After the last one it is settled.
    static let detectionTiers: [Double] = [1.5, 3.0, 6.0]
    /// Probability among the candidates from which a detection is trusted while recording.
    static let liveConfidence: Float = 0.6
    /// At the end of a short dictation there is no later check: the likeliest candidate is taken from here.
    static let finalConfidence: Float = 0.4
    /// Auto mode gives up looking for speech after this much audio.
    static let detectionWindow = 45 * sampleRate

    private let store: ModelStore
    private let selection: LanguageSelection
    private let candidates: [DictationLanguage]
    private let keepsLineBreaks: Bool

    private var audio: [Float] = []
    private var session: OpaquePointer?
    private var assembler: TranscriptAssembler
    private(set) var language: DictationLanguage
    /// Auto mode: a detection was trusted at least once (fixed mode: always true).
    private(set) var languageKnown: Bool
    private var languageSettled: Bool
    private var nextTier = 0
    private var lastCheckCount = 0
    private var scratch: [Float] = []
    private var finished = false
    /// How many times the session was restarted in another language (for tests and diagnostics).
    private(set) var languageSwitches = 0

    init(store: ModelStore,
         selection: LanguageSelection,
         candidates: [DictationLanguage],
         initialLanguage: DictationLanguage?,
         keepsLineBreaks: Bool) {
        self.store = store
        self.selection = selection
        self.keepsLineBreaks = keepsLineBreaks
        self.assembler = TranscriptAssembler(keepsLineBreaks: keepsLineBreaks)
        var unique: [DictationLanguage] = []
        for c in candidates where !unique.contains(c) { unique.append(c) }
        if unique.isEmpty { unique = DictationLanguage.allCases }
        self.candidates = unique
        switch selection {
        case .fixed(let l):
            language = l
            languageKnown = true
            languageSettled = true
        case .auto:
            language = initialLanguage.flatMap { unique.contains($0) ? $0 : nil } ?? unique[0]
            languageKnown = unique.count == 1
            languageSettled = unique.count == 1
        }
    }

    deinit {
        if let session { tinyasr_session_free(session) }
    }

    var audioDuration: TimeInterval { Double(audio.count) / Double(Self.sampleRate) }

    var update: TranscriptUpdate {
        TranscriptUpdate(committed: assembler.committedText,
                         partial: assembler.partialText,
                         language: languageKnown ? language : nil)
    }

    /// Loads what the dictation needs and opens the session. Audio fed before this is not lost.
    func prepare() throws {
        guard session == nil else { return }
        if !languageSettled { _ = try store.languageID() }
        try openSession(language)
    }

    private func openSession(_ language: DictationLanguage) throws {
        let model = try store.model(for: language)
        var err = [CChar](repeating: 0, count: 512)
        guard let s = tinyasr_session_new(model, language.rawValue, nil, 0, 0, &err, err.count) else {
            throw DictationError.modelLoadFailed("\(language.modelFileName): \(String(cString: err))")
        }
        if let old = session { tinyasr_session_free(old) }
        session = s
        self.language = language
        assembler = TranscriptAssembler(keepsLineBreaks: keepsLineBreaks)
    }

    /// Appends audio (16 kHz mono) and recognizes it.
    func feed(_ samples: [Float]) {
        guard !finished, !samples.isEmpty else { return }
        audio.append(contentsOf: samples)
        push(samples)
        if !languageSettled { checkLanguage(final: false) }
    }

    /// End of audio: the final text.
    func finish() -> String {
        guard !finished else { return assembler.finalText }
        if !languageSettled { checkLanguage(final: true) }
        finished = true
        guard let session else { return "" }
        if let json = tinyasr_session_finish(session) {
            assembler.apply(json: String(cString: json))
        }
        return assembler.finalText
    }

    private func push(_ samples: [Float]) {
        guard let session else { return }
        samples.withUnsafeBufferPointer { buf in
            if let json = tinyasr_session_push(session, buf.baseAddress, buf.count) {
                // valid only until the next call: copied here
                assembler.apply(json: String(cString: json))
            }
        }
    }

    // MARK: Auto language

    private func checkLanguage(final: Bool) {
        let window = min(audio.count, Self.detectionWindow)
        if !final {
            // the VAD pass is cheap, but not worth running on every block
            guard audio.count - lastCheckCount >= Self.sampleRate * 2 / 5 else { return }
            lastCheckCount = audio.count
        }
        do {
            let speech = try audio.withUnsafeBufferPointer { buf in
                try store.speechSeconds(in: UnsafeBufferPointer(rebasing: buf[0..<window]), scratch: &scratch)
            }
            let tiers = Self.detectionTiers
            let due = nextTier < tiers.count && speech >= tiers[nextTier]
            // at the end, a dictation too short for the first check (or checked without a trusted answer) gets one
            // on whatever speech there is
            guard due || (final && !languageKnown && speech > 0) else {
                if final || audio.count >= Self.detectionWindow { languageSettled = true }
                return
            }
            while nextTier < tiers.count, speech >= tiers[nextTier] { nextTier += 1 }
            let detected = try audio.withUnsafeBufferPointer { buf in
                try store.detectLanguage(in: UnsafeBufferPointer(rebasing: buf[0..<window]), candidates: candidates)
            }
            let lastChance = final || nextTier >= tiers.count || audio.count >= Self.detectionWindow
            if let (lang, p) = detected {
                let threshold = (lastChance && !languageKnown) ? Self.finalConfidence : Self.liveConfidence
                if p >= threshold {
                    languageKnown = true
                    if lang != language { try switchLanguage(to: lang) }
                }
            }
            if lastChance {
                languageSettled = true
                languageKnown = true
            }
        } catch {
            // language ID unavailable: stay with the language the session runs in
            languageSettled = true
            languageKnown = true
        }
    }

    /// A new session on the model of `lang`, fed everything recorded so far.
    private func switchLanguage(to lang: DictationLanguage) throws {
        try openSession(lang)
        languageSwitches += 1
        let block = Self.sampleRate / 2
        var i = 0
        while i < audio.count {
            let j = min(audio.count, i + block)
            push(Array(audio[i..<j]))
            i = j
        }
    }
}
