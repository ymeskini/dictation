import CTinyASR
import Foundation

/// Loaded engine models. Not thread-safe: every call is made on the engine's recognition queue.
final class ModelStore {
    let directory: URL
    private var models: [DictationLanguage: OpaquePointer] = [:]
    private var lid: OpaquePointer?
    private var warmed: Set<DictationLanguage> = []

    static let vadFileName = "silero_vad.onnx"
    static let lidFileName = "tinylid.bin"
    static let paraFileName = "tinypar.tpar"

    /// Threads for the bigger steps of a pass: the performance cores, at most 4 (more is no faster).
    static let threadCount: UInt32 = {
        var n: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &n, &size, nil, 0) != 0 || n <= 0 {
            n = Int32(ProcessInfo.processInfo.activeProcessorCount)
        }
        return UInt32(max(1, min(4, n)))
    }()

    init(directory: URL) {
        self.directory = directory
    }

    deinit {
        for (_, m) in models { tinyasr_free(m) }
        if let lid { tinylid_free(lid) }
    }

    private func path(_ name: String) throws -> String {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw DictationError.modelMissing(url.path)
        }
        return url.path
    }

    var isLanguageIDLoaded: Bool { lid != nil }

    func isLoaded(_ language: DictationLanguage) -> Bool { models[language] != nil }

    /// The recognizer of a language, loaded on first use and kept.
    func model(for language: DictationLanguage) throws -> OpaquePointer {
        if let m = models[language] { return m }
        let asr = try path(language.modelFileName)
        let vad = try path(Self.vadFileName)
        var err = [CChar](repeating: 0, count: 512)
        guard let m = tinyasr_load_file(asr, vad, &err, err.count) else {
            throw DictationError.modelLoadFailed("\(language.modelFileName): \(String(cString: err))")
        }
        // Paragraph model: optional, a missing or broken file only disables paragraph breaks.
        let para = directory.appendingPathComponent(Self.paraFileName).path
        if FileManager.default.fileExists(atPath: para) {
            _ = tinyasr_set_para_file(m, para, &err, err.count)
        }
        tinyasr_set_threads(m, Self.threadCount)
        models[language] = m
        return m
    }

    /// The language identifier with its VAD, loaded once.
    func languageID() throws -> OpaquePointer {
        if let lid { return lid }
        let lidPath = try path(Self.lidFileName)
        let vadPath = try path(Self.vadFileName)
        guard let lidData = FileManager.default.contents(atPath: lidPath),
              let vadData = FileManager.default.contents(atPath: vadPath) else {
            throw DictationError.modelLoadFailed("could not read \(Self.lidFileName) / \(Self.vadFileName)")
        }
        let model = lidData.withUnsafeBytes { raw in
            tinylid_load(raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
        }
        guard let model else {
            throw DictationError.modelLoadFailed("\(Self.lidFileName) is not a valid tinylid model")
        }
        let status = vadData.withUnsafeBytes { raw in
            tinylid_set_vad(model, raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
        }
        guard status == 0 else {
            tinylid_free(model)
            throw DictationError.modelLoadFailed("\(Self.vadFileName) is not a Silero VAD")
        }
        tinylid_set_threads(model, min(2, Self.threadCount))
        lid = model
        return model
    }

    /// Runs a little silence through a new session so the first real one does not pay for cold pages.
    func warmUp(_ language: DictationLanguage) throws {
        guard !warmed.contains(language) else { return }
        let m = try model(for: language)
        var err = [CChar](repeating: 0, count: 512)
        guard let s = tinyasr_session_new(m, language.rawValue, nil, 0, 0, &err, err.count) else {
            throw DictationError.modelLoadFailed("\(language.modelFileName): \(String(cString: err))")
        }
        let silence = [Float](repeating: 0, count: 16_000)
        _ = tinyasr_session_push(s, silence, silence.count)
        _ = tinyasr_session_finish(s)
        tinyasr_session_free(s)
        warmed.insert(language)
    }

    // MARK: Language identification

    /// Seconds of speech in the audio, as the VAD hears it.
    func speechSeconds(in audio: UnsafeBufferPointer<Float>, scratch: inout [Float]) throws -> Double {
        guard audio.count > 0 else { return 0 }
        let lid = try languageID()
        if scratch.count < audio.count { scratch = [Float](repeating: 0, count: audio.count + 16_000 * 4) }
        let n = scratch.withUnsafeMutableBufferPointer { out in
            tinylid_speech(lid, audio.baseAddress, audio.count, out.baseAddress)
        }
        return n > 0 ? Double(n) / 16_000 : 0
    }

    /// Which of `candidates` is spoken, with its probability among them. nil: no speech.
    func detectLanguage(in audio: UnsafeBufferPointer<Float>,
                        candidates: [DictationLanguage]) throws -> (DictationLanguage, Float)? {
        guard audio.count > 0, !candidates.isEmpty else { return nil }
        let lid = try languageID()
        let list = candidates.map(\.rawValue).joined(separator: ",")
        var out = [CChar](repeating: 0, count: 64)
        var p: Float = 0
        guard tinylid_detect(lid, audio.baseAddress, audio.count, list, &out, out.count, &p) == 1 else { return nil }
        let code = String(cString: out).lowercased()
        let base = code.split(separator: "-").first.map(String.init) ?? code
        guard let language = DictationLanguage(rawValue: base), candidates.contains(language) else { return nil }
        return (language, p)
    }
}
