import AppKit
import SwiftUI

/// A regular titled window with SwiftUI content, created on first use.
/// Unlike the HUD, showing it activates the app — the user asked for it.
@MainActor
final class AppWindow {
    private let window: NSWindow

    init<Content: View>(title: String, @ViewBuilder content: () -> Content) {
        let hosting = NSHostingController(rootView: content())
        window = NSWindow(contentViewController: hosting)
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // Activation is cooperative and may be refused; the window still comes to the front.
        window.orderFrontRegardless()
    }
}
