import AVFoundation

/// Short, quiet synthesized cues. Players are created and primed up front so the first play is not late.
public final class SoundFeedback {
    public var isEnabled = true
    /// Playback volume, 0…1. Kept low so the cue is barely picked up by the microphone.
    public var volume: Float = 0.3

    private var players: [FeedbackSound: AVAudioPlayer] = [:]

    public init() {
        for sound in [FeedbackSound.start, .stop, .cancel, .error] {
            guard let player = try? AVAudioPlayer(data: ToneSynth.wav(for: sound), fileTypeHint: AVFileType.wav.rawValue)
            else { continue }
            player.prepareToPlay()
            players[sound] = player
        }
    }

    public func play(_ sound: FeedbackSound) {
        guard isEnabled, let player = players[sound] else { return }
        if player.isPlaying { player.stop() }
        player.currentTime = 0
        player.volume = max(0, min(1, volume))
        player.play()
        // Finishing releases the player's buffers; prime it again for the next cue.
        DispatchQueue.main.asyncAfter(deadline: .now() + player.duration + 0.2) { [weak player] in
            guard let player, !player.isPlaying else { return }
            player.prepareToPlay()
        }
    }
}

/// Generates the cues as 16-bit mono WAV data.
enum ToneSynth {
    struct Note {
        var frequency: Double
        var duration: Double
    }

    static let sampleRate = 44_100.0
    /// Peak of the generated samples, 0…1.
    static let amplitude = 0.35

    static func notes(for sound: FeedbackSound) -> [Note] {
        switch sound {
        case .start: return [Note(frequency: 659.25, duration: 0.045), Note(frequency: 987.77, duration: 0.07)] // rising
        case .stop: return [Note(frequency: 987.77, duration: 0.045), Note(frequency: 659.25, duration: 0.07)] // falling
        case .cancel: return [Note(frequency: 392.0, duration: 0.09)]
        case .error: return [Note(frequency: 246.94, duration: 0.07), Note(frequency: 246.94, duration: 0.09)]
        }
    }

    static func samples(for notes: [Note]) -> [Int16] {
        var samples: [Int16] = []
        for note in notes {
            let count = Int(note.duration * sampleRate)
            let attack = max(1, Int(0.004 * sampleRate))
            for index in 0..<count {
                let t = Double(index) / sampleRate
                // Soft attack, exponential decay to silence: no clicks.
                let rise = min(1, Double(index) / Double(attack))
                let decay = exp(-4.5 * Double(index) / Double(count))
                let tail = min(1, Double(count - index) / Double(attack))
                let wave = sin(2 * .pi * note.frequency * t) + 0.15 * sin(4 * .pi * note.frequency * t)
                let value = wave / 1.15 * rise * decay * tail * amplitude
                samples.append(Int16(max(-1, min(1, value)) * Double(Int16.max)))
            }
        }
        return samples
    }

    static func wav(for sound: FeedbackSound) -> Data {
        wav(samples: samples(for: notes(for: sound)))
    }

    static func wav(samples: [Int16]) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let dataSize = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36) + dataSize)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16)) // fmt chunk size
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(UInt32(sampleRate))
        append(UInt32(sampleRate) * 2) // byte rate
        append(UInt16(2)) // block align
        append(UInt16(16)) // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append(dataSize)
        for sample in samples { append(sample) }
        return data
    }
}
