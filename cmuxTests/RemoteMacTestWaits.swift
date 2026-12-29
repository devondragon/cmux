import Observation

/// Waits that end only when told to, so that no test really waits.
@MainActor
@Observable
final class RemoteMacTestWaits {
    /// How long each wait was meant to be, in order.
    private(set) var asked: [Duration] = []
    @ObservationIgnored private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private var isFinished = false

    /// A cancel doesn't end it, so a test can end it afterward.
    func wait(_ duration: Duration) async {
        guard !isFinished else { return }
        await withCheckedContinuation { continuation in
            waiting[asked.count] = continuation
            asked.append(duration)
        }
    }

    /// Ends one wait. Its number is its place in ``asked``.
    func end(_ wait: Int) {
        waiting.removeValue(forKey: wait)?.resume()
    }

    /// Ends the waits that are left, and the ones that follow at once.
    func finish() {
        isFinished = true
        for wait in waiting.keys { end(wait) }
    }
}
