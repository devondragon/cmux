import CmuxRemoteMac

/// Fork: runs work for paired hosts, one piece after another for each host.
@MainActor
final class RemoteMacTurnQueue {
    private struct Line {
        /// Ends when everything in the line is done.
        var end: Task<Void, Never>
        var length: Int
    }

    private let whenReady: @MainActor () async -> Void
    private var lines: [RemoteMacID: Line] = [:]

    /// - Parameter whenReady: Every piece of work waits for this first.
    init(whenReady: @escaping @MainActor () async -> Void) {
        self.whenReady = whenReady
    }

    /// Whether nothing runs or waits.
    var isIdle: Bool { lines.isEmpty }

    /// Runs the work after everything that was added for this host before.
    ///
    /// Work must not add more for the same host and wait for it. It would wait for itself.
    @discardableResult
    func add<Value: Sendable>(
        for id: RemoteMacID, _ work: @escaping @MainActor () async throws -> Value
    ) -> Task<Value, any Error> {
        let previous = lines[id]
        let turn = Task {
            await previous?.end.value
            await whenReady()
            return try await work()
        }
        let end = Task {
            _ = await turn.result
            leave(id)
        }
        lines[id] = Line(end: end, length: (previous?.length ?? 0) + 1)
        return turn
    }

    private func leave(_ id: RemoteMacID) {
        lines[id]?.length -= 1
        if lines[id]?.length == 0 { lines[id] = nil }
    }
}
