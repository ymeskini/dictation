import AppKit
import DictationCore
import SwiftUI

/// A panel that can be seen but never focused or clicked.
private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Owns the floating pill: where it sits, when it fades in and out, and what it shows.
@MainActor
final class HUDController {
    private let model = HUDModel()
    private let panel: HUDPanel
    private var isVisible = false
    private var hideTask: Task<Void, Never>?
    private var orderOutTask: Task<Void, Never>?

    private static let fadeIn: TimeInterval = 0.18
    private static let fadeOut: TimeInterval = 0.16
    private static let slide: CGFloat = 8

    init() {
        panel = HUDPanel(contentRect: CGRect(origin: .zero, size: HUDMetrics.canvasSize),
                         styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered,
                         defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true

        let hosting = NSHostingView(rootView: HUDRootView(model: model))
        hosting.sizingOptions = []
        panel.contentView = hosting
    }

    // MARK: - Content

    /// `language` is nil when it will be auto-detected.
    func beginSession(language: DictationLanguage?) {
        model.begin(language: language)
        show()
    }

    func update(_ update: TranscriptUpdate) {
        model.update(update)
    }

    func pushLevel(_ level: Float) {
        model.meter.push(level)
    }

    func showFinalizing() {
        model.setState(.finalizing)
    }

    /// Shows a result for a moment, then hides.
    func flash(_ state: HUDModel.State) {
        model.setState(state)
        show()
        let duration = Self.displayDuration(of: state)
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            if Task.isCancelled { return }
            self?.hide()
        }
    }

    // MARK: - Visibility

    func hide() {
        hideTask?.cancel()
        guard isVisible else { return }
        isVisible = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeOut
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }
        orderOutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.fadeOut + 0.02))
            guard !Task.isCancelled, let self, !self.isVisible else { return }
            self.panel.orderOut(nil)
        }
    }

    private func show() {
        hideTask?.cancel()
        orderOutTask?.cancel()
        let wasVisible = isVisible
        isVisible = true

        let frame = restingFrame()
        if wasVisible || panel.isVisible {
            // Already on screen (possibly mid fade-out): stay put and return to full opacity.
            panel.setFrame(frame, display: true)
            panel.animator().alphaValue = 1
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = 0
        panel.setFrame(reduceMotion ? frame : frame.offsetBy(dx: 0, dy: -Self.slide), display: true)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeIn
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(frame, display: true)
        }
    }

    /// Bottom center of the screen the user is working on, just above the Dock.
    private func restingFrame() -> CGRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.main
            ?? NSScreen.screens.first { $0.frame.contains(mouse) }
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? CGRect(origin: .zero, size: HUDMetrics.canvasSize)
        let size = HUDMetrics.canvasSize
        return CGRect(x: (visible.midX - size.width / 2).rounded(),
                      y: visible.minY + HUDMetrics.gapAboveDock - HUDMetrics.canvasBottomInset,
                      width: size.width,
                      height: size.height)
    }

    private static func displayDuration(of state: HUDModel.State) -> TimeInterval {
        switch state {
        case .listening, .finalizing, .inserted: return 0.9
        case .nothingHeard: return 1.2
        case .copied: return 2.4
        case .error: return 3.5
        }
    }
}
