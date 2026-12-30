import AppKit
import DictationCore
import SystemKit

/// The menu bar item. The menu is rebuilt every time it opens, so it always
/// shows the current settings, microphones, permissions and recent transcripts.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    struct Actions {
        var toggleDictation: () -> Void
        var openSettings: () -> Void
        var openPermissions: () -> Void
    }

    var phase: DictationStateMachine.Phase = .idle {
        didSet {
            if phase != oldValue { updateIcon() }
        }
    }

    private let settings: SettingsStore
    private let history: HistoryStore
    private let permissions: PermissionsMonitor
    private let actions: Actions
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    private static let recentCount = 8
    private static let recentTitleLength = 48

    init(settings: SettingsStore, history: HistoryStore, permissions: PermissionsMonitor, actions: Actions) {
        self.settings = settings
        self.history = history
        self.permissions = permissions
        self.actions = actions
        super.init()

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        updateIcon()
    }

    // MARK: - Icon

    private func updateIcon() {
        let (symbol, description): (String, String)
        switch phase {
        case .idle: (symbol, description) = ("mic", "Dictation")
        case .starting, .recording: (symbol, description) = ("waveform.circle.fill", "Dictation: recording")
        case .finalizing: (symbol, description) = ("ellipsis.circle", "Dictation: finishing")
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        permissions.refresh()
        menu.removeAllItems()

        if let warning = permissionWarning {
            menu.addItem(item(warning, action: #selector(openPermissions), symbol: "exclamationmark.triangle"))
            menu.addItem(.separator())
        }

        menu.addItem(dictationItem())
        menu.addItem(disabledItem(settings.mode.hint(for: settings.trigger)))
        menu.addItem(.separator())

        menu.addItem(submenuItem("Language", items: languageItems()))
        menu.addItem(submenuItem("Microphone", items: microphoneItems()))
        menu.addItem(submenuItem("Recent Transcripts", items: recentItems()))
        menu.addItem(.separator())

        menu.addItem(item("Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Dictation", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private var permissionWarning: String? {
        switch (permissions.microphone == .granted, permissions.accessibility == .granted) {
        case (true, true): return nil
        case (false, true): return "Microphone access is needed…"
        case (true, false): return "Accessibility access is needed…"
        case (false, false): return "Microphone and Accessibility access are needed…"
        }
    }

    private func dictationItem() -> NSMenuItem {
        switch phase {
        case .idle:
            return item("Start Dictation", action: #selector(toggleDictation))
        case .starting, .recording:
            return item("Stop Dictation", action: #selector(toggleDictation))
        case .finalizing:
            return disabledItem("Finishing…")
        }
    }

    private func languageItems() -> [NSMenuItem] {
        LanguageSelection.allChoices.map { choice in
            let menuItem = item(choice.displayName, action: #selector(selectLanguage(_:)))
            menuItem.representedObject = choice.storageKey
            menuItem.state = choice == settings.language ? .on : .off
            return menuItem
        }
    }

    private func microphoneItems() -> [NSMenuItem] {
        let systemDefault = item("System Default", action: #selector(selectMicrophone(_:)))
        systemDefault.state = settings.inputDeviceUID == nil ? .on : .off

        let devices = DictationEngine.inputDevices().map { device in
            let menuItem = item(device.name, action: #selector(selectMicrophone(_:)))
            menuItem.representedObject = device.id
            menuItem.state = device.id == settings.inputDeviceUID ? .on : .off
            return menuItem
        }
        return [systemDefault, .separator()] + devices
    }

    private func recentItems() -> [NSMenuItem] {
        let recent = history.entries.prefix(Self.recentCount)
        guard !recent.isEmpty else {
            return [disabledItem(settings.keepsHistory ? "No transcripts yet" : "History is turned off")]
        }
        let header = disabledItem("Click to copy")
        return [header] + recent.map { entry in
            let menuItem = item(Self.menuTitle(for: entry.text), action: #selector(copyTranscript(_:)))
            menuItem.representedObject = entry.text
            menuItem.toolTip = entry.text
            return menuItem
        }
    }

    // MARK: - Actions

    @objc private func toggleDictation() {
        actions.toggleDictation()
    }

    @objc private func openSettings() {
        actions.openSettings()
    }

    @objc private func openPermissions() {
        actions.openPermissions()
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        settings.language = LanguageSelection(storageKey: key)
    }

    @objc private func selectMicrophone(_ sender: NSMenuItem) {
        settings.inputDeviceUID = sender.representedObject as? String
    }

    @objc private func copyTranscript(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        HistoryStore.copyToClipboard(text)
    }

    // MARK: - Item builders

    private func item(_ title: String, action: Selector, keyEquivalent: String = "", symbol: String? = nil) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        menuItem.target = self
        if let symbol {
            menuItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return menuItem
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menuItem.isEnabled = false
        return menuItem
    }

    private func submenuItem(_ title: String, items: [NSMenuItem]) -> NSMenuItem {
        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false
        items.forEach(submenu.addItem)
        let menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menuItem.submenu = submenu
        return menuItem
    }

    /// One line, cut to a menu-friendly length.
    private static func menuTitle(for text: String) -> String {
        let singleLine = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard singleLine.count > recentTitleLength else { return singleLine }
        return singleLine.prefix(recentTitleLength).trimmingCharacters(in: .whitespaces) + "…"
    }
}
