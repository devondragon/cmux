import Foundation

extension AppDelegate {
    /// Applies the beginning or the end of an announced power-off.
    ///
    /// Autosaves are only refused meanwhile, so the end runs one at once. It also
    /// makes up for what else was skipped: placing windows after a display change.
    func announcedPowerOffChanged(isTerminating: Bool) {
        isTerminatingApp = isTerminating
        guard !isTerminating else { return }
        sessionAutosaveCoordinator.startIfNeeded()
        sessionAutosaveCoordinator.run(source: "powerOffStopped")
        if isScreenChangeCaptureSuppressed { scheduleScreenChangeReconcileWhenIdle() }
    }
}
