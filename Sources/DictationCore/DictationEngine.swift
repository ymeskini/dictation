import AVFoundation
import Foundation

// PUBLIC CONTRACT of DictationCore. The app target is written against these
// signatures: bodies may change freely, signatures may only be added to.

/// Languages the app ships models for.
public enum DictationLanguage: String, CaseIterable, Codable, Sendable {
    case english = "en"
    case french = "fr"
    case arabic = "ar"

    /// File name of the recognizer model inside the models directory.
    public var modelFileName: String {
        switch self {
        case .english: return "en-ru-uk.tzf"
        case .french: return "fr-de.tzf"
        case .arabic: return "ar.tzf"
        }
    }

    public var displayName: String {
        switch self {
        case .english: return "English"
        case .french: return "Français"
        case .arabic: return "العربية"
        }
    }

    public var isRightToLeft: Bool { self == .arabic }
}

/// What the user picked: one fixed language, or detect it from the first seconds of speech.
public enum LanguageSelection: Codable, Sendable, Equatable {
    case auto
    case fixed(DictationLanguage)
}

/// Live state of the running dictation, delivered on the main thread.
public struct TranscriptUpdate: Sendable, Equatable {
    /// Text that will no longer change.
    public var committed: String
    /// Tentative text after `committed`; replaced by every update.
    public var partial: String
    /// nil while the language is still being detected (auto mode).
    public var language: DictationLanguage?

    public init(committed: String = "", partial: String = "", language: DictationLanguage? = nil) {
        self.committed = committed
        self.partial = partial
        self.language = language
    }
}

/// Outcome of one dictation, returned by `stop()`.
public struct DictationResult: Sendable, Equatable {
    /// Final text, ready to insert. Empty when nothing was said.
    public var text: String
    public var language: DictationLanguage?
    /// Seconds of audio recorded.
    public var audioDuration: TimeInterval
    /// Seconds spent in the final pass after `stop()` was called.
    public var finalizeDuration: TimeInterval

    public init(text: String, language: DictationLanguage?, audioDuration: TimeInterval, finalizeDuration: TimeInterval) {
        self.text = text
        self.language = language
        self.audioDuration = audioDuration
        self.finalizeDuration = finalizeDuration
    }
}

public struct AudioInputDevice: Sendable, Equatable, Identifiable, Hashable {
    /// Core Audio device UID; stable across launches.
    public var id: String
    public var name: String
    public var isDefault: Bool

    public init(id: String, name: String, isDefault: Bool) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
    }
}

public enum DictationError: Error, LocalizedError {
    case modelMissing(String)
    case modelLoadFailed(String)
    case microphoneUnavailable(String)
    case alreadyRunning
    case notRunning

    public var errorDescription: String? {
        switch self {
        case .modelMissing(let s): return "Model file missing: \(s)"
        case .modelLoadFailed(let s): return "Could not load the speech model: \(s)"
        case .microphoneUnavailable(let s): return "Microphone unavailable: \(s)"
        case .alreadyRunning: return "Dictation is already running."
        case .notRunning: return "Dictation is not running."
        }
    }
}

/// Microphone in, text out. One instance for the lifetime of the app.
/// All methods are called from the main thread; all callbacks are delivered on the main thread.
/// Recognition itself runs on a private high-QoS queue.
public final class DictationEngine: @unchecked Sendable {
    /// Called with the live transcript while recording (at most ~15 times per second).
    public var onUpdate: ((TranscriptUpdate) -> Void)?
    /// Microphone level 0...1 (smoothed), ~30 times per second while recording.
    public var onLevel: ((Float) -> Void)?
    /// The recording stopped on its own (device unplugged, engine error). The dictation is over when this is
    /// called: `isRunning` is false and its audio is discarded.
    public var onFailure: ((Error) -> Void)?

    /// true from a successful `start` until `stop` / `cancel` (or a failure).
    public var isRunning: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running
    }

    /// Line and paragraph breaks from the engine's paragraph model in long dictations (false: one block of text).
    public var insertsParagraphBreaks: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return paragraphBreaks }
        set { stateLock.lock(); paragraphBreaks = newValue; stateLock.unlock() }
    }

    /// `stop()` keeps recording this long before it closes the microphone, so a word still being said when the
    /// key is released is not cut.
    public var trailingCaptureDuration: TimeInterval {
        get { stateLock.lock(); defer { stateLock.unlock() }; return trailingCapture }
        set { stateLock.lock(); trailingCapture = max(0, min(1, newValue)); stateLock.unlock() }
    }

    /// Auto mode: the language a dictation starts in before detection has heard enough speech. It is the language
    /// of the last dictation (kept in UserDefaults); nil: the first candidate.
    public var initialAutoLanguage: DictationLanguage? {
        get { defaults.string(forKey: Self.lastLanguageKey).flatMap(DictationLanguage.init(rawValue:)) }
        set {
            if let newValue { defaults.set(newValue.rawValue, forKey: Self.lastLanguageKey) }
            else { defaults.removeObject(forKey: Self.lastLanguageKey) }
        }
    }

    /// Where the models are read from.
    public let modelsDirectory: URL

    static let lastLanguageKey = "DictationCore.lastLanguage"
    private let defaults = UserDefaults.standard

    private let store: ModelStore
    /// Every engine call (models, sessions, language ID) is made here.
    private let asrQueue = DispatchQueue(label: "dictation.recognition", qos: .userInteractive)
    /// start / stop / cancel run one after another here.
    private let controlQueue = DispatchQueue(label: "dictation.control", qos: .userInitiated)

    private let stateLock = NSLock()
    private var running = false
    private var paragraphBreaks = true
    private var trailingCapture: TimeInterval = 0.15
    private var generation = 0

    /// One dictation in progress (touched on controlQueue).
    private final class Live {
        let pipeline: RecognitionPipeline
        /// nil once the dictation is over (the capture's callbacks hold this object).
        var capture: MicrophoneCapture?
        let generation: Int
        /// Set and read on asrQueue: false once the dictation is over, so late audio is dropped.
        var active = true
        init(pipeline: RecognitionPipeline, generation: Int) {
            self.pipeline = pipeline
            self.generation = generation
        }
    }
    private var live: Live?

    // update throttle (asrQueue)
    private static let updateInterval: TimeInterval = 1.0 / 15
    private var lastUpdateSent: TranscriptUpdate?
    private var lastUpdateTime: DispatchTime = .init(uptimeNanoseconds: 0)
    private var updateScheduled = false

    // level meter
    private let levelLock = NSLock()
    private var levelQueue: [Float] = []
    private var levelTimer: DispatchSourceTimer?
    private var levelTarget: Float = 0
    private var levelShown: Float = 0

    /// `modelsDirectory` holds en-ru-uk.tzf, fr-de.tzf, ar.tzf, silero_vad.onnx, tinylid.bin, tinypar.tpar (uncompressed).
    public init(modelsDirectory: URL) {
        self.modelsDirectory = modelsDirectory
        self.store = ModelStore(directory: modelsDirectory)
    }

    /// Loads models ahead of time so the first dictation starts instantly. Safe to call repeatedly.
    /// Also loads the language identifier and runs each model once.
    public func preload(_ languages: [DictationLanguage]) async throws {
        try await onRecognitionQueue {
            for language in languages {
                _ = try self.store.model(for: language)
                try self.store.warmUp(language)
            }
            // needed by auto mode only: a missing file is reported when auto mode is used
            _ = try? self.store.languageID()
        }
    }

    /// Starts capturing and recognizing. `inputDeviceUID` nil = system default input.
    /// `autoCandidates` limits auto-detection (default: all shipped languages).
    public func start(language: LanguageSelection,
                      inputDeviceUID: String? = nil,
                      autoCandidates: [DictationLanguage] = DictationLanguage.allCases) async throws {
        try await Self.requireMicrophoneAccess()
        try await onControlQueue {
            try self.startLocked(language: language, inputDeviceUID: inputDeviceUID, autoCandidates: autoCandidates)
        }
    }

    /// Stops capturing, runs the final pass and returns the full text.
    /// Not running: an empty result.
    public func stop() async -> DictationResult {
        let tail = trailingCaptureDuration
        if tail > 0, isRunning {
            try? await Task.sleep(nanoseconds: UInt64(tail * 1_000_000_000))
        }
        return await withCheckedContinuation { cont in
            controlQueue.async { cont.resume(returning: self.stopLocked()) }
        }
    }

    /// Stops capturing and throws the audio away.
    public func cancel() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            controlQueue.async {
                self.endLive(self.live)
                cont.resume()
            }
        }
    }

    /// Transcribes 16 kHz mono float samples offline (used by the CLI and tests).
    public func transcribe(samples: [Float], language: LanguageSelection) async throws -> DictationResult {
        try await transcribe(samples: samples, language: language, autoCandidates: DictationLanguage.allCases, onUpdate: nil)
    }

    /// As `transcribe(samples:language:)`, through the same streaming path as a live dictation (auto mode starts
    /// in `initialAutoLanguage` and switches when the language is detected). `onUpdate` gets the live transcript
    /// on the main thread, as `self.onUpdate` does while recording.
    public func transcribe(samples: [Float],
                           language: LanguageSelection,
                           autoCandidates: [DictationLanguage],
                           onUpdate: ((TranscriptUpdate) -> Void)?) async throws -> DictationResult {
        let initial = initialAutoLanguage
        let breaks = insertsParagraphBreaks
        let result: DictationResult = try await onRecognitionQueue {
            let pipeline = RecognitionPipeline(store: self.store, selection: language, candidates: autoCandidates,
                                               initialLanguage: initial, keepsLineBreaks: breaks)
            try pipeline.prepare()
            let block = RecognitionPipeline.sampleRate / 10
            var last: TranscriptUpdate?
            var i = 0
            while i < samples.count {
                let j = min(samples.count, i + block)
                pipeline.feed(Array(samples[i..<j]))
                i = j
                if let onUpdate {
                    let u = pipeline.update
                    if u != last {
                        last = u
                        DispatchQueue.main.async { onUpdate(u) }
                    }
                }
            }
            let t0 = DispatchTime.now()
            let text = pipeline.finish()
            let dt = Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1e9
            return DictationResult(text: text, language: text.isEmpty && !pipeline.languageKnown ? nil : pipeline.language,
                                   audioDuration: pipeline.audioDuration, finalizeDuration: dt)
        }
        if !result.text.isEmpty, let l = result.language { initialAutoLanguage = l }
        return result
    }

    /// Input devices currently connected.
    public static func inputDevices() -> [AudioInputDevice] {
        AudioDevices.inputDevices()
    }

    /// Whether the app may record: asks the user the first time.
    public static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    // MARK: - Internals

    private static func requireMicrophoneAccess() async throws {
        guard await requestMicrophoneAccess() else {
            throw DictationError.microphoneUnavailable("microphone access is not allowed (System Settings › Privacy & Security › Microphone)")
        }
    }

    private func onRecognitionQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            asrQueue.async { cont.resume(with: Result { try work() }) }
        }
    }

    private func onControlQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            controlQueue.async { cont.resume(with: Result { try work() }) }
        }
    }

    private func setRunning(_ value: Bool, generation gen: Int? = nil) {
        stateLock.lock()
        running = value
        if let gen { generation = gen }
        stateLock.unlock()
    }

    private var currentGeneration: Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return generation
    }

    // controlQueue
    private func startLocked(language: LanguageSelection, inputDeviceUID: String?, autoCandidates: [DictationLanguage]) throws {
        guard live == nil else { throw DictationError.alreadyRunning }
        let gen = currentGeneration + 1
        let pipeline = RecognitionPipeline(store: store, selection: language, candidates: autoCandidates,
                                           initialLanguage: initialAutoLanguage, keepsLineBreaks: insertsParagraphBreaks)
        let run = Live(pipeline: pipeline, generation: gen)
        let capture = MicrophoneCapture(
            deviceUID: inputDeviceUID,
            onSamples: { [weak self] samples in
                // serial queue: audio that arrives while the models load waits behind `prepare`
                self?.asrQueue.async {
                    guard let self, run.active else { return }
                    run.pipeline.feed(samples)
                    self.publish(run)
                }
            },
            onLevels: { [weak self] levels in
                guard let self else { return }
                self.levelLock.lock()
                self.levelQueue.append(contentsOf: levels)
                if self.levelQueue.count > 8 { self.levelQueue.removeFirst(self.levelQueue.count - 8) }
                self.levelLock.unlock()
            },
            onFailure: { [weak self] error in
                self?.controlQueue.async {
                    guard let self, let run = self.live, run.generation == gen else { return }
                    self.endLive(run)
                    DispatchQueue.main.async { self.onFailure?(error) }
                }
            })
        run.capture = capture

        // The microphone first: model loading (queued now, on the recognition queue) happens while it starts,
        // and the audio recorded meanwhile queues up behind it.
        var prepareError: Error?
        asrQueue.async {
            self.lastUpdateSent = nil
            do { try pipeline.prepare() } catch { prepareError = error }
        }
        do {
            try capture.start()
        } catch {
            asrQueue.sync { run.active = false }
            run.capture = nil
            throw error
        }
        asrQueue.sync {}
        if let prepareError {
            capture.stop()
            asrQueue.sync { run.active = false }
            run.capture = nil
            throw prepareError
        }
        live = run
        setRunning(true, generation: gen)
        startLevelTimer()
    }

    // controlQueue
    private func stopLocked() -> DictationResult {
        guard let run = live else {
            return DictationResult(text: "", language: nil, audioDuration: 0, finalizeDuration: 0)
        }
        let t0 = DispatchTime.now()
        run.capture?.stop()
        run.capture = nil
        live = nil
        setRunning(false, generation: run.generation + 1)
        stopLevelTimer()
        var text = ""
        var language: DictationLanguage?
        var duration: TimeInterval = 0
        asrQueue.sync {
            run.active = false
            text = run.pipeline.finish()
            duration = run.pipeline.audioDuration
            language = text.isEmpty && !run.pipeline.languageKnown ? nil : run.pipeline.language
        }
        if !text.isEmpty, let language { initialAutoLanguage = language }
        let dt = Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1e9
        return DictationResult(text: text, language: language, audioDuration: duration, finalizeDuration: dt)
    }

    // controlQueue
    private func endLive(_ run: Live?) {
        guard let run, live === run else { return }
        run.capture?.stop()
        run.capture = nil
        live = nil
        setRunning(false, generation: run.generation + 1)
        stopLevelTimer()
        asrQueue.sync { run.active = false }
    }

    // asrQueue: at most ~15 updates per second, the last one always delivered
    private func publish(_ run: Live) {
        let now = DispatchTime.now()
        let elapsed = Double(now.uptimeNanoseconds &- lastUpdateTime.uptimeNanoseconds) / 1e9
        if elapsed >= Self.updateInterval {
            send(run)
        } else if !updateScheduled {
            updateScheduled = true
            asrQueue.asyncAfter(deadline: now + (Self.updateInterval - elapsed)) {
                self.updateScheduled = false
                if run.active { self.send(run) }
            }
        }
    }

    private func send(_ run: Live) {
        let update = run.pipeline.update
        guard update != lastUpdateSent else { return }
        lastUpdateSent = update
        lastUpdateTime = .now()
        let gen = run.generation
        DispatchQueue.main.async {
            guard self.currentGeneration == gen else { return }
            self.onUpdate?(update)
        }
    }

    private func startLevelTimer() {
        DispatchQueue.main.async {
            self.levelTimer?.cancel()
            self.levelLock.lock(); self.levelQueue.removeAll(); self.levelLock.unlock()
            self.levelTarget = 0
            self.levelShown = 0
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + 1.0 / 30, repeating: 1.0 / 30, leeway: .milliseconds(4))
            timer.setEventHandler {
                self.levelLock.lock()
                // two waiting: the meter runs behind, catch up
                if self.levelQueue.count > 3 { self.levelQueue.removeFirst() }
                if !self.levelQueue.isEmpty { self.levelTarget = self.levelQueue.removeFirst() }
                self.levelLock.unlock()
                let k: Float = self.levelTarget > self.levelShown ? 0.65 : 0.3   // fast attack, slower release
                self.levelShown += (self.levelTarget - self.levelShown) * k
                self.onLevel?(self.levelShown)
            }
            self.levelTimer = timer
            timer.resume()
        }
    }

    private func stopLevelTimer() {
        DispatchQueue.main.async {
            guard self.levelTimer != nil, !self.isRunning else { return }
            self.levelTimer?.cancel()
            self.levelTimer = nil
            self.onLevel?(0)
        }
    }
}
