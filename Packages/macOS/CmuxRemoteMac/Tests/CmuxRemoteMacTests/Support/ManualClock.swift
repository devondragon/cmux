import Foundation
import os

/// A clock that stands still until a test moves it with ``advance(by:)``.
final class ManualClock: Clock {
    /// Time since the clock was made.
    struct Instant: InstantProtocol {
        var offset: Duration = .zero

        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (left: Instant, right: Instant) -> Bool { left.offset < right.offset }
    }

    private struct Sleeper {
        let deadline: Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now = Instant()
        var sleepers: [UUID: Sleeper] = [:]
    }

    // `Clock` requires `now` to be synchronous, so an actor can't hold this state.
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let (sleeperAdded, sleeperAddedContinuation) = AsyncStream.makeStream(
        of: Void.self, bufferingPolicy: .bufferingNewest(1)
    )

    var now: Instant { state.withLock { $0.now } }

    var minimumResolution: Duration { .zero }

    /// Returns when the clock reaches `deadline`, or throws `CancellationError` when the task is canceled.
    func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let outcome: Result<Void, any Error>? = state.withLock { state in
                    // A task is marked canceled before its handler runs. So either this check sees the
                    // cancellation, or the handler runs later and finds the sleeper.
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if deadline <= state.now { return .success(()) }
                    state.sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
                    return nil
                }
                if let outcome {
                    continuation.resume(with: outcome)
                } else {
                    sleeperAddedContinuation.yield()
                }
            }
        } onCancel: {
            let sleeper = state.withLock { $0.sleepers.removeValue(forKey: id) }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Waits until at least `count` tasks are asleep, so that a test moves the clock only after a
    /// deadline has been set. One task at a time may wait.
    func waitForSleepers(_ count: Int = 1) async {
        guard sleeperCount < count else { return }
        for await _ in sleeperAdded where sleeperCount >= count { return }
    }

    private var sleeperCount: Int { state.withLock { $0.sleepers.count } }

    /// Moves the clock forward and wakes every sleeper whose deadline has come, earliest first.
    func advance(by duration: Duration) {
        let due = state.withLock { state in
            state.now = state.now.advanced(by: duration)
            let due = state.sleepers.filter { $0.value.deadline <= state.now }
            for id in due.keys { state.sleepers[id] = nil }
            return due.values.sorted { $0.deadline < $1.deadline }
        }
        for sleeper in due { sleeper.continuation.resume() }
    }
}
