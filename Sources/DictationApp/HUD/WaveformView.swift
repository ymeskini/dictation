import SwiftUI

/// Level bars: dots that barely breathe in silence, lively bars at speech levels.
struct WaveformView: View {
    let meter: LevelMeter
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let barWidth: CGFloat = 2.5
    private static let gap: CGFloat = 2
    /// Taller in the middle, like a spoken syllable.
    private static let envelope: [Double] = [0.42, 0.68, 0.9, 1.0, 0.84, 0.62, 0.4]
    private static let speeds: [Double] = [7.3, 9.1, 11.7, 8.3, 12.9, 10.1, 6.7]

    var body: some View {
        TimelineView(.animation(paused: !isActive)) { timeline in
            Canvas { context, size in
                draw(in: &context, size: size, time: timeline.date.timeIntervalSinceReferenceDate)
            }
        }
        .frame(width: HUDMetrics.indicatorSize.width, height: HUDMetrics.indicatorSize.height)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let level = meter.value(at: time)
        let count = Self.envelope.count
        let totalWidth = CGFloat(count) * Self.barWidth + CGFloat(count - 1) * Self.gap
        var x = (size.width - totalWidth) / 2

        for index in 0..<count {
            let phase = Double(index) * 1.7
            // Each bar wobbles at its own speed so the group never moves in lockstep.
            let wobble = reduceMotion ? 0.85 : 0.62 + 0.38 * sin(time * Self.speeds[index] + phase)
            let breathing = reduceMotion ? 0 : 0.05 * (0.5 + 0.5 * sin(time * 2.2 + Double(index) * 0.7))
            let amount = min(1, level * Self.envelope[index] * wobble + breathing)
            let height = Self.barWidth + (size.height - Self.barWidth) * CGFloat(amount)
            let rect = CGRect(x: x, y: (size.height - height) / 2, width: Self.barWidth, height: height)
            context.fill(Path(roundedRect: rect, cornerRadius: Self.barWidth / 2), with: .color(.white.opacity(0.95)))
            x += Self.barWidth + Self.gap
        }
    }
}
