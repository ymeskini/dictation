import Foundation

/// Turns the ~30 Hz microphone level into a continuous signal the waveform can sample
/// at any frame rate: each new level is approached exponentially (fast up, slower down).
/// Not observable on purpose — the waveform reads it per frame, so level changes
/// never invalidate SwiftUI views.
final class LevelMeter {
    private var origin: Double = 0
    private var target: Double = 0
    private var setAt: TimeInterval = 0

    func push(_ level: Float, at now: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        origin = value(at: now)
        // The engine's level is already on a decibel scale (-55 dB...-10 dB), where room
        // noise still reads ~0.1; push that toward zero so the bars rest in silence.
        target = pow(Double(min(max(level, 0), 1)), 1.5)
        setAt = now
    }

    func reset() {
        origin = 0
        target = 0
    }

    func value(at now: TimeInterval) -> Double {
        let timeConstant = target > origin ? 0.045 : 0.16
        let elapsed = max(0, now - setAt)
        return target + (origin - target) * exp(-elapsed / timeConstant)
    }
}
