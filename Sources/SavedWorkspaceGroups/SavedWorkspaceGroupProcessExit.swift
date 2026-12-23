import CmuxFoundation
import Foundation

/// Waits for the agents of a closed group to exit.
///
/// While the old process of a session is still there, `cmux restore` refuses to
/// start the session again and leaves a plain shell.
struct SavedWorkspaceGroupProcessExit: Sendable {
    /// How long to wait for all processes together.
    var timeLimit: Duration = .seconds(5)

    /// Returns once every process has exited, or when the time is up.
    func wait(for processes: Set<AgentPIDProcessIdentity>) async {
        let deadline = ContinuousClock.now.advanced(by: timeLimit)
        // Compares the start time too, so a reused process id is not waited for.
        while let running = processes.first(where: { AgentPIDProcessIdentity(pid: $0.pid) == $0 }) {
            let timeLeft = ContinuousClock.now.duration(to: deadline)
            guard timeLeft > .zero, !Task.isCancelled else { return }
            await AgentRestoreEvidenceObservation().wait(
                process: running, paths: [], timeout: timeLeft / .seconds(1)
            )
        }
    }
}
