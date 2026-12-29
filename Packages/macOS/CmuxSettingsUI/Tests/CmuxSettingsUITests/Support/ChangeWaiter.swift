import Observation

/// Waits for `@Observable` state. Ends early when the test is canceled, for example by its time limit.
@MainActor
struct ChangeWaiter {
    /// Returns once `condition` holds. Looks again after each change of what it read.
    func wait(until condition: () -> Bool) async throws {
        while true {
            let (changes, continuation) = AsyncStream.makeStream(of: Void.self)
            let holds = withObservationTracking(condition) { continuation.finish() }
            if holds { return }
            for await _ in changes {}
            try Task.checkCancellation()
        }
    }
}
