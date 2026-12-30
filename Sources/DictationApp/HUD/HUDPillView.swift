import DictationCore
import SwiftUI

/// The canvas: transparent, with the pill resting at its bottom center.
struct HUDRootView: View {
    @ObservedObject var model: HUDModel

    var body: some View {
        HUDPillView(model: model)
            .padding(.bottom, HUDMetrics.canvasBottomInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

struct HUDPillView: View {
    @ObservedObject var model: HUDModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            indicator
                .frame(width: HUDMetrics.indicatorSize.width, height: HUDMetrics.indicatorSize.height)
            transcript
            if model.showsLanguageBadge {
                LanguageBadge(language: model.language)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: HUDMetrics.minPillHeight)
        .background(PillBackground())
        .environment(\.layoutDirection, model.isRightToLeft ? .rightToLeft : .leftToRight)
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86), value: model.layoutKey)
    }

    /// Explicit lines in an explicitly sized box: SwiftUI never re-wraps or truncates,
    /// it only slides lines up as new ones arrive.
    private var transcript: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.lines) { line in
                Text(line.text)
                    .font(Font(HUDMetrics.font as CTFont))
                    .lineLimit(1)
                    .fixedSize()
                    .frame(height: HUDMetrics.lineHeight)
                    .transition(.opacity)
            }
        }
        .frame(width: model.textSize.width, height: model.textSize.height, alignment: .bottomLeading)
        .clipped()
    }

    @ViewBuilder
    private var indicator: some View {
        switch model.state {
        case .listening:
            WaveformView(meter: model.meter, isActive: true)
                .transition(.opacity)
        case .finalizing:
            ProgressView()
                .controlSize(.small)
                .transition(.opacity)
        case .inserted:
            symbol("checkmark.circle.fill", color: .green)
        case .copied:
            symbol("doc.on.clipboard.fill", color: .white)
        case .nothingHeard:
            symbol("waveform.slash", color: .white.opacity(0.7))
        case .error:
            symbol("exclamationmark.triangle.fill", color: .yellow)
        }
    }

    private func symbol(_ name: String, color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(color)
            .transition(.opacity)
    }
}

/// "EN" / "FR" / "AR", or a pulsing globe while auto-detect is still listening.
private struct LanguageBadge: View {
    let language: DictationLanguage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let language {
                Text(language.badge)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 11, weight: .medium))
                    .symbolEffect(.pulse, isActive: !reduceMotion)
                    .accessibilityLabel("Detecting language")
            }
        }
        .foregroundStyle(.white.opacity(0.72))
        .frame(minWidth: 18)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Capsule().fill(.white.opacity(0.13)))
    }
}

private struct PillBackground: View {
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: HUDMetrics.cornerRadius, style: .circular)
    }

    var body: some View {
        ZStack {
            // Only its shadow shows; the blur above covers the fill.
            shape
                .fill(.black.opacity(0.5))
                .shadow(color: .black.opacity(0.32), radius: 14, y: 6)
            BlurBackground(cornerRadius: HUDMetrics.cornerRadius)
            // Keeps white text readable over bright windows.
            shape.fill(.black.opacity(0.3))
            shape.strokeBorder(.white.opacity(0.14), lineWidth: 1)
        }
    }
}

/// Dark behind-window blur. A behind-window effect view ignores layer masks,
/// so the rounded shape comes from a stretchable mask image.
private struct BlurBackground: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .vibrantDark)
        view.maskImage = Self.maskImage(cornerRadius: cornerRadius)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    private static func maskImage(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        image.resizingMode = .stretch
        return image
    }
}
