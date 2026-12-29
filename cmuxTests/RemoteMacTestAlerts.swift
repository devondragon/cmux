import Observation

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Alerts that exist only on paper. By default the user dismisses each one at once.
@MainActor
@Observable
final class RemoteMacTestAlerts: RemoteMacAlerting {
    /// The text of every alert so far.
    private(set) var texts: [String] = []
    /// The text of the alert that is open.
    private(set) var open: String?
    var isPossible = true
    @ObservationIgnored var staysOpen = false
    @ObservationIgnored private var press: AsyncStream<Void>.Continuation?

    func waitUntilPossible() async {
        let (changes, change) = AsyncStream<Void>.makeStream()
        var changed = changes.makeAsyncIterator()
        while !Task.isCancelled, !withObservationTracking({ isPossible }, onChange: { change.yield() }) {
            await changed.next()
        }
    }

    func show(_ text: String) async -> Bool {
        texts.append(text)
        guard staysOpen else { return true }
        let (presses, press) = AsyncStream<Void>.makeStream()
        self.press = press
        open = text
        defer { open = nil }
        for await _ in presses { return true }
        return false
    }

    func pressOK() { press?.yield() }
}
