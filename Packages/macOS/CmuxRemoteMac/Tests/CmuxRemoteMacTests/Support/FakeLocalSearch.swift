@testable import CmuxRemoteMac

/// A local network where a test says what is announced.
struct FakeLocalSearch: RemoteMacLocalSearching {
    /// Yields once the search has ended.
    let ended: AsyncStream<Void>
    private let end: AsyncStream<Void>.Continuation
    private let stream: AsyncStream<RemoteMacLocalSearchEvent>
    private let event: AsyncStream<RemoteMacLocalSearchEvent>.Continuation

    init() {
        (ended, end) = AsyncStream<Void>.makeStream()
        (stream, event) = AsyncStream<RemoteMacLocalSearchEvent>.makeStream()
        event.onTermination = { [end] _ in end.yield() }
    }

    func events() -> AsyncStream<RemoteMacLocalSearchEvent> { stream }

    func send(_ news: RemoteMacLocalSearchEvent) { event.yield(news) }

    func announce(_ names: String...) {
        event.yield(.candidates(names.map {
            RemoteMacCandidate(name: $0, address: RemoteMacAddress(host: "\($0).local", port: 47611), source: .localNetwork)
        }))
    }
}
