import Combine
import SystemKit

/// Live permission status. Polls quickly while something is missing (the system
/// sends no notification when the user flips a switch in System Settings), slowly otherwise.
@MainActor
final class PermissionsMonitor: ObservableObject {
    @Published private(set) var microphone: PermissionState
    @Published private(set) var accessibility: PermissionState
    /// Fires after every poll, changed or not.
    let polled = PassthroughSubject<Void, Never>()

    private var pollTask: Task<Void, Never>?

    init() {
        microphone = Permissions.microphone
        accessibility = Permissions.accessibility
    }

    var allGranted: Bool {
        microphone == .granted && accessibility == .granted
    }

    func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while let interval = self?.pollInterval {
                try? await Task.sleep(for: .seconds(interval))
                if Task.isCancelled { return }
                self?.refresh()
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    func refresh() {
        let microphone = Permissions.microphone
        let accessibility = Permissions.accessibility
        if microphone != self.microphone { self.microphone = microphone }
        if accessibility != self.accessibility { self.accessibility = accessibility }
        polled.send()
    }

    private var pollInterval: Double {
        allGranted ? 10 : 1.5
    }
}
