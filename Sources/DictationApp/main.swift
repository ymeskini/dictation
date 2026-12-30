import AppKit

// Menu-bar app: no Dock icon, and it never becomes the active app while dictating.
// The process starts on the main thread; say so to the compiler.
MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    application.run()
}
