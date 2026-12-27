import os

/// A policy that a test can change while connections ask about it.
final class Switch: Sendable {
    // The listener asks synchronously from its own actor, so an actor can't hold this.
    private let remaining: OSAllocatedUnfairLock<Int>

    /// Makes a switch that says yes.
    ///
    /// - Parameter answers: How many times it says yes before it turns itself off.
    init(onFor answers: Int = .max) {
        remaining = OSAllocatedUnfairLock(initialState: answers)
    }

    func turnOff() { remaining.withLock { $0 = 0 } }

    func ask() -> Bool {
        remaining.withLock { left in
            guard left > 0 else { return false }
            left -= 1
            return true
        }
    }
}
