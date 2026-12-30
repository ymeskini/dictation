import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

/// Microphone → 16 kHz mono Float32 blocks. `start` / `stop` are called from one thread at a time;
/// callbacks arrive on audio / private threads.
final class MicrophoneCapture {
    static let targetRate: Double = 16_000

    private let requestedUID: String?
    private let onSamples: ([Float]) -> Void
    /// Raw 0...1 levels, one per ~33 ms slice of input.
    private let onLevels: ([Float]) -> Void
    private let onFailure: (Error) -> Void

    private let queue = DispatchQueue(label: "dictation.capture", qos: .userInitiated)
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var converter: AVAudioConverter?
    private var monoFormat: AVAudioFormat?
    private var outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: targetRate, channels: 1, interleaved: false)!
    private var stopped = true
    private var epoch = 0
    private var gotAudio = false
    private var restarts = 0

    init(deviceUID: String?,
         onSamples: @escaping ([Float]) -> Void,
         onLevels: @escaping ([Float]) -> Void,
         onFailure: @escaping (Error) -> Void) {
        self.requestedUID = deviceUID
        self.onSamples = onSamples
        self.onLevels = onLevels
        self.onFailure = onFailure
    }

    deinit { teardown() }

    /// Starts the device. Throws `DictationError.microphoneUnavailable`.
    func start() throws {
        try queue.sync {
            stopped = false
            try startEngine()
            scheduleWatchdog()
        }
    }

    /// Stops and releases the device (the system's microphone indicator goes away).
    func stop() {
        queue.sync {
            stopped = true
            teardown()
        }
    }

    private func teardown() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            engine.reset()
        }
        engine = nil
        converter = nil
        lock.lock(); epoch += 1; lock.unlock()
    }

    private func startEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode

        // The requested device if it is still there, else the system default.
        if let uid = requestedUID, let deviceID = AudioDevices.deviceID(forUID: uid),
           deviceID != AudioDevices.defaultInputDeviceID(), let unit = input.audioUnit {
            var id = deviceID
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                              &id, UInt32(MemoryLayout<AudioDeviceID>.size))
            if status != noErr {
                throw DictationError.microphoneUnavailable("could not select the input device (error \(status))")
            }
        } else if AudioDevices.defaultInputDeviceID() == nil {
            throw DictationError.microphoneUnavailable("no input device")
        }

        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw DictationError.microphoneUnavailable("the input device has no usable format")
        }
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: mono, to: outFormat) else {
            throw DictationError.microphoneUnavailable("cannot convert from \(format.sampleRate) Hz")
        }
        monoFormat = mono
        converter = conv

        lock.lock(); epoch += 1; let myEpoch = epoch; lock.unlock()
        let frames = AVAudioFrameCount(max(256, format.sampleRate * 0.03))
        input.installTap(onBus: 0, bufferSize: frames, format: nil) { [weak self] buffer, _ in
            self?.process(buffer, epoch: myEpoch)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw DictationError.microphoneUnavailable(error.localizedDescription)
        }
        self.engine = engine
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.queue.async { self?.configurationChanged() }
        }
    }

    /// The device or its format changed (unplugged, new default, sample rate): start again on what is there now.
    private func configurationChanged() {
        guard !stopped else { return }
        teardown()
        restarts += 1
        do {
            guard restarts <= 8 else { throw DictationError.microphoneUnavailable("the input device keeps changing") }
            try startEngine()
        } catch {
            stopped = true
            teardown()
            onFailure(error)
        }
    }

    private func scheduleWatchdog() {
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, !self.stopped else { return }
            self.lock.lock(); let ok = self.gotAudio; self.lock.unlock()
            if !ok {
                self.stopped = true
                self.teardown()
                self.onFailure(DictationError.microphoneUnavailable("the input device delivers no audio"))
            }
        }
    }

    private func process(_ buffer: AVAudioPCMBuffer, epoch myEpoch: Int) {
        lock.lock()
        let current = epoch == myEpoch
        if current { gotAudio = true }
        let converter = self.converter, monoFormat = self.monoFormat
        lock.unlock()
        guard current, let converter, let monoFormat, let channels = buffer.floatChannelData else { return }
        let n = Int(buffer.frameLength)
        guard n > 0, buffer.format.sampleRate == monoFormat.sampleRate,
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(n)),
              let dst = mono.floatChannelData?[0] else { return }
        mono.frameLength = AVAudioFrameCount(n)

        // Mono: the average of the first two channels (a multi-channel interface's others are usually unused).
        let used = min(2, Int(buffer.format.channelCount))
        if used == 1 {
            dst.update(from: channels[0], count: n)
        } else {
            let a = channels[0], b = channels[1]
            for i in 0..<n { dst[i] = (a[i] + b[i]) * 0.5 }
        }

        // Levels: RMS per ~33 ms, in dB, -55 dB...-10 dB mapped to 0...1.
        let slice = max(1, Int(monoFormat.sampleRate / 30))
        var levels: [Float] = []
        var i = 0
        while i < n {
            let j = min(n, i + slice)
            if j - i < slice / 2, !levels.isEmpty { break }
            var sum: Float = 0
            for k in i..<j { sum += dst[k] * dst[k] }
            let rms = (sum / Float(j - i)).squareRoot()
            let db = 20 * log10(max(rms, 1e-7))
            levels.append(min(1, max(0, (db + 55) / 45)))
            i = j
        }
        if !levels.isEmpty { onLevels(levels) }

        let capacity = AVAudioFrameCount(Double(n) * Self.targetRate / monoFormat.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        var given = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            if given {
                outStatus.pointee = .noDataNow
                return nil
            }
            given = true
            outStatus.pointee = .haveData
            return mono
        }
        guard status != .error, out.frameLength > 0, let data = out.floatChannelData?[0] else { return }
        onSamples(Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength))))
    }
}

/// Decoding audio files to what the engine takes.
public enum AudioFileReader {
    /// The whole file as 16 kHz mono Float32 samples in [-1, 1] (WAV, AIFF, M4A, anything Core Audio reads).
    public static func loadSamples(from url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let total = AVAudioFrameCount(file.length)
        guard total > 0 else { return [] }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total) else {
            throw CocoaError(.fileReadUnknown)
        }
        try file.read(into: buffer)
        let n = Int(buffer.frameLength)
        guard n > 0, let channels = buffer.floatChannelData else { return [] }
        let count = Int(format.channelCount)
        var mono = [Float](repeating: 0, count: n)
        for c in 0..<count {
            let src = channels[c]
            for i in 0..<n { mono[i] += src[i] }
        }
        if count > 1 {
            let scale = 1 / Float(count)
            for i in 0..<n { mono[i] *= scale }
        }
        if format.sampleRate == MicrophoneCapture.targetRate { return mono }

        guard let inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false),
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: MicrophoneCapture.targetRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat),
              let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(n)),
              let output = AVAudioPCMBuffer(pcmFormat: outFormat,
                                            frameCapacity: AVAudioFrameCount(Double(n) * MicrophoneCapture.targetRate / format.sampleRate) + 4096) else {
            throw CocoaError(.fileReadUnknown)
        }
        input.frameLength = AVAudioFrameCount(n)
        mono.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: n) }
        var given = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if given {
                outStatus.pointee = .endOfStream
                return nil
            }
            given = true
            outStatus.pointee = .haveData
            return input
        }
        if status == .error { throw error ?? CocoaError(.fileReadUnknown) }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}
