import AppKit

/// Sizes shared by the HUD's layout code (CoreText measuring) and its SwiftUI views.
enum HUDMetrics {
    static let font = NSFont.systemFont(ofSize: 14, weight: .medium)
    static let lineHeight: CGFloat = ceil(NSLayoutManager().defaultLineHeight(for: font)) + 2
    /// Widest the transcript may get before it wraps to a second line.
    static let maxTextWidth: CGFloat = 420
    static let maxVisibleLines = 2

    static let cornerRadius: CGFloat = 23
    static let minPillHeight: CGFloat = 46
    static let indicatorSize = CGSize(width: 30, height: 22)

    /// The panel is a fixed transparent canvas; the pill grows and shrinks inside it,
    /// so the window itself never resizes.
    static let canvasSize = CGSize(width: 640, height: 170)
    /// Room below the pill inside the canvas for its shadow.
    static let canvasBottomInset: CGFloat = 34
    /// Gap between the pill and the Dock (or the screen edge).
    static let gapAboveDock: CGFloat = 16
}
