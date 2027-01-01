/// The streams that an actor sends its news to.
struct RemoteMacSubscribers<Element: Sendable> {
    private var continuations: [AsyncStream<Element>.Continuation] = []

    /// Whether nobody has subscribed.
    var isEmpty: Bool { continuations.isEmpty }

    /// Makes a stream of `first`, if there is one, and everything that is sent from now on.
    mutating func subscribe(startingWith first: Element? = nil) -> AsyncStream<Element> {
        let (stream, continuation) = AsyncStream<Element>.makeStream()
        if let first { continuation.yield(first) }
        continuations.append(continuation)
        return stream
    }

    /// Sends to every stream, and forgets the ones that nobody reads any more.
    mutating func send(_ element: Element) {
        continuations.removeAll { continuation in
            if case .terminated = continuation.yield(element) { true } else { false }
        }
    }

    /// Ends every stream.
    func finish() {
        for continuation in continuations { continuation.finish() }
    }
}
