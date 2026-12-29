import os

/// Something that a test turns on while connections ask about it from other threads.
final class RemoteMacTestSwitch: Sendable {
    // Policy is asked synchronously, so an actor can't hold this.
    private let state = OSAllocatedUnfairLock(initialState: false)

    var isOn: Bool { state.withLock { $0 } }

    func turnOn() { state.withLock { $0 = true } }
    func turnOff() { state.withLock { $0 = false } }
}
