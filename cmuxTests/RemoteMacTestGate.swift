/// A place in the code under test where a test can hold everyone up.
actor RemoteMacTestGate {
    private var isHeld = false
    private var isReached = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var observers: [CheckedContinuation<Void, Never>] = []

    func hold() { isHeld = true }

    func release() {
        isHeld = false
        isReached = false
        for continuation in held { continuation.resume() }
        held = []
    }

    /// Goes through, or waits for ``release()``.
    func pass() async {
        guard isHeld else { return }
        isReached = true
        for observer in observers { observer.resume() }
        observers = []
        await withCheckedContinuation { held.append($0) }
    }

    func waitUntilReached() async {
        while !isReached { await withCheckedContinuation { observers.append($0) } }
    }
}
