/// The dictation lifecycle as a pure value: events in, at most one effect out.
/// It owns every race rule (stop or cancel while the engine is still starting,
/// double stop, cancel while finalizing), so the coordinator only executes effects.
struct DictationStateMachine {
    enum Phase: Equatable {
        case idle
        /// `engine.start` is awaiting.
        case starting
        case recording
        /// `engine.stop` and the text insertion are awaiting.
        case finalizing
    }

    enum Event: Equatable {
        case startRequested
        case engineStarted
        case engineStartFailed
        case stopRequested
        case cancelRequested
        /// The engine stopped on its own while recording.
        case engineFailed
        /// The final text was handled (inserted, copied, or empty).
        case finished
    }

    enum Effect: Equatable {
        case startEngine
        case stopEngine
        /// `announce` is false when the user was already told (cancel arrived while starting).
        case cancelEngine(announce: Bool)
        /// Cancel arrived before the engine was up: tell the user now, discard once it is up.
        case dismiss
        case reportFailure
    }

    private enum Deferred {
        case stop
        case cancel
    }

    private(set) var phase: Phase = .idle
    private var deferred: Deferred?

    /// Returns the effect to run, or nil when the event changes nothing visible or is ignored.
    mutating func handle(_ event: Event) -> Effect? {
        switch (phase, event) {
        case (.idle, .startRequested):
            phase = .starting
            deferred = nil
            return .startEngine

        case (.starting, .engineStarted):
            switch deferred {
            case nil:
                phase = .recording
                return nil
            case .stop:
                phase = .finalizing
                return .stopEngine
            case .cancel:
                phase = .idle
                return .cancelEngine(announce: false)
            }

        case (.starting, .engineStartFailed):
            phase = .idle
            return .reportFailure

        case (.starting, .stopRequested):
            // A cancel that came first wins.
            if deferred == nil { deferred = .stop }
            return nil

        case (.starting, .cancelRequested):
            guard deferred != .cancel else { return nil }
            deferred = .cancel
            return .dismiss

        case (.recording, .stopRequested):
            phase = .finalizing
            return .stopEngine

        case (.recording, .cancelRequested):
            phase = .idle
            return .cancelEngine(announce: true)

        case (.recording, .engineFailed):
            phase = .idle
            return .reportFailure

        case (.finalizing, .finished):
            phase = .idle
            return nil

        default:
            // Start while busy, stop/cancel while idle or finalizing, late engine callbacks.
            return nil
        }
    }
}
