import AppKit
import Combine
import DictationCore
import SystemKit

/// Wires the hotkey, the speech engine, the text inserter and the UI together.
/// The lifecycle rules live in `DictationStateMachine`; this class runs its effects.
@MainActor
final class AppCoordinator {
    private let settings = SettingsStore()
    private let history = HistoryStore()
    private let permissions = PermissionsMonitor()

    private let engine = DictationEngine(modelsDirectory: ModelsLocator.modelsDirectory())
    private let hotkey = HotkeyMonitor()
    private let inserter = TextInserter()
    private let sounds = SoundFeedback()

    private let hud = HUDController()
    private var statusMenu: StatusMenuController?
    private lazy var settingsWindow = AppWindow(title: "Dictation Settings") { [settings, history, permissions] in
        SettingsView(settings: settings, history: history, permissions: permissions)
    }
    private lazy var onboardingWindow = AppWindow(title: "Welcome to Dictation") { [settings, permissions] in
        OnboardingView(settings: settings, permissions: permissions)
    }

    private var machine = DictationStateMachine()
    /// Identifies one dictation, so a timer from an earlier one cannot act on the current one.
    private var session = 0
    /// Started from the menu: the hotkey monitor does not know a recording is running.
    private var startedFromMenu = false
    private var autoStopTask: Task<Void, Never>?
    /// A cancel still running in the engine; the next start waits for it.
    private var engineCancelTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    // MARK: - Lifecycle

    func launch() {
        statusMenu = StatusMenuController(
            settings: settings,
            history: history,
            permissions: permissions,
            actions: .init(
                toggleDictation: { [weak self] in self?.toggleDictationFromMenu() },
                openSettings: { [weak self] in self?.showSettings() },
                openPermissions: { [weak self] in self?.showOnboarding() }
            )
        )

        engine.onUpdate = { [weak self] update in self?.engineDidUpdate(update) }
        engine.onLevel = { [weak self] level in self?.engineDidMeasure(level) }
        engine.onFailure = { [weak self] error in self?.send(.engineFailed, error: error) }
        hotkey.onCommand = { [weak self] command in self?.handle(command) }

        bindSettings()

        permissions.start()
        // Fires right away, then after every poll: starts the hotkey as soon as Accessibility is granted.
        permissions.polled
            .prepend(())
            .sink { [weak self] in self?.startHotkeyIfPossible() }
            .store(in: &cancellables)

        if !settings.hasSeenOnboarding || !permissions.allGranted {
            showOnboarding()
        }
    }

    func shutdown() {
        hotkey.stop()
        permissions.stop()
        history.flush()
    }

    func showSettings() {
        settingsWindow.show()
    }

    func showOnboarding() {
        settings.hasSeenOnboarding = true
        onboardingWindow.show()
    }

    /// Settings apply the moment they change (and once at launch, with the stored values).
    private func bindSettings() {
        settings.$trigger.sink { [hotkey] in hotkey.trigger = $0 }.store(in: &cancellables)
        settings.$mode.sink { [hotkey] in hotkey.mode = $0 }.store(in: &cancellables)
        settings.$insertionMethod.sink { [inserter] in inserter.method = $0 }.store(in: &cancellables)
        settings.$restoresClipboard.sink { [inserter] in inserter.restoresClipboard = $0 }.store(in: &cancellables)
        settings.$soundsEnabled.sink { [sounds] in sounds.isEnabled = $0 }.store(in: &cancellables)
        settings.$language
            .removeDuplicates()
            .sink { [weak self] in self?.preloadModels(for: $0) }
            .store(in: &cancellables)
    }

    private func preloadModels(for selection: LanguageSelection) {
        let languages = selection.languagesToPreload
        Task {
            do {
                try await engine.preload(languages)
            } catch {
                // Not shown here: the same error surfaces in the HUD on the next dictation.
                Log.app.error("Preloading models failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func startHotkeyIfPossible() {
        guard !hotkey.isActive, permissions.accessibility == .granted else { return }
        if !hotkey.start() {
            Log.app.error("The global hotkey could not be installed; retrying on the next poll.")
        }
    }

    // MARK: - Commands

    private func handle(_ command: DictationCommand) {
        switch command {
        case .start:
            if startedFromMenu && machine.phase == .recording {
                // The monitor saw a fresh key press; for the user it means "finish".
                hotkey.resetGesture()
                send(.stopRequested)
            } else {
                requestStart(fromMenu: false)
            }
        case .stop:
            send(.stopRequested)
        case .cancel:
            send(.cancelRequested)
        }
    }

    private func toggleDictationFromMenu() {
        switch machine.phase {
        case .idle:
            requestStart(fromMenu: true)
        case .starting, .recording:
            hotkey.resetGesture()
            send(.stopRequested)
        case .finalizing:
            break
        }
    }

    private func requestStart(fromMenu: Bool) {
        guard machine.phase == .idle else {
            // The monitor believes a recording began; it did not.
            if !fromMenu { hotkey.resetGesture() }
            return
        }
        switch Permissions.microphone {
        case .granted:
            startedFromMenu = fromMenu
            send(.startRequested)
        case .notDetermined:
            hotkey.resetGesture()
            Task {
                let granted = await Permissions.requestMicrophone()
                permissions.refresh()
                if !granted { showOnboarding() }
            }
        case .denied:
            hotkey.resetGesture()
            showOnboarding()
        }
    }

    // MARK: - State machine

    private func send(_ event: DictationStateMachine.Event, error: Error? = nil) {
        let effect = machine.handle(event)
        statusMenu?.phase = machine.phase
        switch effect {
        case .startEngine:
            startEngine()
        case .stopEngine:
            finishDictation()
        case .cancelEngine(let announce):
            cancelDictation(announce: announce)
        case .dismiss:
            sounds.play(.cancel)
            hud.hide()
        case .reportFailure:
            reportFailure(error)
        case nil:
            break
        }
    }

    private func startEngine() {
        session += 1
        let session = session
        let selection = settings.language
        let deviceUID = availableInputDeviceUID()
        let pendingCancel = engineCancelTask

        sounds.play(.start)
        hud.beginSession(language: selection.fixedLanguage)

        Task {
            await pendingCancel?.value
            do {
                try await engine.start(language: selection, inputDeviceUID: deviceUID)
            } catch {
                send(.engineStartFailed, error: error)
                return
            }
            send(.engineStarted)
            if machine.phase == .recording {
                scheduleAutoStop(for: session)
            }
        }
    }

    private func finishDictation() {
        autoStopTask?.cancel()
        sounds.play(.stop)
        hud.showFinalizing()

        Task {
            let result = await engine.stop()
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty {
                hud.flash(.nothingHeard)
            } else {
                let outcome = await inserter.insert(settings.appendsTrailingSpace ? text + " " : text)
                if settings.keepsHistory {
                    history.add(text: text, language: result.language)
                }
                hud.flash(outcome == .copiedToClipboard ? .copied : .inserted)
            }
            send(.finished)
        }
    }

    private func cancelDictation(announce: Bool) {
        autoStopTask?.cancel()
        if announce {
            sounds.play(.cancel)
            hud.hide()
        }
        discardEngineAudio()
    }

    /// Recording ended without the hotkey asking for it: tell the user and resynchronize the monitor.
    private func reportFailure(_ error: Error?) {
        autoStopTask?.cancel()
        hotkey.resetGesture()
        sounds.play(.error)
        hud.flash(.error(error?.localizedDescription ?? "Dictation stopped unexpectedly."))
        if engine.isRunning {
            discardEngineAudio()
        }
    }

    private func discardEngineAudio() {
        let previous = engineCancelTask
        engineCancelTask = Task {
            await previous?.value
            await engine.cancel()
        }
    }

    private func scheduleAutoStop(for session: Int) {
        let limit = settings.maxDuration
        autoStopTask = Task {
            try? await Task.sleep(for: .seconds(limit))
            guard !Task.isCancelled, session == self.session, machine.phase == .recording else { return }
            hotkey.resetGesture()
            send(.stopRequested)
        }
    }

    /// The chosen microphone if it is connected, otherwise the system default.
    private func availableInputDeviceUID() -> String? {
        guard let uid = settings.inputDeviceUID else { return nil }
        return DictationEngine.inputDevices().contains { $0.id == uid } ? uid : nil
    }

    // MARK: - Engine callbacks

    private func engineDidUpdate(_ update: TranscriptUpdate) {
        guard machine.phase == .recording || machine.phase == .starting else { return }
        hud.update(update)
    }

    private func engineDidMeasure(_ level: Float) {
        guard machine.phase == .recording else { return }
        hud.pushLevel(level)
    }
}
